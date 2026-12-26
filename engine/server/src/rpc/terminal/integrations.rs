//! Restrict headless dispatch to the operations for which the caller
//! explicitly obtained consent. Never accept credentials or a replacement
//! provider address from terminal RPC parameters.
use super::super::{api, b64, collection_lock, encode, opt_bool, opt_u32, string, typed};
use super::{ServerState, Value, dispatch, lock};
use nextreader_engine::data::translation_service::{
    Invocation, cancel_invocation, poll_invocation,
};
use nextreader_engine::domain::{
    tracking::{TrackingAction, TrackingChange},
    translation_service::{
        TranslationAction, TranslationIssue, TranslationTaskRecord, TranslationTaskStatus,
    },
};

const REJECTED: &str = "profile.unsafe";
fn consent(params: &Value) -> Result<(), String> {
    if params["consent"] != true {
        return Err("integration.consent".into());
    }
    Ok(())
}

pub(super) fn call(
    state: &ServerState,
    method: &str,
    params: &Value,
    cancelled: &dyn Fn() -> bool,
) -> Result<Value, String> {
    let args = params.as_object().ok_or(REJECTED)?;
    let only = |fields: &[&str]| {
        args.keys()
            .all(|key| fields.contains(&key.as_str()))
            .then_some(())
            .ok_or(REJECTED)
    };
    // These reads also have an offline path. Never let a malformed preview
    // flag select the full app adapter or install a set of client defaults.
    let inspect = match args.get("inspectStored") {
        None => false,
        Some(value) => value.as_bool().ok_or(REJECTED)?,
    };
    match method {
        "reading_preferences" | "speech_profiles_load" | "sync_config_load" => {
            only(&["inspectStored"])?
        }
        "tracking_accounts" => only(&["inspectStored", "bookId"])?,
        "translation_page" => only(&["inspectStored", "bookId", "offset", "limit"])?,
        "translation_search_page" => only(&[
            "inspectStored",
            "bookId",
            "offset",
            "limit",
            "query",
            "chapterNumber",
        ])?,
        "translation_state" if inspect => {
            only(&["inspectStored", "bookId", "chapterIndex", "replaceExisting"])?
        }
        "translation_state" if args.contains_key("requestId") => only(&["requestId"])?,
        "translation_state" => only(&["inspectStored"])?,
        _ if args.contains_key("inspectStored") => return Err(REJECTED.into()),
        _ => {}
    }
    let db = || state.db_path();
    // A read-only preview must never consume the desktop migration files.
    if inspect {
        let _guard = lock(&state.db_lock);
        match method {
            "reading_preferences" => return encode(api::reading_preferences(db())?),
            "speech_profiles_load" => return encode(api::speech_profiles_load(db())?),
            "sync_config_load" => return encode(api::sync_config_load(db(), None)?),
            "tracking_accounts" => {
                return encode(api::tracking_accounts(db(), opt_u32(args, "bookId")?)?);
            }
            "translation_state" => {
                return encode(api::translation_inspect(
                    db(),
                    opt_u32(args, "bookId")?,
                    opt_u32(args, "chapterIndex")?,
                    opt_bool(args, "replaceExisting")?.unwrap_or(false),
                )?);
            }
            "translation_page" | "translation_search_page" => (),
            _ => return Err(REJECTED.into()),
        }
    }
    let request_id = || params["requestId"].as_str().ok_or(REJECTED);
    let attempt = || -> Result<Invocation<'_>, String> {
        let request_id = request_id()?;
        let replace_existing = typed(args, "replaceExisting").map_err(|_| REJECTED)?;
        // A terminal can disappear while preferences are migrating or another
        // operation holds the collection lock. Never block cancellation on it.
        if cancelled() {
            return Err("translation.cancelled".into());
        }
        drop(collection_lock(state)?);
        if cancelled() {
            return Err("translation.cancelled".into());
        }
        Ok(Invocation {
            request_id,
            replace_existing,
            cancelled,
        })
    };
    match method {
        "translation_state" if args.contains_key("requestId") => {
            return encode(poll_invocation(&db(), request_id()?)?);
        }
        "reading_preferences"
        | "translation_page"
        | "translation_search_page"
        | "translation_state"
        | "speech_profiles_load"
        | "sync_config_load"
        | "tracking_accounts" => (),
        "speech_cancel" => only(&["requestId"])?,
        "cloud_status" => only(&[])?,
        "translation_start_exclusive" => {
            if params["submission"]["approved"] != true || params["submission"]["apiKey"] != "" {
                return Err("translation.consent".into());
            }
            only(&["submission", "replaceExisting", "requestId"])?;
            let request = typed(args, "submission").map_err(|_| REJECTED)?;
            return encode(attempt()?.start(&db(), request)?);
        }
        "translation_clear_reviewed" => {
            only(&["tasks", "confirmed"])?;
            if params["confirmed"] != true {
                return Err("translation.confirmation".into());
            }
            let rows = params["tasks"].as_array().ok_or(REJECTED)?;
            if !(1..=256).contains(&rows.len()) {
                return Err("translation.rejected".into());
            }
            let tasks: Vec<TranslationTaskRecord> = typed(args, "tasks").map_err(|_| REJECTED)?;
            let mut ids = std::collections::HashSet::with_capacity(tasks.len());
            for task in &tasks {
                if task.id.len() != 32
                    || !task.id.bytes().all(|b| b.is_ascii_hexdigit())
                    || !ids.insert(task.id.as_str())
                    || task.foreground
                {
                    return Err(REJECTED.into());
                }
                if task.issue == Some(TranslationIssue::Interrupted)
                    || !matches!(
                        task.status,
                        TranslationTaskStatus::Completed
                            | TranslationTaskStatus::Failed
                            | TranslationTaskStatus::Cancelled
                    )
                {
                    return Err("translation.busy".into());
                }
            }
            if cancelled() {
                return Err("translation.cancelled".into());
            }
            drop(collection_lock(state)?);
            if cancelled() {
                return Err("translation.cancelled".into());
            }
            return encode(api::translation_clear_reviewed(db(), tasks)?);
        }
        "translation_control" => {
            let action: TranslationAction = typed(args, "action").map_err(|_| REJECTED)?;
            match action {
                TranslationAction::Cancel => {
                    only(&["action", "requestId"])?;
                    return encode(cancel_invocation(&db(), request_id()?)?);
                }
                TranslationAction::Retry => {
                    consent(params)?;
                    only(&["action", "consent", "replaceExisting", "requestId", "jobId"])?;
                    return encode(attempt()?.retry(&db(), string(args, "jobId")?, None)?);
                }
                _ => return Err(REJECTED.into()),
            }
        }
        "speech_render" => {
            if params["approved"] != true || args.contains_key("server") {
                return Err("speech.consent".into());
            }
            only(&["approved", "revision", "voiceId", "passage", "requestId"])?;
            // Resolve the approved local profile again under the storage lock.
            // Never hold that lock across network I/O or cancellation.
            let profiles = {
                let _guard = lock(&state.db_lock);
                api::speech_profiles_load(db())?
            };
            let id = string(args, "voiceId")?;
            if params["revision"] != profiles.revision {
                return Err("speech.stale".into());
            }
            let profile = profiles
                .items
                .into_iter()
                .find(|p| p.id == id)
                .ok_or("speech.stale")?;
            return encode(b64(api::speech_render(
                profile.server,
                string(args, "passage")?,
                true,
                string(args, "requestId")?,
            )?));
        }
        "cloud_load" if params["platform"] == "cli" => {
            consent(params)?;
            only(&["platform", "consent"])?;
        }
        "cloud_sync_configured_queue" | "cloud_sync_configured_library" => {
            consent(params)?;
            only(&[
                "consent",
                "revision",
                "configRevision",
                "approvedUrl",
                "includeManifest",
            ])?;
            if method == "cloud_sync_configured_queue"
                && args
                    .get("includeManifest")
                    .is_some_and(|value| value.as_bool() != Some(false))
            {
                return Err(REJECTED.into());
            }
        }
        "tracking_change" => {
            consent(params)?;
            only(&["consent", "change"])?;
            let change: TrackingChange = typed(args, "change").map_err(|_| REJECTED)?;
            if change.action != TrackingAction::Send {
                return Err(REJECTED.into());
            }
        }
        _ => return Err(REJECTED.into()),
    }
    dispatch(state, method, params)
}
