//! One clear MP4 presentation, with finite lists or expanded Number/Time
//! templates. Generate new local SegmentLists for native players and use
//! exactly those same objects for the browser media-source index.
mod timing;

use super::{
    Build, DASH_MIME, INVALID, Info, Kind, LIMIT, MAX_FILES, MAX_SEGMENTS, MAX_TRACKS, Output,
    Piece, Track, UNSUPPORTED, Url, Window, index, token,
};
use roxmltree::{Document, Node, ParsingOptions};
use std::fmt::Write;
use std::time::{SystemTime, UNIX_EPOCH};
use time::{OffsetDateTime, format_description::well_known::Rfc3339};

struct Presentation {
    live: bool,
    duration_ms: Option<u64>,
    refresh_ms: u32,
    window_ms: u64,
    availability: Option<String>,
}

fn children<'a, 'input: 'a>(
    node: Node<'a, 'input>,
    tag: &'static str,
) -> impl Iterator<Item = Node<'a, 'input>> {
    node.children()
        .filter(move |child| child.is_element() && child.tag_name().name() == tag)
}

fn one<'a, 'input: 'a>(
    node: Node<'a, 'input>,
    tag: &'static str,
) -> Result<Option<Node<'a, 'input>>, String> {
    let mut found = children(node, tag);
    let first = found.next();
    if found.next().is_some() {
        return Err(UNSUPPORTED.into());
    }
    Ok(first)
}

fn attribute<'a, 'input: 'a>(nodes: &[Node<'a, 'input>], key: &str) -> Option<&'a str> {
    nodes.iter().rev().find_map(|node| node.attribute(key))
}

fn presentation(root: Node<'_, '_>, period: Node<'_, '_>) -> Result<Presentation, String> {
    let live = match root.attribute("type") {
        None | Some("static") => false,
        Some("dynamic") => true,
        _ => return Err(INVALID.into()),
    };
    if period
        .attribute("start")
        .map(timing::duration)
        .transpose()?
        .unwrap_or(0)
        != 0
    {
        return Err(UNSUPPORTED.into());
    }
    let mut availability = None;
    let duration_ms = if live {
        let value = root.attribute("availabilityStartTime").ok_or(UNSUPPORTED)?;
        let start = OffsetDateTime::parse(value, &Rfc3339)
            .map_err(|_| INVALID)?
            .unix_timestamp_nanos();
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_err(|_| INVALID)?;
        let elapsed = (now.as_nanos() as i128 - start) / 1_000_000;
        availability = Some(value.to_owned());
        Some(u64::try_from(elapsed).map_err(|_| INVALID)?)
    } else {
        period
            .attribute("duration")
            .or_else(|| root.attribute("mediaPresentationDuration"))
            .map(timing::duration)
            .transpose()?
    };
    let refresh_ms = root
        .attribute("minimumUpdatePeriod")
        .map(timing::duration)
        .transpose()?
        .unwrap_or(3000)
        .clamp(1000, 30_000) as u32;
    let window_ms = root
        .attribute("timeShiftBufferDepth")
        .map(timing::duration)
        .transpose()?
        .unwrap_or(120_000)
        .clamp(1000, 600_000);
    Ok(Presentation {
        live,
        duration_ms,
        refresh_ms,
        window_ms,
        availability,
    })
}

struct Variables<'a> {
    id: Option<&'a str>,
    bandwidth: Option<u32>,
}

impl Variables<'_> {
    fn expand(&self, mut pattern: &str, stamp: &timing::Stamp) -> Result<String, String> {
        if pattern.len() > 4096 {
            return Err(LIMIT.into());
        }
        let mut out = String::new();
        while let Some((head, tail)) = pattern.split_once('$') {
            out.push_str(head);
            let (field, rest) = tail.split_once('$').ok_or(INVALID)?;
            pattern = rest;
            match field {
                "" => out.push('$'),
                "RepresentationID" => {
                    let id = self
                        .id
                        .filter(|s| token(s) && !matches!(*s, "." | ".."))
                        .ok_or(INVALID)?;
                    out.push_str(id);
                }
                _ => {
                    let (name, width) = if let Some((name, spec)) = field.split_once("%0") {
                        let width = spec
                            .strip_suffix('d')
                            .and_then(|n| n.parse::<usize>().ok())
                            .filter(|n| (1..=16).contains(n))
                            .ok_or(INVALID)?;
                        (name, width)
                    } else {
                        (field, 0)
                    };
                    let value = match name {
                        "Time" => stamp.time,
                        "Number" => stamp.number,
                        "Bandwidth" => u64::from(self.bandwidth.ok_or(INVALID)?),
                        _ => return Err(UNSUPPORTED.into()),
                    };
                    let _ = write!(out, "{value:0width$}");
                }
            }
            if out.len() > 4096 {
                return Err(LIMIT.into());
            }
        }
        out.push_str(pattern);
        Ok(out)
    }
}

fn range(value: &str) -> Result<Window, String> {
    let (a, b) = value.split_once('-').ok_or(INVALID)?;
    let start = a.parse::<u64>().map_err(|_| INVALID)?;
    let end = b.parse::<u64>().map_err(|_| INVALID)?;
    let length = end
        .checked_sub(start)
        .and_then(|n| n.checked_add(1))
        .ok_or(INVALID)?;
    Window::new(start, length)
}

fn reference(
    build: &mut Build<'_>,
    base: &Url,
    audio: bool,
    reference: Option<&str>,
    span: Option<&str>,
) -> Result<String, String> {
    let window = span.map(range).transpose()?;
    let url = match reference {
        Some(target) => build.resolve(base, target)?,
        None if window.is_some() => base.clone(),
        None => return Err(UNSUPPORTED.into()),
    };
    if url == build.session.root || build.effective_root.as_ref() == Some(&url) {
        return Err(INVALID.into());
    }
    build.register(url, audio, Kind::Fragment(window))
}

fn representation(
    build: &mut Build<'_>,
    document: &Url,
    nodes: &[Node<'_, '_>],
    period: &Presentation,
    ordinal: usize,
) -> Result<Option<Track>, String> {
    let audio = match (
        attribute(nodes, "mimeType"),
        attribute(nodes, "contentType"),
    ) {
        (Some("audio/mp4"), _) | (None, Some("audio")) => true,
        (Some("video/mp4"), _) | (None, Some("video")) => false,
        _ => return Ok(None),
    };
    let number = |name| {
        attribute(nodes, name)
            .map(|s| s.parse::<u32>().ok().filter(|n| *n > 0).ok_or(INVALID))
            .transpose()
    };
    let info = Info {
        language: attribute(nodes, "lang").map(str::to_owned),
        width: number("width")?,
        height: number("height")?,
        bandwidth: number("bandwidth")?,
        codecs: attribute(nodes, "codecs").unwrap_or_default().into(),
    };
    let mut base = document.clone();
    let mut segments = Vec::new();
    let mut explicit = false;
    for node in nodes {
        if let Some(child) = one(*node, "BaseURL")? {
            if child.children().any(|n| n.is_element()) {
                return Err(INVALID.into());
            }
            base = build.resolve(&base, child.text().ok_or(INVALID)?.trim())?;
        }
        let list = one(*node, "SegmentList")?;
        let template = one(*node, "SegmentTemplate")?;
        if list.is_some() && template.is_some() {
            return Err(INVALID.into());
        }
        if let Some(segment) = list.or(template) {
            if !segments.is_empty() && explicit != list.is_some() {
                return Err(UNSUPPORTED.into());
            }
            explicit = list.is_some();
            segments.push(segment);
        }
    }
    let leaf = *segments.last().ok_or(UNSUPPORTED)?;
    let links: Vec<_> = children(leaf, "SegmentURL").collect();
    if links.len() > MAX_SEGMENTS {
        return Err(LIMIT.into());
    }
    let timeline = timing::timeline(&segments, period, explicit.then_some(links.len()))?;
    let vars = Variables {
        id: nodes.last().and_then(|node| node.attribute("id")),
        bandwidth: info.bandwidth,
    };
    let init = if explicit {
        let child = segments
            .iter()
            .rev()
            .find_map(|n| children(*n, "Initialization").next())
            .ok_or(UNSUPPORTED)?;
        reference(
            build,
            &base,
            audio,
            child.attribute("sourceURL"),
            child.attribute("range"),
        )?
    } else {
        let pattern = attribute(&segments, "initialization").ok_or(UNSUPPORTED)?;
        let target = vars.expand(pattern, timeline.stamps.first().ok_or(INVALID)?)?;
        reference(build, &base, audio, Some(&target), None)?
    };
    let mut pieces = Vec::with_capacity(timeline.stamps.len());
    for (i, stamp) in timeline.stamps.iter().enumerate() {
        let url = if explicit {
            let link = links.get(i).ok_or(INVALID)?;
            reference(
                build,
                &base,
                audio,
                link.attribute("media"),
                link.attribute("mediaRange"),
            )?
        } else {
            let pattern = attribute(&segments, "media").ok_or(UNSUPPORTED)?;
            let target = vars.expand(pattern, stamp)?;
            reference(build, &base, audio, Some(&target), None)?
        };
        pieces.push(Piece {
            id: stamp.time.to_string(),
            url,
            start_ms: stamp.start,
            duration_ms: stamp.length,
        });
    }
    let id = format!("{}{}", if audio { 'a' } else { 'v' }, ordinal);
    let mut track = Track::new(id, audio, info, init, pieces)?;
    track.timestamp_offset_ms = -(timeline.offset_ms as i64);
    Ok(Some(track))
}

pub(super) fn render(
    build: &mut Build<'_>,
    base: &Url,
    text: &str,
    mse: bool,
) -> Result<Output, String> {
    let options = ParsingOptions {
        nodes_limit: 16_384,
        allow_dtd: false,
        ..Default::default()
    };
    let doc = Document::parse_with_options(text, options).map_err(|_| INVALID)?;
    if doc.descendants().any(|node| {
        matches!(
            node.tag_name().name(),
            "ContentProtection" | "pssh" | "License" | "SegmentBase"
        ) || node.attributes().any(|a| {
            a.name() == "default_KID" || a.namespace() == Some("http://www.w3.org/1999/xlink")
        })
    }) {
        return Err(UNSUPPORTED.into());
    }
    let root = doc.root_element();
    if root.tag_name().name() != "MPD" {
        return Err(INVALID.into());
    }
    let period = one(root, "Period")?.ok_or(UNSUPPORTED)?;
    let spec = presentation(root, period)?;
    let mut tracks = Vec::new();
    let mut count = 0;
    for group in children(period, "AdaptationSet") {
        for rep in children(group, "Representation") {
            if tracks.len() >= MAX_TRACKS {
                return Err(LIMIT.into());
            }
            let nodes = [root, period, group, rep];
            if let Some(track) = representation(build, base, &nodes, &spec, tracks.len())? {
                count += track.segments.len() + 1;
                if count > MAX_FILES {
                    return Err(LIMIT.into());
                }
                tracks.push(track);
            }
        }
    }
    if tracks.is_empty()
        || (!build.asset.quality.audio_only && !tracks.iter().any(|t| t.kind == "video"))
    {
        return Err(UNSUPPORTED.into());
    }
    if mse {
        return index(
            tracks,
            spec.live,
            spec.refresh_ms,
            false,
            build.asset.quality.seekable,
        );
    }
    native(&tracks, &spec)
}

fn seconds(ms: u64) -> String {
    format!("PT{}.{:03}S", ms / 1000, ms % 1000)
}

fn native(tracks: &[Track], spec: &Presentation) -> Result<Output, String> {
    let mut xml = String::from(
        "<MPD xmlns=\"urn:mpeg:dash:schema:mpd:2011\" minBufferTime=\"PT1S\" profiles=\"urn:mpeg:dash:profile:isoff-live:2011\"",
    );
    if let Some(start) = &spec.availability {
        let _ = write!(
            xml,
            " type=\"dynamic\" availabilityStartTime=\"{start}\" minimumUpdatePeriod=\"{}\" timeShiftBufferDepth=\"{}\"",
            seconds(u64::from(spec.refresh_ms)),
            seconds(spec.window_ms),
        );
    } else {
        let end = tracks
            .iter()
            .filter_map(|t| t.segments.last())
            .map(|s| s.start_ms + s.duration_ms)
            .max()
            .ok_or(INVALID)?;
        let _ = write!(
            xml,
            " type=\"static\" mediaPresentationDuration=\"{}\"",
            seconds(spec.duration_ms.unwrap_or(end))
        );
    }
    xml.push_str("><Period start=\"PT0S\">");
    for (i, first) in tracks.iter().enumerate() {
        let matches = |t: &Track| t.kind == first.kind && t.info.language == first.info.language;
        if tracks[..i].iter().any(matches) {
            continue;
        }
        let _ = write!(xml, "<AdaptationSet mimeType=\"{}/mp4\"", first.kind);
        if let Some(lang) = &first.info.language {
            let _ = write!(xml, " lang=\"{lang}\"");
        }
        xml.push('>');
        for track in tracks.iter().filter(|t| matches(t)) {
            let bandwidth = track.info.bandwidth.ok_or(UNSUPPORTED)?;
            let _ = write!(
                xml,
                "<Representation id=\"{}\" bandwidth=\"{bandwidth}\"",
                track.id
            );
            if !track.info.codecs.is_empty() {
                let _ = write!(xml, " codecs=\"{}\"", track.info.codecs);
            }
            if let (Some(width), Some(height)) = (track.info.width, track.info.height) {
                let _ = write!(xml, " width=\"{width}\" height=\"{height}\"");
            }
            let offset = track.timestamp_offset_ms.unsigned_abs();
            let _ = write!(
                xml,
                "><SegmentList timescale=\"1000\" presentationTimeOffset=\"{offset}\"><Initialization sourceURL=\"{}\"/><SegmentTimeline>",
                track.init
            );
            for segment in &track.segments {
                let _ = write!(
                    xml,
                    "<S t=\"{}\" d=\"{}\"/>",
                    segment.start_ms + offset,
                    segment.duration_ms
                );
            }
            xml.push_str("</SegmentTimeline>");
            for segment in &track.segments {
                let _ = write!(xml, "<SegmentURL media=\"{}\"/>", segment.url);
            }
            xml.push_str("</SegmentList></Representation>");
        }
        xml.push_str("</AdaptationSet>");
    }
    xml.push_str("</Period></MPD>");
    Ok(Output {
        data: xml.into_bytes(),
        mime: DASH_MIME,
        live: spec.live,
    })
}
