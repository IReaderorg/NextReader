//! Bounded, side-effect-free operations shared by guest templates and direct
//! implementations. Values returned here never authorize network access.
mod assets;
mod chapter;
mod dates;
mod paths;
mod rows;
pub use assets::attributes as hls_attributes;

use crate::{html::HtmlTable, runtime::MAX_GUEST_PAYLOAD};
use encoding_rs::Encoding;
use serde::Deserialize;
use serde_json::{Value, json};
use time::{
    Date, Month, OffsetDateTime,
    format_description::well_known::{Rfc2822, Rfc3339},
};
use url::Url;

const LIMIT: &str = "source.limit";
const INVALID: &str = "source.invalid_response";
const UNSUPPORTED: &str = "source.unsupported";
const MAX_TEXT: usize = 512 * 1024;
const MAX_MATCHES: usize = 512;

#[derive(Deserialize)]
struct Operation {
    op: String,
    version: u32,
    name: String,
    input: Value,
}

pub(crate) fn dispatch(bytes: &[u8], html: &mut HtmlTable) -> Result<Vec<u8>, String> {
    let output = if bytes.len() > 128 * 1024 * 1024 {
        Err(LIMIT.to_owned())
    } else {
        serde_json::from_slice::<Operation>(bytes)
            .map_err(|_| INVALID.to_owned())
            .and_then(|op| {
                if op.op != "utility" || op.version != 1 {
                    return Err(UNSUPPORTED.into());
                }
                execute(&op.name, &op.input, html)
            })
    };
    let encoded = serde_json::to_vec(&output).map_err(|_| INVALID)?;
    if encoded.len() > MAX_GUEST_PAYLOAD {
        return Ok(br#"{"Err":"source.limit"}"#.to_vec());
    }
    Ok(encoded)
}

fn field<'a>(input: &'a Value, key: &str, max: usize) -> Result<&'a str, String> {
    let value = input.get(key).and_then(Value::as_str).ok_or(INVALID)?;
    if value.len() > max || value.contains('\0') {
        return Err(LIMIT.into());
    }
    Ok(value)
}

fn count(value: &Value, key: &str) -> Result<u64, String> {
    value
        .get(key)
        .and_then(Value::as_u64)
        .ok_or_else(|| INVALID.into())
}

pub fn execute(name: &str, input: &Value, html: &mut HtmlTable) -> Result<Value, String> {
    if !input.is_object() {
        return Err(INVALID.into());
    }
    let text = || field(input, "text", MAX_TEXT);
    match name {
        "chapter_html" => chapter::project(input),
        "html_rows" => rows::project(input),
        "dates" => dates::batch(input),
        "json_path" => paths::json(text()?, field(input, "path", 512)?),
        "xml" | "xpath" => paths::xml(text()?, field(input, "path", 512)?, None),
        "xml_rows" => paths::xml(text()?, field(input, "path", 512)?, Some(&input["fields"])),
        "regex" => {
            let pattern = regex::RegexBuilder::new(field(input, "pattern", 1024)?)
                .size_limit(512 * 1024)
                .dfa_size_limit(512 * 1024)
                .nest_limit(48)
                .build()
                .map_err(|_| INVALID)?;
            let group = input
                .get("group")
                .map(|_| count(input, "group"))
                .transpose()?
                .unwrap_or(0);
            if group >= pattern.captures_len() as u64 {
                return Err(INVALID.into());
            }
            let mut rows = Vec::new();
            for record in pattern
                .captures_iter(field(input, "text", 128 * 1024)?)
                .take(MAX_MATCHES + 1)
            {
                if let Some(value) = record.get(group as usize) {
                    rows.push(value.as_str());
                }
            }
            if rows.len() > MAX_MATCHES {
                return Err(LIMIT.into());
            }
            Ok(json!(rows))
        }
        "url" => {
            let base = Url::parse(field(input, "base", 4096)?).map_err(|_| INVALID)?;
            let mut target = base
                .join(field(input, "reference", 4096)?)
                .map_err(|_| INVALID)?;
            if !matches!(target.scheme(), "http" | "https")
                || !target.username().is_empty()
                || target.password().is_some()
                || target.as_str().len() > 4096
            {
                return Err(INVALID.into());
            }
            target.set_fragment(None);
            Ok(Value::String(target.to_string()))
        }
        "query" => {
            let mut target = Url::parse(field(input, "base", 4096)?).map_err(|_| INVALID)?;
            let key = field(input, "key", 128)?;
            let value = field(input, "value", 2048)?;
            if key.is_empty()
                || !matches!(target.scheme(), "http" | "https")
                || !target.username().is_empty()
                || target.password().is_some()
            {
                return Err(INVALID.into());
            }
            let other: Vec<_> = target
                .query_pairs()
                .filter(|(k, _)| k != key)
                .map(|(k, v)| (k.into_owned(), v.into_owned()))
                .collect();
            target.set_query(None);
            target.set_fragment(None);
            target
                .query_pairs_mut()
                .extend_pairs(other)
                .append_pair(key, value);
            if target.as_str().len() > 4096 {
                return Err(LIMIT.into());
            }
            Ok(Value::String(target.into()))
        }
        "decode" => {
            let label = field(input, "encoding", 64)?;
            let encoding = Encoding::for_label(label.as_bytes()).ok_or(UNSUPPORTED)?;
            let data = input
                .get("bytes")
                .and_then(Value::as_array)
                .ok_or(INVALID)?;
            if data.len() > MAX_TEXT {
                return Err(LIMIT.into());
            }
            let bytes = data
                .iter()
                .map(|value| {
                    value
                        .as_u64()
                        .and_then(|n| u8::try_from(n).ok())
                        .ok_or(INVALID)
                })
                .collect::<Result<Vec<_>, _>>()?;
            let (decoded, _, invalid) = encoding.decode(&bytes);
            if invalid {
                return Err(INVALID.into());
            }
            Ok(Value::String(decoded.into_owned()))
        }
        "entities" | "cleanup" => {
            let input = text()?;
            let document = if name == "entities" {
                input.replace('<', "&lt;").replace('>', "&gt;")
            } else {
                input.to_owned()
            };
            let handle = html.parse(&document).map_err(|_| LIMIT)?;
            let value = html.text(handle);
            html.drop_handle(handle);
            let value = value.map_err(|_| INVALID)?;
            Ok(Value::String(if name == "cleanup" {
                value.split_whitespace().collect::<Vec<_>>().join(" ")
            } else {
                value
            }))
        }
        "date" => {
            let raw = field(input, "text", 128)?.trim();
            if let Ok(result) = OffsetDateTime::parse(raw, &Rfc3339)
                .or_else(|_| OffsetDateTime::parse(raw, &Rfc2822))
            {
                return Ok(json!(result.unix_timestamp()));
            }
            let mut parts = raw.split(['-', '/']);
            let year = parts
                .next()
                .and_then(|part| part.parse::<i32>().ok())
                .ok_or(INVALID)?;
            let month = parts
                .next()
                .and_then(|part| part.parse::<u8>().ok())
                .ok_or(INVALID)?;
            let day = parts
                .next()
                .and_then(|part| part.parse::<u8>().ok())
                .ok_or(INVALID)?;
            if parts.next().is_some() {
                return Err(INVALID.into());
            }
            let date =
                Date::from_calendar_date(year, Month::try_from(month).map_err(|_| INVALID)?, day)
                    .map_err(|_| INVALID)?;
            Ok(json!(date.midnight().assume_utc().unix_timestamp()))
        }
        "number" => {
            let raw = field(input, "text", 128)?;
            let separator = input.get("decimal").and_then(Value::as_str).unwrap_or(".");
            if !matches!(separator, "." | ",") {
                return Err(INVALID.into());
            }
            let mut digits = String::new();
            for ch in raw.trim().chars() {
                match ch {
                    '0'..='9' | '+' | '-' => digits.push(ch),
                    '۰'..='۹' => digits.push((b'0' + (ch as u32 - '۰' as u32) as u8) as char),
                    '٠'..='٩' => digits.push((b'0' + (ch as u32 - '٠' as u32) as u8) as char),
                    '０'..='９' => digits.push((b'0' + (ch as u32 - '０' as u32) as u8) as char),
                    '٫' => digits.push('.'),
                    '.' | ',' if separator.starts_with(ch) => digits.push('.'),
                    '.' | ',' | '٬' | ' ' | '\u{a0}' | '\u{202f}' => {}
                    _ => return Err(INVALID.into()),
                }
            }
            let number = digits.parse::<f64>().map_err(|_| INVALID)?;
            if !number.is_finite() {
                return Err(INVALID.into());
            }
            Ok(json!(number))
        }
        "pagination" => {
            let page = count(input, "page")?;
            let size = count(input, "size")?;
            let total = count(input, "total")?;
            if !(1..=1_000_000).contains(&page)
                || !(1..=1000).contains(&size)
                || total > u64::from(u32::MAX)
            {
                return Err(LIMIT.into());
            }
            Ok(json!({"offset": (page - 1) * size, "hasMore": page * size < total}))
        }
        "image" | "archive_list" | "archive_entry" | "playlist" => assets::execute(name, input),
        _ => Err(UNSUPPORTED.into()),
    }
}
