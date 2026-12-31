//! Project selected fields in a single DOM scan instead of round-tripping
//! a serialized HTML fragment and multiple handles for every chapter row.
use super::{INVALID, LIMIT, Value, count, field};
use scraper::{Html, Selector};

fn query(value: &str) -> Result<Selector, String> {
    if value.is_empty() || value.len() > 512 || value.contains('\0') {
        return Err(INVALID.into());
    }
    Selector::parse(value).map_err(|_| INVALID.to_owned())
}

pub(super) fn project(input: &Value) -> Result<Value, String> {
    let source = field(input, "html", 64 * 1024 * 1024)?;
    let selector = query(field(input, "rows", 512)?)?;
    let fields = input["fields"].as_array().ok_or(INVALID)?;
    let limit = count(input, "limit")?;
    if !(1..=500_000).contains(&limit) || !(1..=12).contains(&fields.len()) {
        return Err(LIMIT.into());
    }
    let columns = fields
        .iter()
        .map(|field| {
            let pair = field.as_array().filter(|p| p.len() == 2).ok_or(INVALID)?;
            let selector = match pair[0].as_str().ok_or(INVALID)? {
                "" => None,
                selector => Some(query(selector)?),
            };
            let attr = pair[1].as_str().ok_or(INVALID)?;
            if attr.len() > 128
                || !attr
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || b"-_:".contains(&c))
            {
                return Err(INVALID.into());
            }
            Ok((selector, attr))
        })
        .collect::<Result<Vec<_>, String>>()?;

    let doc = Html::parse_document(source);
    if doc.tree.nodes().take(5_000_001).count() > 5_000_000 {
        return Err(LIMIT.into());
    }
    let mut budget = 128_usize * 1024 * 1024;
    let mut visits = 100_000_000_usize;
    let mut result = Vec::new();
    for row in doc.select(&selector) {
        if result.len() >= limit as usize {
            return Err(LIMIT.into());
        }
        // Charge overlapping subtrees too. A nested selector must not turn a
        // small document into unbounded repeated scans.
        let nodes = row.descendants().take(1 + visits / columns.len()).count();
        visits = visits.checked_sub(nodes * columns.len()).ok_or(LIMIT)?;
        let mut values = Vec::with_capacity(columns.len());
        for (descendant, attr) in &columns {
            let Some(element) = (match descendant {
                Some(q) => row.select(q).next(),
                None => Some(row),
            }) else {
                values.push(Value::Null);
                continue;
            };
            let value = if attr.is_empty() {
                let mut out = String::new();
                for piece in element.text() {
                    if out.len() + piece.len() > 64 * 1024 {
                        return Err(LIMIT.into());
                    }
                    out.push_str(piece);
                }
                Some(out.trim().to_owned())
            } else {
                element.value().attr(attr).map(str::to_owned)
            };
            if let Some(value) = value {
                if value.len() > 64 * 1024 {
                    return Err(LIMIT.into());
                }
                budget = budget.checked_sub(value.len() + 4).ok_or(LIMIT)?;
                values.push(Value::String(value));
            } else {
                values.push(Value::Null);
            }
        }
        result.push(Value::Array(values));
    }
    Ok(Value::Array(result))
}
