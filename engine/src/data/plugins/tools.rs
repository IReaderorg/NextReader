//! Declarative tools receive only the input chosen for this invocation. The
//! installed registry, not the caller, supplies the operation and destination.
use super::*;
use crate::{
    data::{cover, service_http, wasm_sources},
    domain::{
        plugin_tools::{PluginToolInfo, PluginToolResult},
        video::subtitles,
    },
};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde::de::DeserializeOwned;
use serde_json::{json, value::RawValue};

const TEXT: usize = 64 * 1024;
const FILE: usize = 512 * 1024;
const IMAGE: usize = 4 * 1024 * 1024;
const OUTPUT: usize = 1024 * 1024;

pub(super) fn supported(kind: &str) -> bool {
    matches!(
        kind,
        "theme"
            | "translation"
            | "tts"
            | "timer"
            | "source"
            | "dictionary"
            | "textProcessing"
            | "subtitles"
            | "imports"
            | "exports"
            | "tracking"
            | "metadata"
            | "cloud"
            | "recommendations"
            | "ocr"
            | "imageTranslation"
            | "ai"
    )
}

#[derive(Deserialize)]
struct Descriptor<'a> {
    id: String,
    kind: String,
    #[serde(borrow)]
    config: &'a RawValue,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Dictionary {
    entries: Vec<Definition>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Definition {
    term: String,
    definition: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Changes {
    replacements: Vec<Replacement>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Replacement {
    from: String,
    to: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Source {
    source_id: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Service {
    endpoint: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Format {
    format: String,
}

enum Tool {
    Dictionary(Dictionary),
    Changes(Changes),
    Source(String),
    Service(String, String),
    File(String),
}

fn parse<T: DeserializeOwned>(config: &RawValue) -> Result<T, String> {
    serde_json::from_str(config.get()).map_err(|_| INVALID.into())
}

fn clean(text: &str) -> bool {
    !text
        .chars()
        .any(|c| c.is_control() && !matches!(c, '\r' | '\n' | '\t'))
}

fn tool(kind: &str, config: &RawValue) -> Result<Tool, String> {
    Ok(match kind {
        "dictionary" => {
            let dict: Dictionary = parse(config)?;
            let mut seen = BTreeSet::new();
            if !(1..=512).contains(&dict.entries.len())
                || dict.entries.iter().any(|entry| {
                    !label(&entry.term, 128)
                        || !seen.insert(entry.term.to_lowercase())
                        || entry.definition.trim().is_empty()
                        || entry.definition.len() > 4096
                        || !clean(&entry.definition)
                })
            {
                return Err(INVALID.into());
            }
            Tool::Dictionary(dict)
        }
        "textProcessing" => {
            let rules: Changes = parse(config)?;
            if !(1..=32).contains(&rules.replacements.len())
                || rules.replacements.iter().any(|r| {
                    r.from.is_empty()
                        || r.from.len() > 256
                        || r.to.len() > 512
                        || !clean(&r.from)
                        || !clean(&r.to)
                })
            {
                return Err(INVALID.into());
            }
            Tool::Changes(rules)
        }
        "source" => {
            let target: Source = parse(config)?;
            if !is_valid_source_id(&target.source_id) {
                return Err(INVALID.into());
            }
            Tool::Source(target.source_id)
        }
        "tracking" | "metadata" | "cloud" | "recommendations" | "ocr" | "imageTranslation"
        | "ai" => {
            let Service { endpoint } = parse(config)?;
            let url = validate_public_https_url(&endpoint).map_err(|_| INVALID)?;
            if url.as_str() != endpoint
                || url.query().is_some()
                || url.fragment().is_some()
                || endpoint.len() > 512
                || url.path().contains('%')
            {
                return Err(INVALID.into());
            }
            Tool::Service(url.origin().ascii_serialization(), endpoint)
        }
        "imports" | "exports" | "subtitles" => {
            let Format { format } = parse(config)?;
            if !matches!(
                (kind, format.as_str()),
                ("imports" | "exports", "txt" | "md" | "json")
                    | ("subtitles", "vtt" | "srt" | "txt")
            ) {
                return Err(UNSUPPORTED.into());
            }
            Tool::File(format)
        }
        _ => return Err(UNSUPPORTED.into()),
    })
}

pub(super) fn validate(kind: &str, config: &RawValue) -> Result<(), String> {
    tool(kind, config).map(drop)
}

pub(super) fn origin(bytes: &[u8]) -> Result<Option<String>, String> {
    let desc: Descriptor<'_> = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
    if matches!(
        desc.kind.as_str(),
        "theme" | "translation" | "timer" | "tts"
    ) {
        return Ok(None);
    }
    Ok(match tool(&desc.kind, desc.config)? {
        Tool::Service(site, _) => Some(site),
        _ => None,
    })
}

fn load(dir: &str, id: &str, revision: u32) -> Result<(PluginToolInfo, Tool), String> {
    let bytes = registry::enabled_bytes(dir, id, revision)?;
    let desc: Descriptor<'_> = serde_json::from_slice(&bytes).map_err(|_| INVALID)?;
    let action = tool(&desc.kind, desc.config)?;
    let source_id = match &action {
        Tool::Source(source) => Some(source.clone()),
        _ => None,
    };
    let origin = match &action {
        Tool::Service(site, _) => Some(site.clone()),
        _ => None,
    };
    let file_input = matches!(desc.kind.as_str(), "imports" | "subtitles");
    let image_input = matches!(desc.kind.as_str(), "ocr" | "imageTranslation");
    let suggested_extension = match &action {
        Tool::File(format) if desc.kind != "imports" => Some(format.clone()),
        Tool::File(_) | Tool::Changes(_) => Some("txt".to_owned()),
        _ => None,
    };
    let limit = if image_input {
        IMAGE
    } else if file_input {
        FILE
    } else {
        TEXT
    };
    Ok((
        PluginToolInfo {
            id: desc.id,
            kind: desc.kind,
            sha256: sha256_hex(&bytes),
            origin,
            source_id,
            image_input,
            file_input,
            suggested_extension,
            limit: limit as u32,
        },
        action,
    ))
}

pub fn info(dir: &str, id: &str, revision: u32) -> Result<PluginToolInfo, String> {
    load(dir, id, revision).map(|row| row.0)
}

fn replace(mut text: String, rules: Changes) -> Result<String, String> {
    for rule in rules.replacements {
        let count = text.matches(&rule.from).count();
        let size = text.len() - count * rule.from.len() + count * rule.to.len();
        if size > OUTPUT {
            return Err(LIMIT.into());
        }
        if count != 0 {
            text = text.replace(&rule.from, &rule.to);
        }
    }
    Ok(text)
}

fn file(kind: &str, format: &str, bytes: &[u8], text: String) -> Result<String, String> {
    match kind {
        "imports" => {
            let input = std::str::from_utf8(bytes)
                .map_err(|_| INVALID)?
                .trim_start_matches('\u{feff}');
            if format != "json" {
                return Ok(input.replace("\r\n", "\n"));
            }
            // Only transfer user-selected paragraphs, never preferences or packages.
            let paragraphs: Vec<String> = serde_json::from_str(input).map_err(|_| INVALID)?;
            Ok(paragraphs.join("\n"))
        }
        "exports" if format == "json" => {
            serde_json::to_string(&text.split('\n').collect::<Vec<_>>()).map_err(|_| INVALID.into())
        }
        "exports" => Ok(text),
        "subtitles" => {
            use std::fmt::Write as _;
            fn stamp(t: u32, format: &str) -> String {
                let separator = if format == "vtt" { '.' } else { ',' };
                format!(
                    "{:02}:{:02}:{:02}{separator}{:03}",
                    t / 3_600_000,
                    t / 60_000 % 60,
                    t / 1000 % 60,
                    t % 1000
                )
            }
            let cues = subtitles::parse(bytes).map_err(|_| INVALID)?;
            let mut out = String::new();
            if format == "vtt" {
                out.push_str("WEBVTT\n\n");
            }
            for (i, cue) in cues.into_iter().enumerate() {
                if format == "srt" {
                    writeln!(&mut out, "{}", i + 1).map_err(|_| LIMIT)?;
                }
                if format != "txt" {
                    writeln!(
                        &mut out,
                        "{} --> {}",
                        stamp(cue.start_ms, format),
                        stamp(cue.end_ms, format)
                    )
                    .map_err(|_| LIMIT)?;
                }
                if format == "vtt" {
                    out.push_str(
                        &cue.text
                            .replace('&', "&amp;")
                            .replace('<', "&lt;")
                            .replace('>', "&gt;"),
                    );
                } else {
                    out.push_str(&cue.text);
                }
                out.push_str(if format == "txt" { "\n" } else { "\n\n" });
                if out.len() > OUTPUT {
                    return Err(LIMIT.into());
                }
            }
            Ok(out)
        }
        _ => Err(UNSUPPORTED.into()),
    }
}

fn invoke(kind: &str, endpoint: &str, text: &str, bytes: &[u8]) -> Result<String, String> {
    // Metadata, paths, EXIF and device identifiers never leave this process.
    let mut body = json!({"operation":kind, "version":1, "text":text});
    if !bytes.is_empty() {
        let png = cover::with_artwork(bytes, |image| {
            let frame = if image.width().max(image.height()) > 2048 {
                image.thumbnail(2048, 2048)
            } else {
                image
            };
            cover::bounded_png(frame.into_rgba8(), IMAGE)
        })
        .map_err(|_| INVALID)?;
        body["imagePng"] = STANDARD.encode(png).into();
    }
    let body = serde_json::to_vec(&body).map_err(|_| INVALID)?;
    let (status, reply) = service_http::send_bytes_timeout(
        "POST",
        endpoint,
        &[
            ("Content-Type", "application/json"),
            ("Accept", "application/json"),
        ],
        Some(body),
        OUTPUT,
        std::time::Duration::from_secs(30),
    )
    .map_err(|_| NETWORK)?;
    if !(200..300).contains(&status) {
        return Err(NETWORK.into());
    }
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Reply {
        text: String,
    }
    let result: Reply = serde_json::from_slice(&reply).map_err(|_| INVALID)?;
    Ok(result.text)
}

pub fn run(
    dir: &str,
    id: &str,
    revision: u32,
    digest: &str,
    text: String,
    bytes: &[u8],
    approved_origin: Option<&str>,
) -> Result<PluginToolResult, String> {
    let (info, action) = load(dir, id, revision)?;
    if info.sha256 != digest {
        return Err(STALE.into());
    }
    if approved_origin != info.origin.as_deref() {
        return Err("plugin.consent".into());
    }
    if text.len() > TEXT || bytes.len() > info.limit as usize {
        return Err(LIMIT.into());
    }
    if !clean(&text)
        || (info.file_input || info.image_input) != !bytes.is_empty()
        || ((info.file_input || info.kind == "ocr" || info.kind == "source") && !text.is_empty())
        || (bytes.is_empty() && info.kind != "source" && text.trim().is_empty())
    {
        return Err(INVALID.into());
    }
    let result = match action {
        Tool::Dictionary(dict) => {
            let search = text.trim().to_lowercase();
            dict.entries
                .into_iter()
                .find(|entry| entry.term.to_lowercase() == search)
                .ok_or("plugin.noMatch")?
                .definition
        }
        Tool::Source(source) => {
            wasm_sources::list_sources(dir)
                .map_err(|_| STORAGE)?
                .into_iter()
                .find(|row| row.enabled && !row.nsfw && row.id == source)
                .ok_or(CONFLICT)?
                .name
        }
        Tool::File(format) => file(&info.kind, &format, bytes, text)?,
        Tool::Changes(changes) => replace(text, changes)?,
        Tool::Service(_, endpoint) => invoke(&info.kind, &endpoint, &text, bytes)?,
    };
    if result.len() > OUTPUT {
        return Err(LIMIT.into());
    }
    if result.trim().is_empty() || !clean(&result) {
        return Err(INVALID.into());
    }
    Ok(PluginToolResult {
        text: result,
        filename: info
            .suggested_extension
            .map(|ext| format!("NextReader.{ext}")),
    })
}
