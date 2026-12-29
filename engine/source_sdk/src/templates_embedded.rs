//! Strict public JSON embedded in a known script body. These functions
//! consume already selected text. They do not scan executable script for
//! substrings, evaluate expressions, decode protected values or fetch URLs.
//! Limits apply during deserialization, before constructing large containers.
use crate::capabilities::Failure;
use serde::de::{DeserializeSeed, Deserializer, Error, MapAccess, SeqAccess, Visitor};
use serde_json::{Map, Value};
use std::fmt;

const INVALID: Failure = Failure::InvalidResponse;
const MAX_INPUT: usize = 512 * 1024;
const MAX_STRING: usize = 128 * 1024;
const MAX_ITEMS: usize = 8192;
const MAX_DEPTH: usize = 32;
const MAX_PROPERTIES: usize = 512;

struct Read<'a> {
    remaining: &'a mut usize,
    depth: usize,
}

impl<'de> DeserializeSeed<'de> for Read<'_> {
    type Value = Value;

    fn deserialize<D: Deserializer<'de>>(self, decoder: D) -> Result<Value, D::Error> {
        if *self.remaining == 0 || self.depth > MAX_DEPTH {
            return Err(D::Error::custom("embedded JSON limit"));
        }
        *self.remaining -= 1;
        decoder.deserialize_any(self)
    }
}

impl<'de> Visitor<'de> for Read<'_> {
    type Value = Value;

    fn expecting(&self, out: &mut fmt::Formatter<'_>) -> fmt::Result {
        out.write_str("a bounded JSON value")
    }

    fn visit_unit<E: Error>(self) -> Result<Value, E> {
        Ok(Value::Null)
    }

    fn visit_bool<E: Error>(self, value: bool) -> Result<Value, E> {
        Ok(Value::Bool(value))
    }

    fn visit_i64<E: Error>(self, value: i64) -> Result<Value, E> {
        Ok(Value::from(value))
    }

    fn visit_u64<E: Error>(self, value: u64) -> Result<Value, E> {
        Ok(Value::from(value))
    }

    fn visit_f64<E: Error>(self, value: f64) -> Result<Value, E> {
        serde_json::Number::from_f64(value)
            .map(Value::Number)
            .ok_or_else(|| E::custom("invalid numeric value"))
    }

    fn visit_str<E: Error>(self, value: &str) -> Result<Value, E> {
        if value.len() > MAX_STRING || value.contains('\0') {
            return Err(E::custom("invalid JSON text"));
        }
        Ok(Value::from(value))
    }

    fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Value, A::Error> {
        let mut items = Vec::new();
        while let Some(child) = seq.next_element_seed(Read {
            remaining: self.remaining,
            depth: self.depth + 1,
        })? {
            if items.len() >= 4096 {
                return Err(A::Error::custom("too many entries"));
            }
            items.push(child);
        }
        Ok(Value::Array(items))
    }

    fn visit_map<A: MapAccess<'de>>(self, mut obj: A) -> Result<Value, A::Error> {
        let mut map = Map::new();
        while let Some(name) = obj.next_key::<String>()? {
            // Compare decoded keys. Escaping a character cannot disambiguate
            // a repeated ID, expiry, access flag or other security decision.
            if map.len() >= MAX_PROPERTIES
                || name.len() > 256
                || name.contains(char::is_control)
                || map.contains_key(&name)
            {
                return Err(A::Error::custom("invalid or repeated property"));
            }
            let value = obj.next_value_seed(Read {
                remaining: self.remaining,
                depth: self.depth + 1,
            })?;
            map.insert(name, value);
        }
        Ok(Value::Object(map))
    }
}

fn bounded(input: &str) -> Result<&str, Failure> {
    if input.is_empty() || input.len() > MAX_INPUT || input.contains('\0') {
        return Err(INVALID);
    }
    Ok(input)
}

/// Decode exactly one object or array. Pick the public script using a
/// source-owned selector, or pass the already fetched JSON response.
pub fn document(input: &str) -> Result<Value, Failure> {
    let mut decoder = serde_json::Deserializer::from_str(bounded(input)?);
    let mut remaining = MAX_ITEMS;
    let value = Read {
        remaining: &mut remaining,
        depth: 0,
    }
    .deserialize(&mut decoder)
    .map_err(|_| INVALID)?;
    decoder.end().map_err(|_| INVALID)?;
    if !value.is_array() && !value.is_object() {
        return Err(INVALID);
    }
    Ok(value)
}

fn identifier(name: &str) -> bool {
    let mut bytes = name.bytes();
    bytes
        .next()
        .is_some_and(|b| b.is_ascii_alphabetic() || b == b'_' || b == b'$')
        && bytes.all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'$')
}

/// One exact public assignment to a dotted binding. Accept strict JSON or
/// JSON.parse with a single JSON string literal. No reviver, concatenation,
/// template, comment, prefix statement or executable tail is accepted.
pub fn assigned(input: &str, binding: &str) -> Result<Value, Failure> {
    if binding.len() > 128 || !binding.split('.').all(identifier) {
        return Err(INVALID);
    }
    let mut text = bounded(input)?.trim();
    for keyword in ["var", "let", "const"] {
        if let Some(rest) = text.strip_prefix(keyword)
            && rest.starts_with(char::is_whitespace)
        {
            if binding.contains('.') {
                return Err(INVALID);
            }
            text = rest.trim_start();
            break;
        }
    }
    let rhs = text
        .strip_prefix(binding)
        .ok_or(INVALID)?
        .trim_start()
        .strip_prefix('=')
        .ok_or(INVALID)?
        .trim();
    let rhs = rhs.strip_suffix(';').unwrap_or(rhs).trim_end();
    if let Some(args) = rhs.strip_prefix("JSON.parse") {
        let quoted = args
            .trim_start()
            .strip_prefix('(')
            .and_then(|v| v.strip_suffix(')'))
            .ok_or(INVALID)?;
        let literal: String = serde_json::from_str(quoted).map_err(|_| INVALID)?;
        return document(&literal);
    }
    document(rhs)
}

/// Follow literal object names and canonical decimal array positions.
/// No recursive key search or fallback to a sibling episode. A present null
/// remains distinct from an absent field.
pub fn at<'a>(root: &'a Value, path: &[&str]) -> Result<&'a Value, Failure> {
    if path.len() > MAX_DEPTH {
        return Err(INVALID);
    }
    let mut value = root;
    for &key in path {
        if key.len() > 256 || key.contains(char::is_control) {
            return Err(INVALID);
        }
        value = match value {
            Value::Object(map) => map.get(key),
            Value::Array(items) => {
                if key.len() > 4
                    || key.len() > 1 && key.starts_with('0')
                    || !key.bytes().all(|b| b.is_ascii_digit())
                {
                    return Err(INVALID);
                }
                items.get(key.parse::<usize>().map_err(|_| INVALID)?)
            }
            _ => return Err(INVALID),
        }
        .ok_or(Failure::Unavailable)?;
    }
    Ok(value)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nested_quote_and_array_position_are_exact() {
        let value = assigned(
            r#"window.state = JSON.parse("{\"parts\":[{\"id\":\"a}b\"},null]}");"#,
            "window.state",
        )
        .expect("JSON string");
        assert_eq!(at(&value, &["parts", "0", "id"]), Ok(&Value::from("a}b")));
        assert_eq!(at(&value, &["parts", "1"]), Ok(&Value::Null));
        assert_eq!(at(&value, &["parts", "2"]), Err(Failure::Unavailable));
        for invalid in ["-1", "00", "+1", "*", ""] {
            assert!(at(&value, &["parts", invalid]).is_err());
        }
    }

    #[test]
    fn rejects_ambiguous_fields_and_script_fragments() {
        for text in [
            r#"state={"row":{"open":true,"op\u0065n":false}}"#,
            "state = {} ; call()",
            "state = JSON.parse(\"[]\", transform)",
            "state = JSON.parse(\"[]\" + suffix)",
            "state = window.payload",
            "other.state = []",
            "// state=[]",
            "state = [{a:1}]",
        ] {
            assert_eq!(assigned(text, "state"), Err(INVALID));
        }
        assert!(document(&format!("{}0{}", "[".repeat(33), "]".repeat(33))).is_err());
        let long = format!("[{}]", vec!["0"; 4097].join(","));
        assert!(document(&long).is_err());
    }
}
