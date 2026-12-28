//! Rebuild HLS from understood tags only. The player sees ticket resources,
//! never remote locations, inline keys, comments or provider-supplied names.
mod captions;
mod master;
mod media;
mod mse;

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

#[derive(Clone)]
struct Embedded {
    language: Option<String>,
    primary: bool,
    automatic: bool,
}

struct Rendition {
    slot: usize,
    url: Url,
    info: Info,
    audio: bool,
    alternative: bool,
    embedded: Option<Embedded>,
    group: Option<String>,
    primary: bool,
    automatic: bool,
    subtitles: Option<String>,
    average: Option<u32>,
    frame_rate: Option<String>,
}

impl Rendition {
    fn id(&self) -> String {
        format!("{}{}", if self.audio { 'a' } else { 'v' }, self.slot)
    }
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

fn native_audio(
    out: &mut String,
    group: &str,
    name: &str,
    language: Option<&str>,
    primary: bool,
    automatic: bool,
    url: Option<&str>,
) {
    let default = if primary { "YES" } else { "NO" };
    let select = if automatic { "YES" } else { "NO" };
    let _ = write!(
        out,
        "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"{group}\",NAME=\"{name}\",DEFAULT={default},AUTOSELECT={select}"
    );
    if let Some(language) = language {
        let _ = write!(out, ",LANGUAGE=\"{language}\"");
    }
    if let Some(uri) = url {
        let _ = write!(out, ",URI=\"{uri}\"");
    }
    out.push('\n');
}

fn native_master(
    choices: &[Rendition],
    mut register: impl FnMut(&Rendition) -> Result<String, String>,
) -> Result<String, String> {
    let mut out = String::from("#EXTM3U\n#EXT-X-VERSION:7\n");
    for row in choices {
        let url = register(row)?;
        if row.alternative {
            let group = row.group.as_deref().ok_or(INVALID)?;
            let preferred = row.primary
                && !choices.iter().any(|other| {
                    other.group == row.group
                        && (other.embedded.as_ref().is_some_and(|e| e.primary)
                            || other.primary && other.slot < row.slot)
                });
            let language = row.info.language.as_deref();
            let name = format!("{}-{}", language.unwrap_or("audio"), row.slot);
            native_audio(
                &mut out,
                group,
                &name,
                language,
                preferred,
                row.automatic,
                Some(&url),
            );
            continue;
        }
        if let (Some(embedded), Some(group)) = (&row.embedded, &row.group)
            && !choices.iter().any(|prior| {
                prior.slot < row.slot && prior.group == row.group && prior.embedded.is_some()
            })
        {
            let language = embedded.language.as_deref();
            native_audio(
                &mut out,
                group,
                language.unwrap_or("audio"),
                language,
                embedded.primary,
                embedded.automatic,
                None,
            );
        }
        let _ = write!(
            out,
            "#EXT-X-STREAM-INF:BANDWIDTH={}",
            row.info.bandwidth.ok_or(INVALID)?
        );
        if let Some(rate) = row.average {
            let _ = write!(out, ",AVERAGE-BANDWIDTH={rate}");
        }
        if let Some(rate) = &row.frame_rate {
            let _ = write!(out, ",FRAME-RATE={rate}");
        }
        if let (Some(width), Some(height)) = (row.info.width, row.info.height) {
            let _ = write!(out, ",RESOLUTION={width}x{height}");
        }
        if !row.info.codecs.is_empty() {
            let _ = write!(out, ",CODECS=\"{}\"", row.info.codecs);
        }
        if let Some(group) = &row.group {
            let _ = write!(out, ",AUDIO=\"{group}\"");
        }
        let _ = writeln!(out, "\n{url}");
    }
    Ok(out)
}

fn audio_codec(codec: &str) -> bool {
    matches!(
        codec.split('.').next(),
        Some("mp4a" | "opus" | "ac-3" | "ec-3" | "flac")
    )
}

fn mse_info<'a>(row: &Rendition, mut choices: impl Iterator<Item = &'a Rendition>) -> Info {
    let mut info = row.info.clone();
    if row.group.is_none() {
        return info;
    }
    if row.alternative && info.codecs.is_empty() {
        if let Some(codec) = choices
            .filter(|c| c.group == row.group && !c.alternative)
            .flat_map(|c| c.info.codecs.split(','))
            .find(|s| audio_codec(s))
        {
            info.codecs = codec.into();
        }
    } else if !row.audio && choices.any(|c| c.alternative && c.group == row.group) {
        info.codecs = info
            .codecs
            .split(',')
            .filter(|s| !audio_codec(s))
            .collect::<Vec<_>>()
            .join(",");
    }
    info
}

fn discover_captions(build: &mut Build<'_>, base: &Url, text: &str, choices: &[Rendition]) {
    let rows = if build.asset.quality.live
        || build.asset.quality.replay
        || base != build.effective_root.as_ref().unwrap_or(&build.session.root)
    {
        Vec::new()
    } else {
        captions::discover(
            &build.session.ticket,
            &build.session.root,
            base,
            text,
            choices.iter().filter_map(|row| row.subtitles.as_deref()),
            |uri| build.resolve(base, uri),
        )
    };
    build.captions = Some(rows);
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
    let mut choices = if master {
        let rows = master::parse(base, text, audio, |path| build.resolve(base, path))?;
        if !mse {
            if depth >= MAX_DEPTH {
                return Err(LIMIT.into());
            }
            let native = native_master(&rows, |row| {
                build.register(row.url.clone(), row.audio, Kind::Playlist(depth + 1))
            })?;
            if depth == 0 {
                discover_captions(build, base, text, &rows);
            }
            return Ok(Output {
                data: native.into_bytes(),
                mime: HLS_MIME,
                live: build.asset.quality.live,
            });
        }
        rows
    } else {
        if !mse {
            let media = media::parse(build, base, text, audio)?;
            if media.live && !build.asset.quality.live {
                return Err(DENIED.into());
            }
            if depth == 0 {
                build.captions = Some(Vec::new());
            }
            return Ok(Output {
                data: media.native.into_bytes(),
                mime: HLS_MIME,
                live: media.live,
            });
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
            slot: 0,
            url: base.clone(),
            info,
            audio,
            group: None,
            primary: true,
            alternative: false,
            embedded: None,
            automatic: true,
            subtitles: None,
            average: None,
            frame_rate: None,
        }]
    };
    let output = mse::render(build, &mut choices, master, text, audio, selection)?;
    if depth == 0 {
        discover_captions(build, base, text, &choices);
    }
    Ok(output)
}
