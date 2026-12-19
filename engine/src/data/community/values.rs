//! Tolerate older optional columns while keeping required identities explicit.
//! The HTTP byte budget applies before JSON decoding.
use super::{INVALID, LIMIT, MAX_ROWS, Result, Value};
use crate::domain::community::ModerationStatus;

pub(super) fn field<'a>(row: &'a Value, key: &str) -> Option<&'a str> {
    row.get(key)?.as_str().filter(|s| !s.is_empty())
}
pub(super) fn text(row: &Value, key: &str) -> String {
    field(row, key).unwrap_or_default().into()
}
pub(super) fn default_text(row: &Value, key: &str, fallback: &str) -> String {
    field(row, key).unwrap_or(fallback).into()
}
pub(super) fn int(row: &Value, key: &str) -> i64 {
    integer(&row[key]).unwrap_or_default()
}

pub(super) fn integer(raw: &Value) -> Option<i64> {
    // Keep web JSON and native integer values lossless across adapters.
    const MAX: i64 = 9_007_199_254_740_991;
    let value = raw
        .as_i64()
        .or_else(|| raw.as_f64().map(|n| n as i64))
        .or_else(|| raw.as_str()?.parse().ok())?;
    (-MAX..=MAX).contains(&value).then_some(value)
}

pub(super) fn strings(row: &Value, key: &str) -> Vec<String> {
    row[key]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .take(256)
        .map(str::to_owned)
        .collect()
}

pub(super) fn status(row: &Value) -> ModerationStatus {
    match text(row, "status").trim().to_ascii_uppercase().as_str() {
        "APPROVED" => ModerationStatus::Approved,
        "REJECTED" => ModerationStatus::Rejected,
        _ => ModerationStatus::Pending,
    }
}

pub(super) fn rows(raw: Value) -> Result<Vec<Value>> {
    match raw {
        Value::Array(values) if values.len() <= MAX_ROWS => Ok(values),
        Value::Array(_) => Err(LIMIT.into()),
        row @ Value::Object(_) => Ok(vec![row]),
        Value::Null => Ok(Vec::new()),
        _ => Err(INVALID.into()),
    }
}

pub(super) fn first(raw: Value) -> Result<Value> {
    rows(raw)?.into_iter().next().ok_or_else(|| INVALID.into())
}

pub(super) fn safe_url(raw: &str) -> String {
    let url = raw.trim();
    nextreader_source_host::policy::validate_public_https_url(url)
        .map(|_| url.to_owned())
        .unwrap_or_default()
}

pub(super) fn now_ms() -> i64 {
    (time::OffsetDateTime::now_utc().unix_timestamp_nanos() / 1_000_000) as i64
}

pub(super) fn timestamp() -> String {
    let now = time::OffsetDateTime::now_utc();
    format!(
        "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}.{:03}Z",
        now.year(),
        now.month() as u8,
        now.day(),
        now.hour(),
        now.minute(),
        now.second(),
        now.millisecond()
    )
}
