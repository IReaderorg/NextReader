//! HTTP/1.1 server for the web reader, JSON RPC and bounded document transfers.

mod document;
mod update;
mod web_gzip;

use crate::{
    ServerState,
    origin::{Headers, Rejection},
    rpc,
};
use nextreader_engine::data::{
    telemetry::{Layer, Metrics, Trace},
    trace_scope,
};
use serde_json::{Value, json};
use std::fs;
use std::io::{Read, Write};
use std::net::TcpStream;
use std::path::{Component, Path, PathBuf};
use std::time::Duration;

const MAX_HEADER_BYTES: usize = 64 * 1024;
/// Large enough for base64-encoded 128 MiB library backups.
const MAX_BODY_BYTES: usize = 192 * 1024 * 1024;

struct Request {
    method: String,
    path: String,
    body: Vec<u8>,
}

struct Response {
    status: u16,
    reason: &'static str,
    content_type: &'static str,
    body: Vec<u8>,
    variant: web_gzip::Variant,
    operation: Option<String>,
}

impl Response {
    fn json(status: u16, reason: &'static str, body: Value) -> Self {
        Self {
            status,
            reason,
            content_type: "application/json; charset=utf-8",
            body: body.to_string().into_bytes(),
            variant: web_gzip::Variant::Ordinary,
            operation: None,
        }
    }

    fn text(status: u16, reason: &'static str, body: impl Into<String>) -> Self {
        Self {
            status,
            reason,
            content_type: "text/plain; charset=utf-8",
            body: body.into().into_bytes(),
            variant: web_gzip::Variant::Ordinary,
            operation: None,
        }
    }

    fn bytes(status: u16, reason: &'static str, content_type: &'static str, body: Vec<u8>) -> Self {
        Self {
            status,
            reason,
            content_type,
            body,
            variant: web_gzip::Variant::Ordinary,
            operation: None,
        }
    }
}

pub fn handle_connection(stream: TcpStream, state: &ServerState) -> std::io::Result<()> {
    match &state.lan_tls {
        Some(tls) => tls.serve(&stream, state),
        None => exchange(&stream, &stream, state),
    }
}

pub(super) fn exchange(
    mut stream: impl Read + Write,
    socket: &TcpStream,
    state: &ServerState,
) -> std::io::Result<()> {
    let (mut request, headers) = match read_head(&mut stream) {
        Ok(Some(request)) => request,
        Ok(None) => return Ok(()),
        Err(message) => {
            let response = Response::text(400, "Bad Request", message);
            return write_response(&mut stream, &response, false, None);
        }
    };

    let head_only = request.method == "HEAD";
    let origin = match headers.authorize(
        socket.local_addr()?,
        state.lan_tls.is_some(),
        &request.method,
        &request.path,
        state.config.allowed_origin.as_deref(),
    ) {
        Ok(grant) => grant,
        Err(reason) => {
            let response = match reason {
                Rejection::Forbidden => {
                    Response::text(403, "Forbidden", "request origin is not allowed")
                }
                Rejection::MediaType => {
                    Response::text(415, "Unsupported Media Type", "expected application/json")
                }
            };
            return write_response(&mut stream, &response, head_only, None);
        }
    };
    socket.set_read_timeout(Some(Duration::from_secs(120)))?;
    if let Some(expectation) = &headers.expect {
        if !expectation.eq_ignore_ascii_case("100-continue")
            || request.method != "POST"
            || request.path != "/rpc"
            || headers.document_upload()
        {
            return write_response(
                &mut stream,
                &Response::text(417, "Expectation Failed", "unsupported expectation"),
                head_only,
                origin,
            );
        }
        write!(stream, "HTTP/1.1 100 Continue\r\n")?;
        if let Some(endpoint) = state
            .registration
            .as_ref()
            .and_then(|r| r.endpoint.as_ref())
        {
            write!(stream, "NextReader-Instance: {}\r\n", endpoint.instance)?;
            // Optional compatibility signal for a tool-launched loopback workspace.
            // Instance verification remains mandatory and grants no permissions.
            if let Ok(key) = std::env::var("NEXTREADER_SERVED_WORKSPACE")
                && key.len() == 64
                && key.bytes().all(|b| b.is_ascii_hexdigit())
            {
                write!(stream, "NextReader-Workspace: {key}\r\n")?;
            }
        }
        write!(stream, "\r\n")?;
        stream.flush()?;
    }
    // Authorization and connection deadlines also apply to this framing.
    // The bytes already read with the headers belong to the same body.
    if request.method == "POST" && request.path == "/rpc" && headers.document_upload() {
        let response = document::receive(state, &headers, &request.body, &mut stream);
        write_response(&mut stream, &response, false, origin)?;
        return stream.flush();
    }
    if let Err(message) = read_body(&mut stream, &headers, &mut request.body) {
        return write_response(
            &mut stream,
            &Response::text(400, "Bad Request", message),
            head_only,
            origin,
        );
    }
    let response = if request.method == "OPTIONS" {
        Response::bytes(204, "No Content", "text/plain; charset=utf-8", Vec::new())
    } else if request.method == "GET" || request.method == "HEAD" {
        route_get(state, &request, &headers)
    } else if request.method == "POST" {
        route_post(state, request, socket)
    } else {
        Response::text(405, "Method Not Allowed", "method not allowed")
    };

    write_response(&mut stream, &response, head_only, origin)?;
    let _ = stream.flush();
    Ok(())
}

fn read_head(stream: &mut impl Read) -> Result<Option<(Request, Headers)>, String> {
    let mut buffer = Vec::with_capacity(8192);
    let mut chunk = [0u8; 8192];
    let header_end = loop {
        if let Some(position) = find_header_end(&buffer)
            && position <= MAX_HEADER_BYTES
        {
            break position;
        }
        if buffer.len() > MAX_HEADER_BYTES {
            return Err("request headers too large".into());
        }
        match stream.read(&mut chunk) {
            Ok(0) if buffer.is_empty() => return Ok(None),
            Ok(0) => return Err("connection closed while reading headers".into()),
            Ok(read) => buffer.extend_from_slice(&chunk[..read]),
            Err(error)
                if error.kind() == std::io::ErrorKind::WouldBlock
                    || error.kind() == std::io::ErrorKind::TimedOut =>
            {
                return Err("timed out reading request".into());
            }
            Err(error) => return Err(format!("cannot read request: {error}")),
        }
    };

    let head =
        std::str::from_utf8(&buffer[..header_end]).map_err(|_| "malformed request header")?;
    let mut lines = head.split("\r\n");
    let request_line = lines.next().unwrap_or("");
    let mut parts = request_line.split(' ');
    let method = parts.next().unwrap_or("").to_ascii_uppercase();
    let target = parts.next().unwrap_or_default();
    if method.is_empty()
        || !target.starts_with('/')
        || !matches!(parts.next(), Some("HTTP/1.1" | "HTTP/1.0"))
        || parts.next().is_some()
    {
        return Err("malformed request line".into());
    }
    let path = target.split(['?', '#']).next().unwrap_or("/").to_string();

    let mut headers = Headers::parse(lines)?;
    headers.no_transform |= target != path;
    let body = buffer[header_end + 4..].to_vec();
    Ok(Some((Request { method, path, body }, headers)))
}

fn read_body(stream: &mut impl Read, headers: &Headers, body: &mut Vec<u8>) -> Result<(), String> {
    let length = headers
        .length
        .as_deref()
        .map(str::parse::<usize>)
        .transpose()
        .map_err(|_| "invalid Content-Length".to_string())?
        .unwrap_or(0);
    if length > MAX_BODY_BYTES {
        return Err(format!("request body exceeds {MAX_BODY_BYTES} bytes"));
    }
    if body.len() > length {
        body.truncate(length);
    }
    let mut part = vec![0u8; (length - body.len()).min(64 * 1024)];
    while body.len() < length {
        let remaining = (length - body.len()).min(part.len());
        match stream.read(&mut part[..remaining]) {
            Ok(0) => return Err("connection closed while reading body".into()),
            Ok(read) => body.extend_from_slice(&part[..read]),
            Err(error) => return Err(format!("cannot read request body: {error}")),
        }
    }

    Ok(())
}

fn find_header_end(buffer: &[u8]) -> Option<usize> {
    buffer.windows(4).position(|window| window == b"\r\n\r\n")
}

fn route_get(state: &ServerState, request: &Request, headers: &Headers) -> Response {
    match request.path.as_str() {
        "/health" if state.lan_tls.is_some() => Response::json(
            200,
            "OK",
            json!({
                "ok": true, "service": "nextreader-server"
            }),
        ),
        "/health" => Response::json(
            200,
            "OK",
            json!({
                "ok": true,
                "service": "nextreader-server",
                "dataDir": state.config.data_dir.to_string_lossy(),
                "webRoot": state.config.web_root.as_ref().map(|p| p.to_string_lossy().into_owned()),
            }),
        ),
        _ => serve_static(state, &request.path, headers),
    }
}

fn route_post(state: &ServerState, request: Request, socket: &TcpStream) -> Response {
    if request.path != "/rpc" {
        return Response::text(404, "Not Found", "unknown endpoint");
    }
    let payload: Value = match serde_json::from_slice(&request.body) {
        Ok(value) => value,
        Err(error) => {
            return Response::json(
                400,
                "Bad Request",
                json!({ "ok": false, "error": format!("invalid JSON body: {error}") }),
            );
        }
    };
    // The parsed envelope owns its strings. Release the raw request before
    // opening a document and borrow params rather than copying all base64 data.
    let request_bytes = request.body.len() as u64;
    drop(request.body);
    let method = match payload.get("method").and_then(Value::as_str) {
        Some(method) if !method.is_empty() => method,
        _ => {
            return Response::json(
                400,
                "Bad Request",
                json!({ "ok": false, "error": "missing 'method'" }),
            );
        }
    };
    let params = payload.get("params").unwrap_or(&Value::Null);
    let terminal = payload.get("terminal").is_some();
    if terminal {
        let expected = state
            .registration
            .as_ref()
            .and_then(|r| r.endpoint.as_ref());
        if expected.is_none_or(|e| payload["terminal"].as_str() != Some(&e.instance)) {
            return Response::text(403, "Forbidden", "unknown local instance");
        }
    }
    // Only the verified terminal can continue a local CLI trace. In particular,
    // never persist an identifier supplied by a browser or a remote client.
    let trace = if terminal {
        payload["operationId"]
            .as_str()
            .and_then(|id| Trace::start(&state.config.data_dir, Some(id), Layer::Http, method))
    } else {
        Trace::start(&state.config.data_dir, None, Layer::Http, method)
    };
    // The optional answer encoding applies only to explicitly supported
    // browser calls. No redirects, retries or second invocation on failure.
    if !terminal
        && payload.get("resultEncoding").and_then(Value::as_str) == Some("bytes-v1")
        && let Some(result) =
            trace_scope::during(trace.as_ref(), || rpc::binary_result(state, method, params))
    {
        return match result {
            Ok(Some(bytes)) => {
                let mut response =
                    Response::bytes(200, "OK", "application/vnd.nextreader.bytes.v1", bytes);
                if let Some(trace) = trace {
                    response.operation = Some(trace.id().to_owned());
                    complete_trace(trace, method, request_bytes, None, || response)
                } else {
                    response
                }
            }
            // Null covers and failures keep all existing JSON semantics.
            other => rpc_response(trace, method, request_bytes, || match other {
                Err(error) => json!({"ok":false,"error":error}),
                Ok(_) => json!({"ok":true,"result":null}),
            }),
        };
    }
    rpc_response(trace, method, request_bytes, || {
        if terminal {
            let cancelled = || {
                matches!(
                    method,
                    "terminal_update_book"
                        | "translation_start_exclusive"
                        | "translation_control"
                        | "translation_clear_reviewed"
                ) && update::disconnected(socket)
            };
            match rpc::terminal_with_cancel(state, method, params, &cancelled) {
                Ok(value) => json!({"ok":true,"result":value}),
                Err(error) => json!({"ok":false,"error":error}),
            }
        } else {
            rpc::envelope(state, method, params)
        }
    })
}

fn rpc_response(
    trace: Option<Trace>,
    method: &str,
    request_bytes: u64,
    operation: impl FnOnce() -> Value,
) -> Response {
    let mut response = trace_scope::during(trace.as_ref(), operation);
    let Some(trace) = trace else {
        return Response::json(200, "OK", response);
    };
    let error = response["error"].as_str().map(|message| {
        if message.len() <= 96 {
            message.to_owned()
        } else {
            "failure".to_owned()
        }
    });
    response["operationId"] = trace.id().into();
    complete_trace(trace, method, request_bytes, error.as_deref(), || {
        Response::json(200, "OK", response)
    })
}

fn complete_trace(
    trace: Trace,
    method: &str,
    request_bytes: u64,
    error: Option<&str>,
    encode: impl FnOnce() -> Response,
) -> Response {
    let bridge = trace.child(Layer::Bridge, method);
    let result = encode();
    let metrics = Metrics {
        request_bytes: Some(request_bytes),
        response_bytes: Some(result.body.len() as u64),
        ..Metrics::default()
    };
    bridge.finish(None, metrics);
    trace.finish(error, metrics);
    result
}

fn serve_static(state: &ServerState, raw_path: &str, headers: &Headers) -> Response {
    let Some(root) = state.config.web_root.as_ref() else {
        return Response::text(
            503,
            "Service Unavailable",
            "No Flutter web build found. Run `flutter build web` in app/ or pass --web-root.",
        );
    };
    let decoded = match percent_decode(raw_path) {
        Some(path) => path,
        None => return Response::text(400, "Bad Request", "invalid path encoding"),
    };
    let relative = decoded.trim_start_matches('/');
    let Some(safe) = safe_join(root, relative) else {
        return Response::text(403, "Forbidden", "invalid path");
    };
    if safe.is_file() {
        return web_gzip::serve(state, headers, raw_path, &safe)
            .unwrap_or_else(|| file_response(&safe));
    }
    if !relative.contains('.')
        && let Some(index) = safe_join(root, "index.html")
        && index.is_file()
    {
        return file_response(&index);
    }
    Response::text(404, "Not Found", "not found")
}

fn safe_join(root: &Path, relative: &str) -> Option<PathBuf> {
    let mut out = root.to_path_buf();
    for component in Path::new(relative).components() {
        match component {
            Component::Normal(part) => out.push(part),
            Component::CurDir => {}
            _ => return None,
        }
    }
    if out.is_file() {
        let canonical = out.canonicalize().ok()?;
        if !canonical.starts_with(root.canonicalize().ok()?) {
            return None;
        }
        return Some(canonical);
    }
    Some(out)
}

fn file_response(path: &Path) -> Response {
    match fs::read(path) {
        Ok(bytes) => Response::bytes(200, "OK", content_type(path), bytes),
        Err(_) => Response::text(500, "Internal Server Error", "cannot read file"),
    }
}

fn content_type(path: &Path) -> &'static str {
    let extension = path
        .extension()
        .and_then(|ext| ext.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    match extension.as_str() {
        "html" | "htm" => "text/html; charset=utf-8",
        "js" | "mjs" => "text/javascript; charset=utf-8",
        "css" => "text/css; charset=utf-8",
        "json" => "application/json; charset=utf-8",
        "wasm" => "application/wasm",
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "svg" => "image/svg+xml",
        "ico" => "image/x-icon",
        "ttf" => "font/ttf",
        "otf" => "font/otf",
        "woff" => "font/woff",
        "woff2" => "font/woff2",
        "txt" => "text/plain; charset=utf-8",
        "map" => "application/json; charset=utf-8",
        _ => "application/octet-stream",
    }
}

fn percent_decode(raw: &str) -> Option<String> {
    let bytes = raw.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut index = 0;
    while index < bytes.len() {
        match bytes[index] {
            b'%' => {
                let hex = raw.get(index + 1..index + 3)?;
                let value = u8::from_str_radix(hex, 16).ok()?;
                out.push(value);
                index += 3;
            }
            byte => {
                out.push(byte);
                index += 1;
            }
        }
    }
    String::from_utf8(out).ok()
}

fn write_response(
    stream: &mut impl Write,
    response: &Response,
    head_only: bool,
    origin: Option<&str>,
) -> std::io::Result<()> {
    let cors = if let Some(value) = origin {
        format!(
            "Access-Control-Allow-Origin: {value}\r\n\
             Access-Control-Allow-Headers: content-type\r\n\
             Access-Control-Expose-Headers: NextReader-Document, NextReader-Recovery, NextReader-Operation, NextReader-Illustrated-Recovery\r\n\
             Access-Control-Allow-Methods: GET, HEAD, POST, OPTIONS\r\n"
        )
    } else {
        String::new()
    };
    // Advertise the optional representation without an extra negotiation
    // request. Older web clients continue to send JSON to the same endpoint.
    let upload = if response.status == 200 && response.content_type.starts_with("application/json")
    {
        "NextReader-Document: 1\r\nNextReader-Recovery: 1\r\nNextReader-Illustrated-Recovery: 1\r\n"
    } else {
        ""
    };
    let operation = response
        .operation
        .as_deref()
        .map(|id| format!("NextReader-Operation: {id}\r\n"))
        .unwrap_or_default();
    let head = format!(
        "HTTP/1.1 {} {}\r\nContent-Type: {}\r\nContent-Length: {}\r\n\
         Connection: close\r\n{}X-Content-Type-Options: nosniff\r\n\
         X-Frame-Options: SAMEORIGIN\r\n{cors}{upload}{operation}Cache-Control: no-store\r\n\r\n",
        response.status,
        response.reason,
        response.content_type,
        response.body.len(),
        response.variant.fields(),
    )
    .into_bytes();
    stream.write_all(&head)?;
    if !head_only {
        stream.write_all(&response.body)?;
    }
    Ok(())
}
