//! Stable time conversion for catalog rows. Never read a local clock or
//! guess the reference instant of an archived or replayed response.
use super::{Date, INVALID, LIMIT, Month, OffsetDateTime, Rfc2822, Rfc3339, Value};

fn timestamp(raw: &str) -> Option<i64> {
    OffsetDateTime::parse(raw, &Rfc3339)
        .or_else(|_| OffsetDateTime::parse(raw, &Rfc2822))
        .ok()
        .and_then(|date| i64::try_from(date.unix_timestamp_nanos() / 1_000_000).ok())
}

fn calendar(raw: &str) -> Option<i64> {
    let mut parts = raw
        .split(|c: char| c.is_ascii_whitespace() || "/-,.".contains(c))
        .filter(|s| !s.is_empty());
    let first = parts.next()?;
    let second = parts.next()?;
    let last = parts.next()?;
    if parts.next().is_some() {
        return None;
    }
    let month_name = |name: &str| {
        let short = name.get(..3)?;
        let months = [
            "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec",
        ];
        months
            .iter()
            .position(|m| short.eq_ignore_ascii_case(m))
            .map(|i| (i + 1) as u8)
    };
    let (year, month, day) = if first.len() == 4 && first.bytes().all(|c| c.is_ascii_digit()) {
        (first, second.parse::<u8>().ok()?, last.parse::<u8>().ok()?)
    } else if let Some(month) = month_name(first) {
        (last, month, second.parse().ok()?)
    } else if let Some(month) = month_name(second) {
        (last, month, first.parse().ok()?)
    } else {
        let (a, b) = (first.parse().ok()?, second.parse().ok()?);
        if a > 12 { (last, b, a) } else { (last, a, b) }
    };
    if year.len() != 4 {
        return None;
    }
    Date::from_calendar_date(year.parse().ok()?, Month::try_from(month).ok()?, day)
        .ok()?
        .midnight()
        .assume_utc()
        .unix_timestamp()
        .checked_mul(1000)
}

fn relative(raw: &str, reference: i64) -> Option<i64> {
    let input = raw.to_ascii_lowercase();
    let mut words = input.split_whitespace();
    let n: i64 = match words.next()? {
        "a" | "an" | "one" => 1,
        value => value.parse().ok()?,
    };
    if n < 0 {
        return None;
    }
    let seconds = match words.next()?.trim_end_matches('s') {
        "second" | "sec" => 1,
        "minute" | "min" => 60,
        "hour" | "hr" => 3600,
        "day" => 86_400,
        "week" => 604_800,
        "month" => 30 * 86_400,
        "year" => 365 * 86_400,
        _ => return None,
    };
    if words.next()? != "ago" || words.next().is_some() {
        return None;
    }
    reference.checked_sub(n.checked_mul(seconds)?.checked_mul(1000)?)
}

pub(super) fn batch(input: &Value) -> Result<Value, String> {
    let texts = input["texts"].as_array().ok_or(INVALID)?;
    if texts.len() > 500_000 {
        return Err(LIMIT.into());
    }
    let reference = input["reference"]
        .as_str()
        .filter(|s| s.len() <= 128)
        .and_then(timestamp);
    let mut budget = 32_usize * 1024 * 1024;
    let mut dates = Vec::with_capacity(texts.len());
    for text in texts {
        let raw = text.as_str().ok_or(INVALID)?;
        budget = budget.checked_sub(raw.len()).ok_or(LIMIT)?;
        let raw = raw.trim();
        let value = if raw.is_empty() || raw.len() > 128 {
            None
        } else {
            timestamp(raw)
                .or_else(|| calendar(raw))
                .or_else(|| relative(raw, reference?))
        };
        dates.push(value.filter(|ms| *ms > 0).map_or(Value::Null, Value::from));
    }
    Ok(Value::Array(dates))
}
