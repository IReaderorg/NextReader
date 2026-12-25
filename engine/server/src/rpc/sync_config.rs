//! Sync configuration belongs to the server's library. Only an explicit
//! export returns public project keys.
use super::{ServerState, api, collection_lock, encode, opt_string, string, typed};
use serde_json::{Map, Value};

const INVALID: &str = "syncConfig.invalid";

pub(super) fn dispatch(
    state: &ServerState,
    method: &str,
    params: &Map<String, Value>,
) -> Result<Value, String> {
    let _guard = collection_lock(state).map_err(|_| "syncConfig.storage")?;
    let db = state.db_path();
    let revision = || typed(params, "revision").map_err(|_| INVALID);
    let get = |key| string(params, key).map_err(|_| INVALID);
    match method {
        "sync_config_load" => {
            let defaults = if params.contains_key("defaults") {
                typed(params, "defaults").map_err(|_| INVALID)?
            } else {
                None
            };
            encode(api::sync_config_load(db, defaults)?)
        }
        "sync_config_restore_defaults" => encode(api::sync_config_restore_defaults(
            db,
            revision()?,
            typed(params, "defaults").map_err(|_| INVALID)?,
        )?),
        "sync_config_update" => encode(api::sync_config_update(
            db,
            revision()?,
            typed(params, "patch").map_err(|_| INVALID)?,
        )?),
        "sync_config_probe" => {
            drop(_guard);
            encode(api::sync_config_probe(
                db,
                revision()?,
                get("url")?,
                opt_string(params, "anonKey").map_err(|_| INVALID)?,
            )?)
        }
        "sync_config_project" => encode(api::sync_config_project(
            db,
            revision()?,
            get("url")?,
            opt_string(params, "anonKey").map_err(|_| INVALID)?,
        )?),
        "sync_config_import" => encode(api::sync_config_import(db, revision()?, get("text")?)?),
        "sync_config_clear" => encode(api::sync_config_clear(db, revision()?)?),
        "sync_config_export" => encode(api::sync_config_export(db, revision()?)?),
        _ => Err(INVALID.into()),
    }
}
