//! Only inert exports leave the engine. A remote document is parsed into
//! its text layer on the existing importers, never handed to an OS viewer.
use super::{DENIED, INVALID, LIMIT, MAX_FILE, UNSUPPORTED, public_label};
use crate::{
    data::{epub, pdf, xml_text},
    domain::video::subtitles,
};
use nextreader_source_host::{
    content::{Part, Segment, Work},
    page::Document,
};
use serde_json::json;
use std::{
    collections::BTreeMap,
    fmt::Write,
    io::Cursor,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
};

pub(super) fn metadata(work: &Work) -> Result<Vec<u8>, String> {
    // Metadata extensions may include arbitrary vendor data. Export only
    // bibliographic fields and constrained, public external identifiers.
    let ids = work
        .external_ids
        .iter()
        .filter(|(_, key)| {
            key.len() <= 128
                && key
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'-' | b'_'))
        })
        .collect::<BTreeMap<_, _>>();
    let titles = work
        .titles
        .iter()
        .filter(|s| public_label(s))
        .collect::<Vec<_>>();
    serde_json::to_vec_pretty(&json!({
        "version":1, "title":work.title, "kind":work.kind,
        "language":work.language, "alternativeTitles":titles, "externalIds":ids,
    }))
    .map_err(|_| INVALID.into())
}

fn readable(text: &str) -> Result<&str, String> {
    let text = text.trim();
    if text.is_empty()
        || text.contains("://")
        || text
            .chars()
            .any(|c| c.is_control() && !matches!(c, '\r' | '\n' | '\t'))
    {
        return Err(INVALID.into());
    }
    Ok(text)
}

fn append(out: &mut String, text: &str) -> Result<(), String> {
    let text = readable(text)?;
    let separator = if out.is_empty() { "" } else { "\n\n" };
    if out.len() + text.len() + separator.len() > MAX_FILE {
        return Err(LIMIT.into());
    }
    out.push_str(separator);
    out.push_str(text);
    Ok(())
}

pub(super) fn html(url: &str, body: &str) -> Result<String, String> {
    let page = url.split(['?', '#']).next().ok_or(INVALID)?;
    let (_, lines) = Document::review_plain(page, body).map_err(|code| match code.as_str() {
        "page.limit" => LIMIT,
        "page.permission" => DENIED,
        _ => INVALID,
    })?;
    let text = lines.join("\n");
    readable(&text)?;
    Ok(text)
}

pub(in crate::data) fn paragraph(segment: &Segment, url: &str) -> Result<String, String> {
    if segment.kind != "text" {
        return Err(UNSUPPORTED.into());
    }
    let text = segment.text.as_deref().ok_or(INVALID)?;
    if segment.format.as_deref() == Some("html") {
        html(url, text)
    } else {
        Ok(readable(text)?.to_owned())
    }
}

pub(super) fn chapter(
    part: &Part,
    url: &str,
    out: &mut String,
    cancelled: &AtomicBool,
) -> Result<(), String> {
    for segment in part.segments.iter().filter(|s| s.kind == "text") {
        if cancelled.load(Ordering::Acquire) {
            return Err("source.cancelled".into());
        }
        append(out, &paragraph(segment, url)?)?;
    }
    Ok(())
}

pub(super) fn plain(bytes: &[u8]) -> Result<Vec<u8>, String> {
    let value = std::str::from_utf8(bytes)
        .map_err(|_| INVALID)?
        .trim_start_matches('\u{feff}');
    let text = readable(value)?;
    let prefix = text
        .chars()
        .take(32)
        .collect::<String>()
        .to_ascii_lowercase();
    if ["<!doctype", "<html", "<script", "<?xml", "<body", "%pdf-"]
        .iter()
        .any(|s| prefix.starts_with(*s))
    {
        return Err(INVALID.into());
    }
    Ok(text.as_bytes().to_vec())
}

fn stamp(ms: u64) -> String {
    format!(
        "{:02}:{:02}:{:02}.{:03}",
        ms / 3_600_000,
        ms / 60_000 % 60,
        ms / 1000 % 60,
        ms % 1000
    )
}

fn webvtt<'a>(cues: impl Iterator<Item = (u64, u64, &'a str)>) -> Result<Vec<u8>, String> {
    let mut out = String::from("WEBVTT\n\n");
    for (index, (start, end, text)) in cues.enumerate() {
        if index >= 6000 || text.len() > subtitles::MAX_CUE_BYTES {
            return Err(LIMIT.into());
        }
        if start >= end || end > u32::MAX as u64 {
            return Err(INVALID.into());
        }
        writeln!(out, "{} --> {}", stamp(start), stamp(end)).map_err(|_| INVALID)?;
        for line in readable(text)?
            .lines()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            writeln!(out, "{}", xml_text::escape(line)).map_err(|_| INVALID)?;
        }
        out.push('\n');
        if out.len() > MAX_FILE {
            return Err(LIMIT.into());
        }
    }
    if out == "WEBVTT\n\n" {
        return Err(INVALID.into());
    }
    Ok(out.into_bytes())
}

pub(super) fn timed(bytes: &[u8]) -> Result<Vec<u8>, String> {
    let cues = subtitles::parse(bytes).map_err(|error| {
        if error == "video.limit" {
            LIMIT
        } else {
            INVALID
        }
    })?;
    webvtt(cues.iter().map(|cue| {
        (
            u64::from(cue.start_ms),
            u64::from(cue.end_ms),
            cue.text.as_str(),
        )
    }))
}

pub(super) fn captions(segment: &Segment, extension: &str) -> Result<Vec<u8>, String> {
    if !segment.transcript.is_empty() {
        if extension != "vtt" {
            return Err(UNSUPPORTED.into());
        }
        return webvtt(
            segment
                .transcript
                .iter()
                .map(|cue| (cue.start_ms, cue.end_ms, cue.text.as_str())),
        );
    }
    let bytes = segment.text.as_deref().ok_or(INVALID)?.as_bytes();
    if extension == "txt" {
        plain(bytes)
    } else {
        timed(bytes)
    }
}

pub(super) fn transcript(segment: &Segment) -> Result<Vec<u8>, String> {
    let mut out = String::new();
    for cue in &segment.transcript {
        append(&mut out, &cue.text)?;
    }
    if out.is_empty() {
        return Err(UNSUPPORTED.into());
    }
    Ok(out.into_bytes())
}

pub(super) fn parse<T: Send + 'static>(
    task: impl FnOnce() -> Result<T, String> + Send + 'static,
) -> Result<T, String> {
    static PARSER: Mutex<()> = Mutex::new(());
    let _slot = PARSER.try_lock().map_err(|_| "source.rate_limited")?;
    std::thread::Builder::new()
        .name("source-publication".into())
        .stack_size(4 * 1024 * 1024)
        .spawn(task)
        .map_err(|_| "source.unavailable")?
        .join()
        .map_err(|_| INVALID)?
}

pub(super) fn document(
    bytes: Vec<u8>,
    is_pdf: bool,
    cancelled: Arc<AtomicBool>,
) -> Result<Vec<u8>, String> {
    parse(move || {
        if cancelled.load(Ordering::Acquire) {
            return Err("source.cancelled".into());
        }
        let book = if is_pdf {
            if !bytes.starts_with(b"%PDF-") {
                return Err(INVALID.into());
            }
            pdf::parse(&bytes, String::new()).map_err(|_| UNSUPPORTED)?
        } else {
            // Use a smaller expansion budget than a user-supplied import.
            let mut archive = zip::ZipArchive::new(Cursor::new(&bytes)).map_err(|_| INVALID)?;
            if archive.len() > 512 {
                return Err(LIMIT.into());
            }
            let mut remaining = 12 * 1024 * 1024u64;
            for index in 0..archive.len() {
                let entry = archive.by_index(index).map_err(|_| INVALID)?;
                remaining = remaining.checked_sub(entry.size()).ok_or(LIMIT)?;
            }
            drop(archive);
            epub::parse(&bytes).map_err(|_| UNSUPPORTED)?
        };
        let mut out = String::new();
        for chapter in book.chapters {
            if cancelled.load(Ordering::Acquire) {
                return Err("source.cancelled".into());
            }
            if !is_pdf && !chapter.title.trim().is_empty() {
                append(&mut out, &chapter.title)?;
            }
            append(&mut out, &chapter.text)?;
        }
        Ok(out.into_bytes())
    })
}
