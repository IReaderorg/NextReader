//! Keep provider calls independent from storage so a stalled voice can be
//! stopped while other clients continue to read the library.
use super::{ServerState, api, b64, bool_of, collection_lock, encode, opt_string, string, typed};
use serde_json::{Map, Value};

const REJECTED: &str = "speech.rejected";

pub(super) fn dispatch(
    state: &ServerState,
    method: &str,
    params: &Map<String, Value>,
) -> Result<Value, String> {
    let get = |key| string(params, key).map_err(|_| REJECTED);
    let server = || typed(params, "server").map_err(|_| REJECTED);
    let approved = || bool_of(params, "approved").map_err(|_| REJECTED);
    match method {
        "speech_validate" => encode(api::speech_validate(server()?)?),
        "speech_passage_ends" => encode(api::speech_passage_ends(get("text")?)?),
        "speech_render" => encode(b64(api::speech_render(
            server()?,
            get("passage")?,
            approved()?,
            get("requestId")?,
        )?)),
        "speech_probe" => encode(api::speech_probe(
            server()?,
            get("passage")?,
            approved()?,
            get("requestId")?,
        )?),
        "speech_cancel" => encode(api::speech_cancel(get("requestId")?)?),
        _ => {
            let _guard = collection_lock(state)?;
            let db = state.db_path();
            let revision = || typed(params, "expectedRevision").map_err(|_| REJECTED);
            match method {
                "speech_legacy_matches" => encode(api::speech_legacy_matches(
                    db,
                    typed(params, "bookId").map_err(|_| REJECTED)?,
                    typed(params, "index").map_err(|_| REJECTED)?,
                    get("title")?,
                )?),
                "speech_profiles_load" => encode(api::speech_profiles_load(db)?),
                "speech_profile_save" => encode(api::speech_profile_save(
                    db,
                    typed(params, "profile").map_err(|_| REJECTED)?,
                    revision()?,
                )?),
                "speech_profile_select" => encode(api::speech_profile_select(
                    db,
                    opt_string(params, "id").map_err(|_| REJECTED)?,
                    revision()?,
                )?),
                "speech_profile_delete" => {
                    encode(api::speech_profile_delete(db, get("id")?, revision()?)?)
                }
                _ => Err(REJECTED.into()),
            }
        }
    }
}
