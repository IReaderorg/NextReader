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
        "speech_find_text" => encode(api::speech_find_text(
            get("text")?,
            get("query")?,
            super::u32_of(params, "fromUtf16").map_err(|_| REJECTED)?,
            super::u32_of(params, "limit").map_err(|_| REJECTED)?,
        )?),
        "speech_passage_ends" => encode(api::speech_passage_ends(get("text")?)?),
        "speech_cache" => encode(b64(api::speech_cache(
            state.db_path(),
            server()?,
            get("passage")?,
            get("action")?,
            approved()?,
            get("requestId")?,
        )?)),
        "speech_cache_chapter" => encode(api::speech_cache_chapter(
            state.db_path(),
            server()?,
            get("passage")?,
            get("platform")?,
            opt_string(params, "review").map_err(|_| REJECTED)?,
        )?),
        "speech_cache_reviewed_plan" => encode(api::speech_cache_reviewed_plan(
            state.db_path(),
            server()?,
            get("passage")?,
            get("platform")?,
            opt_string(params, "approval").map_err(|_| REJECTED)?,
        )?),
        "speech_cache_inventory" => encode(api::speech_cache_inventory(state.db_path())?),
        "speech_clear_inventory" => encode(api::speech_clear_inventory(
            state.db_path(),
            get("revision")?,
        )?),
        "speech_aged_inventory" => encode(api::speech_aged_inventory(
            state.db_path(),
            super::u32_of(params, "days").map_err(|_| REJECTED)?,
        )?),
        "speech_clear_aged_inventory" => encode(api::speech_clear_aged_inventory(
            state.db_path(),
            super::u32_of(params, "days").map_err(|_| REJECTED)?,
            get("revision")?,
        )?),
        "speech_cache_size" => encode(api::speech_cache_size(
            state.db_path(),
            bool_of(params, "clear").map_err(|_| REJECTED)?,
        )?),
        "speech_cache_download_plan" => encode(api::speech_cache_download_plan(
            state.db_path(),
            server()?,
            get("passage")?,
            get("platform")?,
        )?),
        "speech_cache_plan" => encode(api::speech_cache_plan(get("passage")?, get("platform")?)?),
        "speech_render" => encode(b64(api::speech_render(
            server()?,
            get("passage")?,
            approved()?,
            get("requestId")?,
        )?)),
        "speech_discover" => encode(api::speech_discover(
            server()?,
            get("kind")?,
            approved()?,
            get("requestId")?,
        )?),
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
