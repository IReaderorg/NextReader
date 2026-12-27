//! Cloud operations always use the server's own library and vault. No database
//! path, archive bytes or provider responses need to travel through the browser.
use super::{
    ServerState, api, bool_of, collection_lock, encode, invalid, opt_string, platform, string,
    typed,
};
use serde_json::{Map, Value};

pub(super) fn dispatch(
    state: &ServerState,
    method: &str,
    params: &Map<String, Value>,
) -> Result<Value, String> {
    let db = state.db_path();
    // Progress and cancellation never wait behind a migration or network call.
    if !matches!(
        method,
        "drive_progress"
            | "drive_cancel"
            | "drive_discard"
            | "personal_sync_cancel"
            | "personal_sync_schema"
    ) {
        if method.starts_with("drive_")
            || matches!(
                method,
                "personal_sync_recover"
                    | "personal_sync_recovery_options"
                    | "personal_sync_review_bookmarks"
                    | "personal_sync_resolve_bookmarks"
                    | "personal_sync_recover_selected"
                    | "personal_sync_run"
                    | "personal_sync_activate"
                    | "personal_sync_link"
            )
            || matches!(
                method,
                "cloud_sync_queue"
                    | "cloud_sync_library"
                    | "cloud_enqueue_snapshot"
                    | "cloud_sync_configured_queue"
                    | "cloud_sync_configured_library"
            )
        {
            platform::prepare_cloud_service(state)?;
        } else {
            drop(collection_lock(state)?);
        }
    }
    match method {
        "personal_sync_status" => encode(api::personal_sync_status(db)?),
        "personal_sync_configure" => encode(api::personal_sync_configure(
            db,
            typed(params, "revision")?,
            string(params, "url")?,
            string(params, "key")?,
            opt_string(params, "configText")?,
        )?),
        "personal_sync_probe" => {
            api::personal_sync_probe(
                db,
                typed(params, "revision")?,
                string(params, "url")?,
                opt_string(params, "key")?,
            )?;
            encode(())
        }
        "personal_sync_export" => {
            encode(api::personal_sync_export(db, typed(params, "revision")?)?)
        }
        "personal_sync_link" => encode(api::personal_sync_link(
            db,
            typed(params, "revision")?,
            string(params, "approvedUrl")?,
        )?),
        "personal_sync_sign_in" => encode(api::personal_sync_sign_in(
            db,
            typed(params, "revision")?,
            string(params, "approvedUrl")?,
            typed(params, "login")?,
        )?),
        "personal_sync_disconnect" => encode(api::personal_sync_disconnect(
            db,
            typed(params, "revision")?,
            typed(params, "clear")?,
        )?),
        "personal_sync_activate" => encode(api::personal_sync_activate(
            db,
            typed(params, "revision")?,
            typed(params, "provider")?,
        )?),
        "personal_sync_select" => encode(api::personal_sync_select(
            db,
            typed(params, "revision")?,
            typed(params, "selection")?,
            string(params, "approvedUrl")?,
        )?),
        "personal_sync_recover" => encode(api::personal_sync_recover(
            db,
            typed(params, "revision")?,
            string(params, "approvedUrl")?,
            opt_string(params, "previewId")?,
        )?),
        "personal_sync_recovery_options" => encode(api::personal_sync_recovery_options(
            db,
            typed(params, "revision")?,
            string(params, "approvedUrl")?,
        )?),
        "personal_sync_recover_selected" => {
            if !params
                .get("slots")
                .and_then(Value::as_array)
                .is_some_and(|rows| (1..=2000).contains(&rows.len()))
            {
                return Err("personal.invalid".into());
            }
            encode(api::personal_sync_recover_selected(
                db,
                typed(params, "revision")?,
                string(params, "approvedUrl")?,
                string(params, "previewId")?,
                typed(params, "slots").map_err(|_| "personal.invalid")?,
            )?)
        }
        "personal_sync_review_bookmarks" => encode(api::personal_sync_review_bookmarks(
            db,
            typed(params, "revision")?,
            string(params, "approvedUrl")?,
            typed(params, "offset").map_err(|_| "personal.invalid")?,
        )?),
        "personal_sync_resolve_bookmarks" => {
            for key in ["keep", "remove"] {
                if !params
                    .get(key)
                    .and_then(Value::as_array)
                    .is_some_and(|rows| rows.len() <= 100)
                {
                    return Err("personal.invalid".into());
                }
            }
            encode(api::personal_sync_resolve_bookmarks(
                db,
                typed(params, "revision")?,
                string(params, "approvedUrl")?,
                string(params, "previewId")?,
                typed(params, "keep").map_err(|_| "personal.invalid")?,
                typed(params, "remove").map_err(|_| "personal.invalid")?,
            )?)
        }
        "personal_sync_run" => encode(api::personal_sync_run(
            db,
            typed(params, "revision")?,
            string(params, "approvedUrl")?,
            typed(params, "trigger")?,
            typed(params, "wifi")?,
            typed(params, "reader")?,
        )?),
        "personal_sync_cancel" => {
            api::personal_sync_cancel(db);
            encode(())
        }
        "personal_sync_schema" => encode(api::personal_sync_schema()),
        "cloud_load" => encode(api::cloud_load(db, string(params, "platform")?)?),
        "cloud_revision" => encode(api::cloud_revision(db)?),
        "cloud_enqueue_snapshot" => {
            encode(api::cloud_enqueue_snapshot(db, typed(params, "revision")?)?)
        }
        "cloud_set_strategy" => encode(api::cloud_set_strategy(
            db,
            typed(params, "strategy").map_err(|_| invalid("strategy"))?,
            typed(params, "revision")?,
        )?),
        "cloud_resolve" => encode(api::cloud_resolve(
            db,
            string(params, "id")?,
            typed(params, "choice").map_err(|_| invalid("choice"))?,
            typed(params, "revision")?,
        )?),
        "cloud_register_device" => encode(api::cloud_register_device(
            db,
            string(params, "name")?,
            string(params, "platform")?,
            typed(params, "revision")?,
        )?),
        "cloud_rename_device" => encode(api::cloud_rename_device(
            db,
            string(params, "id")?,
            string(params, "name")?,
            typed(params, "revision")?,
        )?),
        "cloud_revoke_device" => encode(api::cloud_revoke_device(
            db,
            string(params, "id")?,
            typed(params, "revision")?,
        )?),
        "cloud_sync_queue" => encode(api::cloud_sync_queue(
            db,
            string(params, "url")?,
            string(params, "anonKey")?,
            typed(params, "revision")?,
        )?),
        "cloud_sync_library" => encode(api::cloud_sync_library(
            db,
            string(params, "url")?,
            string(params, "anonKey")?,
            bool_of(params, "includeManifest")?,
            typed(params, "revision")?,
        )?),
        "cloud_sync_configured_queue" => encode(api::cloud_sync_configured_queue(
            db,
            typed(params, "revision")?,
            typed(params, "configRevision")?,
            string(params, "approvedUrl")?,
        )?),
        "cloud_sync_configured_library" => encode(api::cloud_sync_configured_library(
            db,
            typed(params, "revision")?,
            typed(params, "configRevision")?,
            string(params, "approvedUrl")?,
            bool_of(params, "includeManifest")?,
        )?),
        "cloud_reset" => encode(api::cloud_reset(db, typed(params, "revision")?)?),
        "drive_configure" => encode(api::drive_configure(
            db,
            string(params, "clientId")?,
            string(params, "accountLabel")?,
            typed(params, "revision")?,
        )?),
        "drive_begin" => encode(api::drive_begin(
            db,
            typed(params, "revision")?,
            string(params, "reply")?,
        )?),
        "drive_cancel_authorization" => encode(api::drive_cancel_authorization(
            db,
            typed(params, "revision")?,
        )?),
        "drive_exchange" => encode(api::drive_exchange(
            db,
            string(params, "callback")?,
            opt_string(params, "clientSecret")?,
            typed(params, "revision")?,
        )?),
        "drive_save_token" => encode(api::drive_save_token(
            db,
            string(params, "accessToken")?,
            opt_string(params, "refreshToken")?,
            typed(params, "revision")?,
        )?),
        "drive_refresh" => encode(api::drive_refresh(
            db,
            opt_string(params, "clientSecret")?,
            typed(params, "revision")?,
        )?),
        "drive_disconnect" => encode(api::drive_disconnect(db, typed(params, "revision")?)?),
        "drive_list" => encode(api::drive_list(db)?),
        "drive_backup_choices" => encode(api::drive_backup_choices(db)?),
        "drive_preview_choice" => encode(api::drive_preview_choice(
            db,
            string(params, "fileId")?,
            string(params, "transfer")?,
            string(params, "revision")?,
        )?),
        "drive_delete_choice" => {
            api::drive_delete_choice(db, string(params, "fileId")?, string(params, "revision")?)?;
            Ok(Value::Null)
        }
        "drive_upload" => encode(api::drive_upload(db, string(params, "transfer")?)?),
        "drive_upload_checked" => encode(api::drive_upload_checked(
            db,
            string(params, "transfer")?,
            typed(params, "revision")?,
        )?),
        "drive_preview" => encode(api::drive_preview(
            db,
            string(params, "fileId")?,
            string(params, "transfer")?,
        )?),
        "drive_apply" => encode(api::drive_apply(db, string(params, "token")?)?),
        "drive_discard" => {
            api::drive_discard(db, string(params, "token")?)?;
            Ok(Value::Null)
        }
        "drive_delete" => {
            api::drive_delete(db, string(params, "fileId")?)?;
            Ok(Value::Null)
        }
        "drive_cancel" => {
            api::drive_cancel(db, string(params, "transfer")?)?;
            Ok(Value::Null)
        }
        "drive_progress" => encode(api::drive_progress(db, string(params, "transfer")?)?),
        _ => Err("Unknown cloud operation.".into()),
    }
}
