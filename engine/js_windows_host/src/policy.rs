//! The child can suggest requests but never choose its own permissions or budget.
//! Only authenticated app input supplies grants. The parent still verifies DNS,
//! connection addresses, redirects and decompressed response sizes independently.
use nextreader_js_wire::{
    Event, MAX_INBOUND, MAX_OUTBOUND, Reply, Start, VERSION, invalid, read_frame, write_frame,
};
use serde::{Deserialize, de::IgnoredAny};
use std::{
    collections::BTreeMap,
    io::{self, Read, Write},
    time::{Duration, Instant},
};
use url::Url;

#[derive(Deserialize)]
struct Header {
    v: u8,
    #[serde(rename = "type")]
    kind: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Request {
    method: String,
    url: String,
    headers: BTreeMap<String, String>,
    body: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Terminal {
    v: u8,
    #[serde(rename = "type")]
    kind: String,
    output: Option<IgnoredAny>,
    error: Option<IgnoredAny>,
}

type WorkerEvent = Event<Request, IgnoredAny, IgnoredAny>;

fn valid_headers(headers: &BTreeMap<String, String>, allowed: &[&str]) -> bool {
    headers.len() <= allowed.len()
        && headers.iter().all(|(name, value)| {
            allowed.contains(&name.as_str()) && !value.chars().any(char::is_control)
        })
        && headers
            .iter()
            .map(|(name, value)| name.len() + value.len())
            .sum::<usize>()
            <= 16 << 10
}

fn origin(raw: &str) -> io::Result<String> {
    if raw.len() > 4096
        || !raw.starts_with("https://")
        || raw.contains('\\')
        || raw.chars().any(|c| c.is_control() || c.is_whitespace())
    {
        return Err(invalid());
    }
    let parsed = Url::parse(raw).map_err(|_| invalid())?;
    let domain = parsed.domain().ok_or_else(invalid)?;
    if parsed.scheme() != "https"
        || parsed.port().is_some()
        || parsed.password().is_some()
        || !parsed.username().is_empty()
        || parsed.fragment().is_some()
        || !domain.contains('.')
        || domain.len() > 253
        || domain.split('.').any(|label| {
            label.is_empty()
                || label.len() > 63
                || label.starts_with('-')
                || label.ends_with('-')
                || !label
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'-')
        })
        || [
            ".localhost",
            ".local",
            ".internal",
            ".lan",
            ".home",
            ".home.arpa",
            ".onion",
        ]
        .iter()
        .any(|s| domain.ends_with(s))
    {
        return Err(invalid());
    }
    let origin = parsed.origin().ascii_serialization();
    if parsed.as_str() != raw && raw != origin {
        return Err(invalid());
    }
    Ok(origin)
}

fn validate_start(raw: &[u8]) -> io::Result<Vec<String>> {
    let start: Start = serde_json::from_slice(raw)?;
    if start.v != VERSION
        || start.kind != "run"
        || start.id.is_empty()
        || start.id.len() > 180
        || start.script.len() > 3 << 20
        || start.script.contains('\0')
    {
        return Err(invalid());
    }
    for grant in &start.origins {
        if origin(grant)? != *grant {
            return Err(invalid());
        }
    }
    Ok(start.origins)
}

fn validate_request(request: &Request, grants: &[String]) -> io::Result<()> {
    if !grants.contains(&origin(&request.url)?)
        || !(request.method == "POST" || (request.method == "GET" && request.body.is_none()))
        || request.body.as_ref().is_some_and(|v| v.len() > 64 << 10)
        || !valid_headers(
            &request.headers,
            &[
                "accept",
                "accept-language",
                "content-type",
                "x-requested-with",
            ],
        )
    {
        return Err(invalid());
    }
    Ok(())
}

fn validate_response(data: &[u8], expected: u32, max_bytes: usize) -> io::Result<usize> {
    match serde_json::from_slice(data)? {
        Reply::Response {
            v: VERSION,
            serial,
            status,
            headers,
            body,
        } if serial == expected
            && (200..=599).contains(&status)
            && !(300..400).contains(&status)
            && body.len() <= max_bytes
            && valid_headers(
                &headers,
                &["content-type", "content-language", "retry-after"],
            ) =>
        {
            Ok(body.len())
        }
        Reply::Denied { v: VERSION, serial } | Reply::Cancel { v: VERSION, serial }
            if serial == expected =>
        {
            Ok(0)
        }
        _ => Err(invalid()),
    }
}

pub fn relay(
    app_input: impl Read,
    mut app_output: impl Write,
    child_output: impl Read,
    mut child_input: impl Write,
    mut arm_deadline: impl FnMut(Option<Instant>) -> io::Result<()>,
) -> io::Result<()> {
    let mut app = app_input.take(MAX_INBOUND);
    let mut child = child_output.take(MAX_OUTBOUND);
    let data = read_frame(&mut app)?;
    let grants = validate_start(&data)?;
    write_frame(&mut child_input, &data)?;
    let mut available: usize = 8 << 20;
    for expected in 1..=13 {
        let event = read_frame(&mut child)?;
        let header: Header = serde_json::from_slice(&event)?;
        if header.v != VERSION {
            return Err(invalid());
        }
        if header.kind == "result" || header.kind == "error" {
            let value: Terminal = serde_json::from_slice(&event)?;
            if value.v != VERSION
                || value.output.is_some() != (value.kind == "result")
                || value.error.is_some() != (value.kind == "error")
            {
                return Err(invalid());
            }
            return write_frame(&mut app_output, &event);
        }
        if expected > 12 || header.kind != "fetch" || event.len() > 128 << 10 {
            return Err(invalid());
        }
        let WorkerEvent::Fetch {
            v: VERSION,
            serial,
            request,
            max_bytes,
            remaining_ms,
        } = serde_json::from_slice(&event)?
        else {
            return Err(invalid());
        };
        if serial != expected
            || !(1..=12000).contains(&remaining_ms)
            || !(1..=available.min(2 << 20)).contains(&max_bytes)
        {
            return Err(invalid());
        }
        validate_request(&request, &grants)?;
        let deadline = Instant::now() + Duration::from_millis(remaining_ms);
        arm_deadline(Some(deadline))?;
        write_frame(&mut app_output, &event)?;
        let response = read_frame(&mut app)?;
        available -= validate_response(&response, serial, max_bytes)?;
        if Instant::now() >= deadline {
            return Err(io::ErrorKind::TimedOut.into());
        }
        write_frame(&mut child_input, &response)?;
        arm_deadline(None)?;
    }
    Err(invalid())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};

    fn push(buffer: &mut Vec<u8>, payload: Value) {
        let raw = serde_json::to_vec(&payload).expect("serialize fixture");
        buffer.extend((raw.len() as u32).to_be_bytes());
        buffer.extend(raw);
    }

    fn run() -> Vec<u8> {
        let mut request = vec![];
        push(
            &mut request,
            json!({
                "v":1,"type":"run","id":"fixture","script":"exports.default={id:'fixture'}",
                "origins":["https://catalog.example.org"],
                "operation":{"kind":"search","term":"x","page":1},
            }),
        );
        request
    }

    fn fetch() -> Value {
        json!({"v":1,"type":"fetch","serial":1,"maxBytes":10,"remainingMs":500,
            "request":{"url":"https://catalog.example.org/page","method":"GET","headers":{},"body":null}})
    }

    #[test]
    fn compromised_child_cannot_grant_itself_an_origin_or_forge_a_method() {
        for (field, value) in [
            ("url", json!("http://catalog.example.org/page")),
            (
                "url",
                json!("https://catalog.example.org@evil.example.org/"),
            ),
            ("url", json!("https://catalog.example.org:8443/")),
            ("url", json!("https://127.0.0.1/")),
            ("url", json!("https://foreign.example.org/")),
            ("method", json!("CONNECT")),
            ("headers", json!({"cookie":"blocked"})),
            ("body", json!("invalid GET")),
        ] {
            let mut event = fetch();
            event["request"][field] = value;
            let mut out = vec![];
            let mut simulated = vec![];
            push(&mut simulated, event);
            assert!(
                relay(
                    run().as_slice(),
                    &mut out,
                    simulated.as_slice(),
                    &mut vec![],
                    |_| Ok(())
                )
                .is_err()
            );
            assert!(out.is_empty());
        }
    }

    #[test]
    fn rejects_stale_oversized_credential_and_redirect_replies_before_forwarding() {
        for (field, value) in [
            ("serial", json!(2)),
            ("status", json!(301)),
            ("headers", json!({"set-cookie":"blocked"})),
            ("body", json!("雪雪雪雪")),
        ] {
            let mut reply =
                json!({"v":1,"type":"response","serial":1,"status":200,"headers":{},"body":"ok"});
            reply[field] = value;
            let mut app = run();
            push(&mut app, reply);
            let mut child = vec![];
            push(&mut child, fetch());
            let mut forwarded = vec![];
            assert!(
                relay(
                    app.as_slice(),
                    &mut vec![],
                    child.as_slice(),
                    &mut forwarded,
                    |_| Ok(())
                )
                .is_err()
            );
            assert_eq!(forwarded, run());
        }
    }

    #[test]
    fn malformed_worker_frames_are_never_forwarded() {
        for framed in [
            vec![0, 0],
            vec![0, 0, 0, 0],
            vec![255; 4],
            vec![0, 0, 0, 1, b'{'],
        ] {
            let mut out = vec![];
            assert!(
                relay(
                    run().as_slice(),
                    &mut out,
                    framed.as_slice(),
                    &mut vec![],
                    |_| Ok(())
                )
                .is_err()
            );
            assert!(out.is_empty());
        }
    }
}
