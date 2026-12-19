//! Explicit terminal surface. Preserve the normal request validation and
//! avoid opening unattended verification windows on a CLI call.
use super::{ServerState, Value, dispatch};

pub fn terminal(state: &ServerState, method: &str, params: &Value) -> Result<Value, String> {
    match method {
        "library_diagnostics" => dispatch(state, method, params),
        _ => Err("platform.unavailable".into()),
    }
}
