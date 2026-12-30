//! Document v1 uses a big-endian metadata length, JSON metadata and the
//! original bytes. The socket never supplies a local path or a CLI identity.
use super::{Layer, Response, ServerState, Trace, rpc, rpc_response};
use crate::origin::Headers;
use omnira_engine::data::trace_scope;
use serde::Deserialize;
use serde_json::{Value, json};
use std::io::Read;

const MAX_METADATA: usize = 16 * 1024;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Envelope {
    method: String,
    params: Value,
}

fn metadata(input: &mut impl Read, length: u64) -> Option<Envelope> {
    let mut prefix = [0; 4];
    input.read_exact(&mut prefix).ok()?;
    let size = u32::from_be_bytes(prefix) as usize;
    if size == 0 || size > MAX_METADATA || size as u64 + 4 >= length {
        return None;
    }
    let mut bytes = vec![0; size];
    input.read_exact(&mut bytes).ok()?;
    let envelope: Envelope = serde_json::from_slice(&bytes).ok()?;
    if !envelope.params.is_object()
        || envelope.method.is_empty()
        || envelope.method.len() > 64
        || !envelope
            .method
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b == b'_')
    {
        return None;
    }
    Some(envelope)
}

pub(super) fn receive(
    state: &ServerState,
    headers: &Headers,
    initial: &[u8],
    socket: &mut impl Read,
) -> Response {
    let invalid = || {
        Response::json(
            400,
            "Bad Request",
            json!({"ok":false, "error":"transfer.invalid"}),
        )
    };
    let Some(length) = headers
        .length
        .as_deref()
        .and_then(|s| s.parse::<u64>().ok())
    else {
        return invalid();
    };
    // Framed documents stream directly into a bounded anonymous file. The
    // dispatcher enforces the smaller limits for books and portable backups
    // before consuming their payload. JSON requests keep their original cap.
    if length > omnira_engine::data::legacy::MAX_FILE_BYTES as u64 + MAX_METADATA as u64 + 4 {
        return Response::json(
            413,
            "Content Too Large",
            json!({"ok":false, "error":"transfer.limit"}),
        );
    }
    if initial.len() as u64 > length {
        return invalid();
    }
    let mut input = initial.chain(socket).take(length);
    let Some(Envelope { method, params }) = metadata(&mut input, length) else {
        return invalid();
    };
    let remaining = input.limit();
    let trace = Trace::start(&state.config.data_dir, None, Layer::Http, &method);
    rpc_response(trace, &method, length, || {
        let result = trace_scope::measure(&state.db_path(), Layer::Engine, &method, || {
            rpc::dispatch_document(state, &method, &params, &mut input, remaining)
        });
        match result {
            Ok(value) => json!({"ok":true, "result":value}),
            Err(error) => json!({"ok":false, "error":error}),
        }
    })
}
