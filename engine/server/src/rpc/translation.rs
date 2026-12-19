//! Public job state excludes source text, results and credentials. Only the
//! explicit foreground result call returns translated text.
use super::{ServerState, api, collection_lock, encode, opt_string, string, typed};
use serde_json::{Map, Value};

const REJECTED: &str = "translation.rejected";

pub(super) fn dispatch(
    state: &ServerState,
    method: &str,
    params: &Map<String, Value>,
) -> Result<Value, String> {
    if method == "translation_bilingual" {
        return encode(api::translation_bilingual(
            string(params, "original").map_err(|_| REJECTED)?,
            string(params, "translated").map_err(|_| REJECTED)?,
        )?);
    }
    // Complete legacy migration, then let the engine own synchronization.
    // In particular a slow provider must never block cancellation or reads.
    drop(collection_lock(state)?);
    let db = state.db_path();
    match method {
        "translation_start_exclusive" => {
            let request: nextreader_engine::domain::translation_service::TranslationRequest =
                typed(params, "request").map_err(|_| REJECTED)?;
            if !request.api_key.is_empty() {
                return Err(REJECTED.into());
            }
            encode(api::translation_start_exclusive(
                db,
                request,
                typed(params, "replaceExisting").map_err(|_| REJECTED)?,
            )?)
        }
        "translation_start" => encode(api::translation_start(
            db,
            typed(params, "request").map_err(|_| REJECTED)?,
        )?),
        "translation_state" => encode(api::translation_state(db)?),
        "translation_control" => encode(api::translation_control(
            db,
            typed(params, "action").map_err(|_| REJECTED)?,
            opt_string(params, "id").map_err(|_| REJECTED)?,
            opt_string(params, "apiKey").map_err(|_| REJECTED)?,
        )?),
        "translation_result" => encode(api::translation_result(
            db,
            string(params, "id").map_err(|_| REJECTED)?,
        )?),
        _ => Err(REJECTED.into()),
    }
}
