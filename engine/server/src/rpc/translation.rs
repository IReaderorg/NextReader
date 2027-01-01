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
    if method == "translation_bilingual_columns" {
        return encode(api::translation_bilingual_columns(
            string(params, "original").map_err(|_| REJECTED)?,
            string(params, "translated").map_err(|_| REJECTED)?,
        )?);
    }
    if method == "translation_bilingual" {
        return encode(api::translation_bilingual(
            string(params, "original").map_err(|_| REJECTED)?,
            string(params, "translated").map_err(|_| REJECTED)?,
        )?);
    }
    // A one-shot provider credential belongs only to a native client.
    // Reject it before handling either the nested start request or a retry.
    if params
        .get("apiKey")
        .into_iter()
        .chain(params.get("request").and_then(|v| v.get("apiKey")))
        .any(|v| !v.is_null() && v.as_str() != Some(""))
    {
        return Err(REJECTED.into());
    }
    // Complete legacy migration, then let the engine own synchronization.
    // In particular a slow provider must never block cancellation or reads.
    drop(collection_lock(state)?);
    let db = state.db_path();
    match method {
        "translation_models" => encode(api::translation_models(
            db,
            string(params, "provider").map_err(|_| REJECTED)?,
            string(params, "endpoint").map_err(|_| REJECTED)?,
            opt_string(params, "apiKey")
                .map_err(|_| REJECTED)?
                .unwrap_or_default(),
        )?),
        "translation_test_connection" => encode(api::translation_test_connection(
            db,
            string(params, "provider").map_err(|_| REJECTED)?,
            string(params, "endpoint").map_err(|_| REJECTED)?,
            opt_string(params, "apiKey")
                .map_err(|_| REJECTED)?
                .unwrap_or_default(),
        )?),
        "translation_test_connection_v2" => encode(api::translation_test_connection_v2(
            db,
            string(params, "provider").map_err(|_| REJECTED)?,
            string(params, "endpoint").map_err(|_| REJECTED)?,
            opt_string(params, "apiKey")
                .map_err(|_| REJECTED)?
                .unwrap_or_default(),
            opt_string(params, "model").map_err(|_| REJECTED)?,
        )?),
        "translation_subtitle_approve"
        | "translation_subtitle_revoke"
        | "translation_subtitle_text"
            if state.lan_tls.is_some() =>
        {
            Err(REJECTED.into())
        }
        "translation_subtitle_approve" => encode(api::translation_subtitle_approve(
            db,
            typed(params, "revision").map_err(|_| REJECTED)?,
            String::new(),
            typed(params, "consent").map_err(|_| REJECTED)?,
        )?),
        "translation_subtitle_revoke" => encode(api::translation_subtitle_revoke(
            db,
            string(params, "token").map_err(|_| REJECTED)?,
        )?),
        "translation_subtitle_text" => encode(api::translation_subtitle_text(
            db,
            string(params, "token").map_err(|_| REJECTED)?,
            typed(params, "texts").map_err(|_| REJECTED)?,
        )?),
        "translation_catalog_approve" => encode(api::translation_catalog_approve(
            db,
            typed(params, "revision").map_err(|_| REJECTED)?,
            typed(params, "titles").map_err(|_| REJECTED)?,
            typed(params, "descriptions").map_err(|_| REJECTED)?,
            string(params, "apiKey").map_err(|_| REJECTED)?,
        )?),
        "translation_catalog_revoke" => encode(api::translation_catalog_revoke(
            db,
            string(params, "token").map_err(|_| REJECTED)?,
        )?),
        "translation_catalog_text" => encode(api::translation_catalog_text(
            db,
            string(params, "token").map_err(|_| REJECTED)?,
            typed(params, "description").map_err(|_| REJECTED)?,
            typed(params, "texts").map_err(|_| REJECTED)?,
        )?),
        "translation_review_next" => encode(api::translation_review_next(
            db,
            typed(params, "bookId").map_err(|_| REJECTED)?,
            typed(params, "chapterIndex").map_err(|_| REJECTED)?,
            typed(params, "revision").map_err(|_| REJECTED)?,
        )?),
        "translation_enqueue_next" => {
            let request: omnira_engine::domain::translation_service::TranslationRequest =
                typed(params, "request").map_err(|_| REJECTED)?;
            if !request.api_key.is_empty() {
                return Err(REJECTED.into());
            }
            encode(api::translation_enqueue_next(
                db,
                request,
                string(params, "foregroundJob").map_err(|_| REJECTED)?,
                string(params, "identity").map_err(|_| REJECTED)?,
            )?)
        }
        "translation_start_exclusive" => {
            let request: omnira_engine::domain::translation_service::TranslationRequest =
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
        "translation_start" => {
            let request: omnira_engine::domain::translation_service::TranslationRequest =
                typed(params, "request").map_err(|_| REJECTED)?;
            if !request.api_key.is_empty() {
                return Err(REJECTED.into());
            }
            encode(api::translation_start(db, request)?)
        }
        "translation_state" => encode(api::translation_state(db)?),
        "translation_clear_reviewed" => {
            if params.len() != 1
                || !params
                    .get("tasks")
                    .and_then(Value::as_array)
                    .is_some_and(|rows| (1..=256).contains(&rows.len()))
            {
                return Err(REJECTED.into());
            }
            encode(api::translation_clear_reviewed(
                db,
                typed(params, "tasks").map_err(|_| REJECTED)?,
            )?)
        }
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
