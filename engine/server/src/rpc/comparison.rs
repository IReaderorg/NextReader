//! Source names and selection travel over RPC. Verification markers are
//! handled on the server, including for a separate browser on another device.
use super::{ServerState, api, encode, opt_bool, opt_string, string, typed, verify_challenge};
use nextreader_engine::domain::source_comparison::SourceComparison;
use serde_json::{Map, Value};

const INVALID: &str = "comparison.invalid";
const STALE: &str = "comparison.stale";

fn snapshot(mut state: SourceComparison) -> Result<Value, String> {
    if let Some(challenge) = &mut state.challenge {
        challenge.marker.clear();
    }
    encode(state)
}

pub(super) fn dispatch(
    state: &ServerState,
    method: &str,
    params: &Map<String, Value>,
) -> Result<Value, String> {
    let dir = state.sources_dir();
    let token = || string(params, "token").map_err(|_| INVALID);
    match method {
        "wasm_compare_start" => encode(api::wasm_compare_start(
            dir,
            string(params, "query").map_err(|_| INVALID)?,
            typed(params, "sources").map_err(|_| INVALID)?,
            opt_string(params, "currentSourceId").map_err(|_| INVALID)?,
        )?),
        "wasm_compare_poll" => {
            let token = token()?;
            let id = opt_string(params, "challengeId").map_err(|_| INVALID)?;
            let mut verified = opt_bool(params, "verified").map_err(|_| INVALID)?;
            if verified == Some(true) {
                let id = id.as_deref().ok_or(INVALID)?;
                let current = || {
                    api::wasm_compare_poll(dir.clone(), token.clone(), None, None)
                        .map(|job| job.challenge)
                };
                let actual = current()?.filter(|entry| entry.id == id).ok_or(STALE)?;
                // A browser can request the native handoff. Only a verified
                // page from the current job can make this source retry.
                verified = Some(verify_challenge(
                    state,
                    &actual.source_id,
                    &actual.marker,
                    || {
                        if current()?.as_ref() != Some(&actual) {
                            return Err(STALE.into());
                        }
                        Ok(())
                    },
                )?);
            }
            snapshot(api::wasm_compare_poll(dir, token, id, verified)?)
        }
        "wasm_compare_cancel" => encode(api::wasm_compare_cancel(dir, token()?)?),
        _ => Err(INVALID.into()),
    }
}
