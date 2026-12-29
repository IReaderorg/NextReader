//! Read only supported, origin-bound variants. Reserve slots before filtering
//! so a failed sibling cannot silently change a live selection's identity.
use super::{
    DENIED, Embedded, Fields, INVALID, LIMIT, MAX_TRACKS, Rendition, UNSUPPORTED, Url, audio_codec,
    group, hls_attributes, info, positive, token,
};
use std::collections::{HashMap, HashSet};

fn group_id(fields: &Fields<'_>, key: &str) -> Option<String> {
    fields
        .get(key)
        .filter(|name| (1..=128).contains(&name.len()))
        .map(|name| group(name))
}

fn slot(count: &mut usize) -> Result<usize, String> {
    if *count >= MAX_TRACKS {
        return Err(LIMIT.into());
    }
    let next = *count;
    *count += 1;
    Ok(next)
}

fn frame_rate(raw: &str) -> Option<String> {
    let (integer, fraction) = raw.split_once('.').unwrap_or((raw, ""));
    if integer.is_empty()
        || integer.len() > 3
        || raw.ends_with('.')
        || fraction.len() > 3
        || !integer
            .bytes()
            .chain(fraction.bytes())
            .all(|b| b.is_ascii_digit())
        || !raw.bytes().any(|b| matches!(b, b'1'..=b'9'))
    {
        return None;
    }
    Some(raw.into())
}

fn alternative(slot: usize, fields: &Fields<'_>, url: Url) -> Result<Rendition, String> {
    let mut metadata = info(fields)?;
    // An EXT-X-MEDIA declaration remains an audio lane even if a provider
    // adds a nonstandard BANDWIDTH attribute.
    metadata.bandwidth = None;
    metadata.height = None;
    metadata.width = None;
    let primary = fields.get("DEFAULT") == Some(&"YES");
    Ok(Rendition {
        slot,
        url,
        info: metadata,
        audio: true,
        alternative: true,
        embedded: None,
        group: Some(group_id(fields, "GROUP-ID").ok_or(INVALID)?),
        primary,
        automatic: primary || fields.get("AUTOSELECT") == Some(&"YES"),
        subtitles: None,
        average: None,
        frame_rate: None,
    })
}

fn variant(
    slot: usize,
    raw: &str,
    audio: bool,
    url: Result<Url, String>,
) -> Result<Rendition, String> {
    let fields =
        hls_attributes(raw).map_err(|e| if e == "source.limit" { LIMIT } else { INVALID })?;
    let url = url?;
    let mut metadata = info(&fields)?;
    if metadata.bandwidth.is_none() {
        return Err(INVALID.into());
    }
    let subtitles = group_id(&fields, "SUBTITLES");
    if subtitles.is_some() && !metadata.codecs.is_empty() {
        // Timed text travels separately. Never advertise a WebVTT/TTML
        // decoder for a video fragment when subtitles have their own group.
        metadata.codecs = metadata
            .codecs
            .split(',')
            .filter(|c| !matches!(c.split('.').next(), Some("wvtt" | "stpp")))
            .collect::<Vec<_>>()
            .join(",");
        if metadata.codecs.is_empty() {
            return Err(UNSUPPORTED.into());
        }
    }
    if !audio && !metadata.codecs.is_empty() && metadata.codecs.split(',').all(audio_codec) {
        return Err(UNSUPPORTED.into());
    }
    let group = group_id(&fields, "AUDIO");
    if fields.contains_key("AUDIO") && group.is_none() {
        return Err(INVALID.into());
    }
    Ok(Rendition {
        slot,
        url,
        info: metadata,
        audio,
        alternative: false,
        embedded: None,
        group,
        primary: false,
        automatic: false,
        subtitles,
        average: fields
            .get("AVERAGE-BANDWIDTH")
            .and_then(|v| positive(v).ok()),
        frame_rate: fields.get("FRAME-RATE").and_then(|v| frame_rate(v)),
    })
}

fn same(a: &Rendition, b: &Rendition) -> bool {
    a.url == b.url
        && a.audio == b.audio
        && a.alternative == b.alternative
        && a.group == b.group
        && a.subtitles == b.subtitles
        && a.info.language == b.info.language
        && a.info.codecs == b.info.codecs
        && a.info.height == b.info.height
        && a.info.width == b.info.width
        && a.info.bandwidth == b.info.bandwidth
        && a.average == b.average
        && a.frame_rate == b.frame_rate
}

pub(super) fn parse(
    base: &Url,
    text: &str,
    audio: bool,
    resolve: impl Fn(&str) -> Result<Url, String>,
) -> Result<Vec<Rendition>, String> {
    let mut pending = None;
    let mut choices: Vec<Rendition> = Vec::new();
    let mut embedded = HashMap::new();
    let mut count = 0;
    let mut failure = None;
    let local = |path: &str| {
        let url = resolve(path)?;
        if url == *base {
            return Err(INVALID.to_owned());
        }
        Ok(url)
    };
    for line in text
        .lines()
        .skip(1)
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        let (tag, value) = line.split_once(':').unwrap_or((line, ""));
        let candidate: Result<Rendition, String> = match tag {
            "#EXT-X-STREAM-INF" => {
                if pending.is_some() {
                    return Err(INVALID.into());
                }
                // Even an unsupported variant must consume its own URI.
                pending = Some((slot(&mut count)?, value));
                continue;
            }
            "#EXT-X-MEDIA" => {
                let fields = match hls_attributes(value) {
                    Ok(fields) => fields,
                    Err("source.limit") => return Err(LIMIT.into()),
                    Err(_)
                        if value.split(',').any(|field| {
                            matches!(field.trim(), "TYPE=SUBTITLES" | "TYPE=\"SUBTITLES\"")
                        }) =>
                    {
                        continue;
                    }
                    Err(_)
                        if value.split(',').any(|field| {
                            matches!(field.trim(), "TYPE=AUDIO" | "TYPE=\"AUDIO\"")
                        }) =>
                    {
                        // A malformed URI-bearing audio entry occupies a slot
                        // but never supplies a URL or a group to other rows.
                        slot(&mut count)?;
                        failure.get_or_insert_with(|| INVALID.to_owned());
                        continue;
                    }
                    Err(_) => return Err(INVALID.into()),
                };
                if fields.get("TYPE") != Some(&"AUDIO") {
                    continue;
                }
                let Some(uri) = fields.get("URI") else {
                    if let Some(id) = group_id(&fields, "GROUP-ID") {
                        let primary = fields.get("DEFAULT") == Some(&"YES");
                        let lane = Embedded {
                            language: fields
                                .get("LANGUAGE")
                                .filter(|v| token(v))
                                .map(|s| (*s).to_owned()),
                            primary,
                            automatic: primary || fields.get("AUTOSELECT") == Some(&"YES"),
                        };
                        // Prefer a declared default over the first in-band
                        // lane, without turning it into a second audio URL.
                        let current = embedded.entry(id).or_insert_with(|| lane.clone());
                        if (lane.primary, lane.automatic) > (current.primary, current.automatic) {
                            *current = lane;
                        }
                        if embedded.len() > MAX_TRACKS {
                            return Err(LIMIT.into());
                        }
                    }
                    continue;
                };
                let next = slot(&mut count)?;
                local(uri).and_then(|url| alternative(next, &fields, url))
            }
            "#EXTINF" | "#EXT-X-MAP" | "#EXT-X-BYTERANGE" => return Err(INVALID.into()),
            _ if line.starts_with('#') => continue,
            _ => {
                let (next, raw) = pending.take().ok_or(INVALID)?;
                variant(next, raw, audio, local(line))
            }
        };
        match candidate {
            Ok(row) => {
                if let Some(prior) = choices.iter_mut().find(|c| same(c, &row)) {
                    prior.primary |= row.primary;
                    prior.automatic |= row.automatic;
                } else {
                    choices.push(row);
                }
            }
            // No request has been made here. A rejected URI is never
            // registered, even if another sibling is independently valid.
            Err(e) if matches!(e.as_str(), INVALID | UNSUPPORTED | DENIED) => {
                if failure.is_none() || e == DENIED {
                    failure = Some(e);
                }
            }
            Err(e) => return Err(e),
        }
    }
    if pending.is_some() {
        return Err(INVALID.into());
    }
    let sound: HashSet<_> = choices
        .iter()
        .filter(|c| c.alternative)
        .filter_map(|r| r.group.clone())
        .collect();
    choices.retain(|r| {
        r.alternative
            || r.group
                .as_ref()
                .is_none_or(|g| sound.contains(g) || embedded.contains_key(g))
    });
    if !choices.iter().any(|r| !r.alternative) {
        return Err(failure.unwrap_or_else(|| INVALID.into()));
    }
    // An in-band audio group has no separate URL or decoder lane.
    for row in &mut choices {
        if !row.alternative
            && let Some(group) = &row.group
        {
            row.embedded = embedded.get(group).cloned();
        }
    }
    let active: HashSet<_> = choices
        .iter()
        .filter(|c| !c.alternative)
        .filter_map(|r| r.group.clone())
        .collect();
    choices.retain(|r| !r.alternative || r.group.as_ref().is_some_and(|g| active.contains(g)));
    Ok(choices)
}
