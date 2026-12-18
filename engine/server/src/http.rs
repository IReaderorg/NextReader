//! Minimal HTTP/1.1 server: static web build + JSON RPC endpoint.

use crate::{ServerState, rpc};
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
    cache: bool,
}

impl Response {
    fn json(status: u16, reason: &'static str, body: Value) -> Self {
        Self {
            status,
            reason,
            content_type: "application/json; charset=utf-8",
            body: body.to_string().into_bytes(),
            cache: false,
        }
    }

    fn text(status: u16, reason: &'static str, body: impl Into<String>) -> Self {
        Self {
            status,
            reason,
            content_type: "text/plain; charset=utf-8",
            body: body.into().into_bytes(),
            cache: false,
        }
    }

    fn bytes(status: u16, reason: &'static str, content_type: &'static str, body: Vec<u8>) -> Self {
        Self {
            status,
            reason,
            content_type,
            body,
            cache: false,
        }
    }
}

pub fn handle_connection(mut stream: TcpStream, state: &ServerState) -> std::io::Result<()> {
    let request = match read_request(&mut stream) {
        Ok(Some(request)) => request,
        Ok(None) => return Ok(()),
        Err(message) => {
            let response = Response::text(400, "Bad Request", message);
            write_response(&mut stream, &response, false)?;
            return Ok(());
        }
    };

    let response = if request.method == "OPTIONS" {
        Response::bytes(204, "No Content", "text/plain; charset=utf-8", Vec::new())
    } else if request.method == "GET" || request.method == "HEAD" {
        route_get(state, &request)
    } else if request.method == "POST" {
        route_post(state, &request)
    } else {
        Response::text(405, "Method Not Allowed", "method not allowed")
    };

    write_response(&mut stream, &response, request.method == "HEAD")?;
    let _ = stream.flush();
    Ok(())
}

fn read_request(stream: &mut TcpStream) -> Result<Option<Request>, String> {
    let mut buffer = Vec::with_capacity(8192);
    let mut chunk = [0u8; 8192];
    let header_end = loop {
        if let Some(position) = find_header_end(&buffer) {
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

    let head = String::from_utf8_lossy(&buffer[..header_end]).into_owned();
    let mut lines = head.split("\r\n");
    let request_line = lines.next().unwrap_or("");
    let mut parts = request_line.split_whitespace();
    let method = parts.next().unwrap_or("").to_ascii_uppercase();
    let target = parts.next().unwrap_or("/").to_string();
    if method.is_empty() {
        return Err("malformed request line".into());
    }
    let path = target.split(['?', '#']).next().unwrap_or("/").to_string();

    let mut headers = Vec::new();
    for line in lines {
        if let Some((name, value)) = line.split_once(':') {
            headers.push((name.trim().to_ascii_lowercase(), value.trim().to_string()));
        }
    }

    let length = headers
        .iter()
        .find(|(name, _)| name == "content-length")
        .map(|(_, value)| value.parse::<usize>())
        .transpose()
        .map_err(|_| "invalid Content-Length".to_string())?
        .unwrap_or(0);
    if length > MAX_BODY_BYTES {
        return Err(format!("request body exceeds {MAX_BODY_BYTES} bytes"));
    }
    let mut body = buffer[header_end + 4..].to_vec();
    if body.len() > length {
        body.truncate(length);
    }
    stream
        .set_read_timeout(Some(Duration::from_secs(120)))
        .map_err(|e| format!("cannot set read timeout: {e}"))?;
    while body.len() < length {
        let remaining = length - body.len();
        let mut part = vec![0u8; remaining.min(64 * 1024)];
        match stream.read(&mut part) {
            Ok(0) => return Err("connection closed while reading body".into()),
            Ok(read) => body.extend_from_slice(&part[..read]),
            Err(error) => return Err(format!("cannot read request body: {error}")),
        }
    }

    Ok(Some(Request { method, path, body }))
}

fn find_header_end(buffer: &[u8]) -> Option<usize> {
    buffer.windows(4).position(|window| window == b"\r\n\r\n")
}

fn route_get(state: &ServerState, request: &Request) -> Response {
    match request.path.as_str() {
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
        _ => serve_static(state, &request.path),
    }
}

fn route_post(state: &ServerState, request: &Request) -> Response {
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
    let method = match payload.get("method").and_then(Value::as_str) {
        Some(method) if !method.is_empty() => method.to_string(),
        _ => {
            return Response::json(
                400,
                "Bad Request",
                json!({ "ok": false, "error": "missing 'method'" }),
            );
        }
    };
    let params = payload.get("params").cloned().unwrap_or(Value::Null);
    let response = rpc::envelope(state, &method, &params);
    Response::json(200, "OK", response)
}

fn serve_static(state: &ServerState, raw_path: &str) -> Response {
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
        return file_response(&safe);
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
    Some(out)
}

fn file_response(path: &Path) -> Response {
    match fs::read(path) {
        Ok(bytes) => {
            let content_type = content_type(path);
            let mut response = Response::bytes(200, "OK", content_type, bytes);
            response.cache = false;
            response
        }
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
    stream: &mut TcpStream,
    response: &Response,
    head_only: bool,
) -> std::io::Result<()> {
    let mut head = format!(
        "HTTP/1.1 {} {}\r\nContent-Type: {}\r\nContent-Length: {}\r\nConnection: close\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Allow-Headers: content-type\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\nCache-Control: {}\r\n\r\n",
        response.status,
        response.reason,
        response.content_type,
        response.body.len(),
        if response.cache { "max-age=60" } else { "no-store" },
    )
    .into_bytes();
    stream.write_all(&head)?;
    if !head_only {
        stream.write_all(&response.body)?;
    }
    head.clear();
    Ok(())
}
