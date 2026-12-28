//! Rebuild HLS from understood tags only. The player sees ticket resources,
//! never remote locations, inline keys, comments or provider-supplied names.
mod captions;
mod media;

pub(super) use captions::{Caption, caption_cues};

use super::{
    Build, DENIED, HLS_MIME, INVALID, Info, Kind, LIMIT, MAX_DEPTH, MAX_FILES, MAX_TRACKS, Output,
    STALE, Track, UNSUPPORTED, Url, index, sha256_hex, token,
};
use omnira_source_host::utilities::hls_attributes;
use std::collections::HashMap;
use std::fmt::Write;

type Fields<'a> = HashMap<String, &'a str>;

// Only local track IDs, never a caller-selected URL. Each refresh is
// resolved against a newly authorized master. Two active lanes plus at most
// one pending rendition per lane bound the requests on a quality change.
pub(super) fn selection(path: &str) -> Option<&str> {
    let ids = path.strip_prefix("/stream/")?.strip_suffix(".json")?;
    if ids.len() > 15 || ids.split(',').count() > 4 {
        return None;
    }
    for id in ids.split(',') {
        let number = id.strip_prefix('a').or_else(|| id.strip_prefix('v'))?;
        if !(1..=2).contains(&number.len())
            || !number.bytes().all(|b| b.is_ascii_digit())
            || number.parse::<usize>().ok()? >= MAX_TRACKS
        {
            return None;
        }
    }
    Some(ids)
}

pub(super) struct Clock {
    sequence: u64,
    start: u64,
    end: u64,
}

struct Rendition {
    url: Url,
    info: Info,
    audio: bool,
    group: Option<String>,
    primary: bool,
}

// An identity key is a standard HLS media resource. Only the rewritten
// HLS playlist may carry it. Captions and the fMP4 index stay clear.
struct Identity<'a> {
    reference: &'a str,
    iv: Option<&'a str>,
}

fn transport(value: &str) -> Result<Option<Identity<'_>>, String> {
    let fields = hls_attributes(value).map_err(|_| INVALID)?;
    if fields.get("METHOD") == Some(&"NONE") && fields.len() == 1 {
        return Ok(None);
    }
    if fields.get("METHOD") != Some(&"AES-128")
        || fields.get("KEYFORMAT").is_some_and(|s| *s != "identity")
        || fields.get("KEYFORMATVERSIONS").is_some_and(|s| *s != "1")
        || fields.keys().any(|name| {
            !matches!(
                name.as_str(),
                "METHOD" | "URI" | "IV" | "KEYFORMAT" | "KEYFORMATVERSIONS"
            )
        })
    {
        return Err(UNSUPPORTED.into());
    }
    let reference = fields
        .get("URI")
        .copied()
        .filter(|s| !s.is_empty())
        .ok_or(INVALID)?;
    let iv = fields
        .get("IV")
        .map(|value| {
            value
                .strip_prefix("0x")
                .or_else(|| value.strip_prefix("0X"))
                .filter(|s| (1..=32).contains(&s.len()) && s.bytes().all(|b| b.is_ascii_hexdigit()))
                .ok_or(INVALID)
        })
        .transpose()?;
    Ok(Some(Identity { reference, iv }))
}

fn validate(text: &str) -> Result<bool, String> {
    inspect(text, true)
}

fn inspect(text: &str, decoder: bool) -> Result<bool, String> {
    let mut lines = text.trim_start_matches('\u{feff}').lines().map(str::trim);
    if lines.next() != Some("#EXTM3U") {
        return Err(INVALID.into());
    }
    let mut master = false;
    let mut media_key = false;
    for (i, line) in lines.enumerate() {
        if i >= 8192 || line.len() > 8192 {
            return Err(LIMIT.into());
        }
        if line.contains('\r') {
            return Err(INVALID.into());
        }
        let (tag, body) = line.split_once(':').unwrap_or((line, ""));
        match tag {
            "#EXT-X-STREAM-INF" => master = true,
            "#EXT-X-KEY" => {
                media_key = true;
                if transport(body)?.is_some() && !decoder {
                    return Err(UNSUPPORTED.into());
                }
            }
            "#EXT-X-SESSION-KEY"
            | "#EXT-X-DEFINE"
            | "#EXT-X-CONTENT-STEERING"
            | "#EXT-X-SKIP"
            | "#EXT-X-I-FRAMES-ONLY"
            | "#KODIPROP"
            | "#EXTVLCOPT" => {
                return Err(UNSUPPORTED.into());
            }
            _ => {}
        }
    }
    if master && media_key {
        return Err(INVALID.into());
    }
    Ok(master)
}

#[cfg(test)]
mod tests;

fn positive(s: &str) -> Result<u32, String> {
    s.parse::<u32>()
        .ok()
        .filter(|n| *n > 0)
        .ok_or_else(|| INVALID.into())
}

fn codecs(value: &str) -> Result<String, String> {
    if value.len() > 128 || !value.split(',').all(|c| token(c.trim())) {
        return Err(INVALID.into());
    }
    Ok(value
        .split(',')
        .map(str::trim)
        .collect::<Vec<_>>()
        .join(","))
}

fn info(fields: &Fields<'_>) -> Result<Info, String> {
    let mut result = Info::default();
    if let Some(value) = fields.get("RESOLUTION") {
        let (w, h) = value.split_once(['x', 'X']).ok_or(INVALID)?;
        result.width = Some(positive(w)?);
        result.height = Some(positive(h)?);
    }
    if let Some(value) = fields.get("BANDWIDTH") {
        result.bandwidth = Some(positive(value)?);
    }
    if let Some(value) = fields.get("LANGUAGE") {
        if !token(value) {
            return Err(INVALID.into());
        }
        result.language = Some((*value).into());
    }
    if let Some(value) = fields.get("CODECS") {
        result.codecs = codecs(value)?;
    }
    Ok(result)
}

fn group(value: &str) -> String {
    format!("g{}", &sha256_hex(value.as_bytes())[..16])
}

fn master(
    build: &Build<'_>,
    base: &Url,
    text: &str,
    audio: bool,
) -> Result<(Vec<Rendition>, Vec<Caption>), String> {
    let mut pending = None;
    let mut choices = Vec::new();
    let mut subtitles = captions::Renditions::default();
    for line in text
        .lines()
        .skip(1)
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        let (tag, value) = line.split_once(':').unwrap_or((line, ""));
        match tag {
            "#EXT-X-STREAM-INF" => {
                if pending.is_some() {
                    return Err(INVALID.into());
                }
                let fields = hls_attributes(value).map_err(|_| INVALID)?;
                let metadata = info(&fields)?;
                if metadata.bandwidth.is_none() {
                    return Err(INVALID.into());
                }
                subtitles.reference(&fields);
                pending = Some((metadata, fields.get("AUDIO").map(|name| group(name))));
            }
            "#EXT-X-MEDIA" => {
                let fields = match hls_attributes(value) {
                    Ok(fields) => fields,
                    Err(_)
                        if value.split(',').any(|field| {
                            matches!(field.trim(), "TYPE=SUBTITLES" | "TYPE=\"SUBTITLES\"")
                        }) =>
                    {
                        continue;
                    }
                    Err(_) => return Err(INVALID.into()),
                };
                if fields.get("TYPE") == Some(&"SUBTITLES") {
                    subtitles.offer(build, base, &fields);
                    continue;
                }
                if fields.get("TYPE") != Some(&"AUDIO") {
                    continue;
                }
                let Some(uri) = fields.get("URI") else {
                    continue;
                };
                let url = build.resolve(base, uri)?;
                if url == *base {
                    return Err(INVALID.into());
                }
                choices.push(Rendition {
                    url,
                    info: info(&fields)?,
                    audio: true,
                    group: Some(group(fields.get("GROUP-ID").ok_or(INVALID)?)),
                    primary: fields.get("DEFAULT") == Some(&"YES"),
                });
            }
            "#EXTINF" | "#EXT-X-MAP" | "#EXT-X-BYTERANGE" => return Err(INVALID.into()),
            _ if line.starts_with('#') => {}
            _ => {
                let (info, group) = pending.take().ok_or(INVALID)?;
                let url = build.resolve(base, line)?;
                if url == *base {
                    return Err(INVALID.into());
                }
                choices.push(Rendition {
                    url,
                    info,
                    audio,
                    group,
                    primary: false,
                });
            }
        }
        if choices.len() > MAX_TRACKS {
            return Err(LIMIT.into());
        }
    }
    if choices.is_empty() || pending.is_some() {
        return Err(INVALID.into());
    }
    Ok((choices, subtitles.finish()))
}

fn native_master(
    build: &mut Build<'_>,
    choices: &[Rendition],
    depth: u8,
) -> Result<Output, String> {
    if depth >= MAX_DEPTH {
        return Err(LIMIT.into());
    }
    let mut out = String::from("#EXTM3U\n#EXT-X-VERSION:7\n");
    for (i, row) in choices.iter().enumerate() {
        let url = build.register(row.url.clone(), row.audio, Kind::Playlist(depth + 1))?;
        if row.audio && row.info.bandwidth.is_none() {
            let group = row.group.as_ref().ok_or(INVALID)?;
            let default = if row.primary { "YES" } else { "NO" };
            let name = row.info.language.as_deref().unwrap_or("audio");
            let _ = write!(
                out,
                "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"{group}\",NAME=\"{name}-{i}\",DEFAULT={default},AUTOSELECT=YES"
            );
            if let Some(language) = &row.info.language {
                let _ = write!(out, ",LANGUAGE=\"{language}\"");
            }
            let _ = writeln!(out, ",URI=\"{url}\"");
            continue;
        }
        let _ = write!(
            out,
            "#EXT-X-STREAM-INF:BANDWIDTH={}",
            row.info.bandwidth.ok_or(INVALID)?
        );
        if let (Some(width), Some(height)) = (row.info.width, row.info.height) {
            let _ = write!(out, ",RESOLUTION={width}x{height}");
        }
        if !row.info.codecs.is_empty() {
            let _ = write!(out, ",CODECS=\"{}\"", row.info.codecs);
        }
        if let Some(group) = &row.group
            && choices
                .iter()
                .any(|a| a.audio && a.info.bandwidth.is_none() && a.group == row.group)
        {
            let _ = write!(out, ",AUDIO=\"{group}\"");
        }
        let _ = writeln!(out, "\n{url}");
    }
    Ok(Output {
        data: out.into_bytes(),
        mime: HLS_MIME,
        live: build.asset.quality.live,
    })
}

fn audio_codec(codec: &str) -> bool {
    matches!(
        codec.split('.').next(),
        Some("mp4a" | "opus" | "ac-3" | "ec-3" | "flac")
    )
}

fn mse_info(row: &Rendition, choices: &[Rendition]) -> Info {
    let mut info = row.info.clone();
    if row.group.is_none() {
        return info;
    }
    if row.audio && info.codecs.is_empty() {
        if let Some(codec) = choices
            .iter()
            .filter(|c| c.group == row.group && !c.audio)
            .flat_map(|c| c.info.codecs.split(','))
            .find(|s| audio_codec(s))
        {
            info.codecs = codec.into();
        }
    } else if !row.audio && choices.iter().any(|c| c.audio && c.group == row.group) {
        info.codecs = info
            .codecs
            .split(',')
            .filter(|s| !audio_codec(s))
            .collect::<Vec<_>>()
            .join(",");
    }
    info
}

pub(super) fn render(
    build: &mut Build<'_>,
    base: &Url,
    text: &str,
    audio: bool,
    depth: u8,
    mse: bool,
    selection: Option<&str>,
) -> Result<Output, String> {
    let master = if mse {
        inspect(text, false)?
    } else {
        validate(text)?
    };
    let choices = if master {
        let (choices, captions) = self::master(build, base, text, audio)?;
        if depth == 0 {
            build.captions = Some(captions);
        }
        if !mse {
            return native_master(build, &choices, depth);
        }
        choices
    } else {
        if depth == 0 {
            build.captions = Some(Vec::new());
        }
        let quality = &build.asset.quality;
        let info = Info {
            height: quality.resolution,
            language: quality.language.clone().filter(|s| token(s)),
            codecs: quality
                .codec
                .as_deref()
                .and_then(|s| codecs(s).ok())
                .unwrap_or_default(),
            ..Info::default()
        };
        vec![Rendition {
            url: base.clone(),
            info,
            audio,
            group: None,
            primary: true,
        }]
    };
    let mut tracks = Vec::new();
    let mut total = 0;
    let mut live = false;
    let mut refresh = 30_000;
    for (i, row) in choices.iter().enumerate() {
        let id = format!("{}{}", if row.audio { 'a' } else { 'v' }, i);
        if selection.is_some_and(|ids| !ids.split(',').any(|value| value == id)) {
            continue;
        }
        let nested;
        let (playlist_base, playlist) = if master {
            nested = build.load(&row.url)?;
            if inspect(&nested.1, false)? {
                return Err(UNSUPPORTED.into());
            }
            (&nested.0, nested.1.as_str())
        } else {
            (&row.url, text)
        };
        let mut media = media::parse(build, playlist_base, playlist, row.audio)?;
        if media.live && !build.asset.quality.live {
            return Err(DENIED.into());
        }
        if !mse {
            return Ok(Output {
                data: media.native.into_bytes(),
                mime: HLS_MIME,
                live: media.live,
            });
        }
        if !media.fragmented {
            continue;
        }
        total += media.segments.len() + 1;
        if total > MAX_FILES {
            return Err(LIMIT.into());
        }
        if media.live {
            live = true;
            refresh = refresh.min(media.refresh);
        }
        // Keep the offset on the final sliding update carrying ENDLIST.
        if build.asset.quality.live {
            media.align(build, &id)?;
        }
        tracks.push(Track::new(
            id,
            row.audio,
            mse_info(row, &choices),
            media.init,
            media.segments,
        )?);
    }
    if !audio && !tracks.iter().any(|t| t.kind == "video") {
        return Err(UNSUPPORTED.into());
    }
    if selection.is_some_and(|ids| ids.split(',').count() != tracks.len()) {
        return Err(STALE.into());
    }
    index(tracks, live, refresh, live, build.asset.quality.seekable)
}
