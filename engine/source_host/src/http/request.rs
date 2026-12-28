//! HTTP v2 is nested so an older ABI 1 host sees no URL to fetch. The guest
//! can choose content encodings but cannot set credentials or transport headers.
use super::extended::{INVALID, LIMIT, PERMISSION, UNSUPPORTED};
use serde::{Deserialize, Deserializer};
use std::collections::BTreeMap;

const MAX_UPLOAD: usize = 128 * 1024;
pub(super) const CHUNK: usize = 256 * 1024;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Command {
    op: String,
    version: u32,
    #[serde(deserialize_with = "crate::media::object")]
    request: WireRequest,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct WireRequest {
    url: String,
    #[serde(default = "get")]
    method: String,
    #[serde(default, deserialize_with = "headers")]
    headers: BTreeMap<String, String>,
    body: Option<Body>,
    #[serde(default)]
    allow_redirects: bool,
    #[serde(default)]
    use_cookies: bool,
    #[serde(default)]
    bearer: bool,
    timeout_ms: Option<u32>,
    #[serde(default)]
    retries: u8,
    #[serde(default)]
    bytes: bool,
}

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
enum Body {
    Text { text: String },
    Json { text: String },
    Form { fields: Vec<(String, String)> },
    Multipart { parts: Vec<Part> },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Part {
    name: String,
    filename: Option<String>,
    content_type: Option<String>,
    data: Vec<u8>,
}

pub(super) struct Request {
    pub url: String,
    pub method: String,
    pub headers: Vec<(String, String)>,
    pub body: Option<Vec<u8>>,
    pub redirects: bool,
    pub cookies: bool,
    pub bearer: bool,
    pub timeout_ms: Option<u32>,
    pub retries: u8,
    pub bytes: bool,
    pub range: Option<(u64, u64)>,
}

fn get() -> String {
    "GET".into()
}

fn headers<'de, D: Deserializer<'de>>(d: D) -> Result<BTreeMap<String, String>, D::Error> {
    struct Headers;
    impl<'de> serde::de::Visitor<'de> for Headers {
        type Value = BTreeMap<String, String>;
        fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.write_str("request headers")
        }
        fn visit_map<A: serde::de::MapAccess<'de>>(
            self,
            mut map: A,
        ) -> Result<Self::Value, A::Error> {
            let mut out = BTreeMap::new();
            while let Some((name, value)) = map.next_entry::<String, String>()? {
                if out.len() == 12 || out.insert(name.to_ascii_lowercase(), value).is_some() {
                    return Err(serde::de::Error::custom("invalid headers"));
                }
            }
            Ok(out)
        }
    }
    d.deserialize_map(Headers)
}

pub(super) fn interval(value: &str) -> Option<(u64, u64)> {
    let (a, b) = value.split_once('-')?;
    if !a.bytes().chain(b.bytes()).all(|n| n.is_ascii_digit()) {
        return None;
    }
    let (start, end) = (a.parse::<u64>().ok()?, b.parse::<u64>().ok()?);
    (start <= end && end - start < CHUNK as u64).then_some((start, end))
}

pub(crate) const REQUEST_DEFAULTS: &[(&str, &str)] =
    &[("user-agent", "Omnira/1"), ("accept-encoding", "identity")];

impl Request {
    pub fn parse(raw: &[u8]) -> Result<Self, String> {
        if raw.len() > 512 * 1024 {
            return Err(LIMIT.into());
        }
        #[derive(Deserialize)]
        struct Object(#[serde(deserialize_with = "crate::media::object")] Command);
        let Object(command) = serde_json::from_slice(raw).map_err(|_| INVALID)?;
        if command.version != 2 || command.op != "request" {
            return Err(UNSUPPORTED.into());
        }
        let req = command.request;
        if !matches!(
            req.method.as_str(),
            "GET" | "HEAD" | "POST" | "PUT" | "PATCH" | "DELETE"
        ) {
            return Err(UNSUPPORTED.into());
        }
        let safe = matches!(req.method.as_str(), "GET" | "HEAD");
        if (safe && req.body.is_some())
            || (!safe && (req.retries != 0 || req.allow_redirects))
            || req.retries > 2
            || req.timeout_ms == Some(0)
        {
            return Err(INVALID.into());
        }
        for (name, value) in &req.headers {
            if !matches!(
                name.as_str(),
                "accept"
                    | "accept-language"
                    | "range"
                    | "if-range"
                    | "if-match"
                    | "if-none-match"
                    | "if-modified-since"
                    | "if-unmodified-since"
            ) || value.is_empty()
                || value.len() > 1024
                || !value.bytes().all(|c| (32..=126).contains(&c))
                || value.to_ascii_lowercase().contains("text/event-stream")
            {
                return Err(PERMISSION.into());
            }
        }
        let range = match req.headers.get("range") {
            Some(s) if req.method == "GET" => {
                Some(s.strip_prefix("bytes=").and_then(interval).ok_or(INVALID)?)
            }
            Some(_) => return Err(INVALID.into()),
            None if req.headers.contains_key("if-range") => return Err(INVALID.into()),
            None => None,
        };
        let mut headers: Vec<_> = req.headers.into_iter().collect();
        headers.extend(
            REQUEST_DEFAULTS
                .iter()
                .map(|&(key, value)| (key.to_owned(), value.to_owned())),
        );
        let body = if let Some(body) = req.body {
            let (kind, data) = body.encode(raw)?;
            if data.len() > MAX_UPLOAD {
                return Err(LIMIT.into());
            }
            headers.push(("content-type".into(), kind));
            Some(data)
        } else {
            None
        };
        Ok(Self {
            url: req.url,
            method: req.method,
            headers,
            body,
            redirects: req.allow_redirects,
            cookies: req.use_cookies,
            bearer: req.bearer,
            timeout_ms: req.timeout_ms,
            retries: req.retries,
            bytes: req.bytes,
            range,
        })
    }

    pub fn write(&self) -> bool {
        !matches!(self.method.as_str(), "GET" | "HEAD")
    }
}

impl Body {
    fn encode(self, raw: &[u8]) -> Result<(String, Vec<u8>), String> {
        match self {
            Self::Text { text } => Ok(("text/plain; charset=utf-8".into(), text.into_bytes())),
            Self::Json { text } => {
                if text.len() > MAX_UPLOAD {
                    return Err(LIMIT.into());
                }
                serde_json::from_str::<serde_json::Value>(&text).map_err(|_| INVALID)?;
                Ok(("application/json".into(), text.into_bytes()))
            }
            Self::Form { fields } => {
                if fields.is_empty() || fields.len() > 128 {
                    return Err(LIMIT.into());
                }
                let mut form = url::form_urlencoded::Serializer::new(String::new());
                for (name, value) in fields {
                    if name.is_empty() || name.len() > 128 || value.len() > 16 * 1024 {
                        return Err(LIMIT.into());
                    }
                    form.append_pair(&name, &value);
                }
                Ok((
                    "application/x-www-form-urlencoded".into(),
                    form.finish().into_bytes(),
                ))
            }
            Self::Multipart { parts } => multipart(parts, raw),
        }
    }
}

fn token(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 128
        && !matches!(s, "." | "..")
        && s.bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"._+-".contains(&c))
}

fn multipart(parts: Vec<Part>, raw: &[u8]) -> Result<(String, Vec<u8>), String> {
    if !(1..=16).contains(&parts.len()) {
        return Err(LIMIT.into());
    }
    let boundary = format!("nr-{}", crate::runtime::sha256_hex(raw));
    let mut out = Vec::new();
    for part in parts {
        if !token(&part.name)
            || part.filename.as_deref().is_some_and(|s| !token(s))
            || part
                .data
                .windows(boundary.len())
                .any(|s| s == boundary.as_bytes())
        {
            return Err(INVALID.into());
        }
        let mut header = format!(
            "--{boundary}\r\nContent-Disposition: form-data; name=\"{}\"",
            part.name
        );
        if let Some(file) = part.filename {
            header.push_str(&format!("; filename=\"{file}\""));
        }
        if let Some(kind) = part.content_type {
            let (a, b) = kind.split_once('/').ok_or(INVALID)?;
            if !token(a) || !token(b) || a.eq_ignore_ascii_case("multipart") {
                return Err(INVALID.into());
            }
            header.push_str(&format!("\r\nContent-Type: {kind}"));
        }
        if out.len() + header.len() + part.data.len() + 6 > MAX_UPLOAD {
            return Err(LIMIT.into());
        }
        out.extend_from_slice(header.as_bytes());
        out.extend_from_slice(b"\r\n\r\n");
        out.extend_from_slice(&part.data);
        out.extend_from_slice(b"\r\n");
    }
    out.extend_from_slice(format!("--{boundary}--\r\n").as_bytes());
    Ok((format!("multipart/form-data; boundary={boundary}"), out))
}
