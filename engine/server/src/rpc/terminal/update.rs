//! Terminal-only operations. Clients cannot supply source paths, URLs,
//! replacement metadata, module permissions or a more permissive adult policy.
use super::{ServerState, Value, library_access, lock, ownership};
use nextreader_engine::data::migration::update;
use serde::Deserialize;
use std::{cell::Cell, io::ErrorKind};

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Plan {
    after: u32,
    through: Option<u32>,
    limit: u32,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Apply {
    book_id: u32,
    selection: String,
    #[serde(default)]
    consent: bool,
}

fn directories(state: &ServerState) -> Result<(), String> {
    let dir = state.config.data_dir.join("wasm_sources");
    for path in [&dir, &dir.join("state"), &dir.join("wasm")] {
        match path.symlink_metadata() {
            Ok(info) if info.is_dir() && !ownership::link(&info) => (),
            Err(error) if error.kind() == ErrorKind::NotFound => (),
            _ => return Err("profile.unsafe".into()),
        }
    }
    Ok(())
}

fn check_access(state: &ServerState) -> Result<(), String> {
    let _guard = lock(&state.platform_lock);
    library_access::require_terminal_access(&state.config.data_dir)?;
    directories(state)?;
    if !super::database_present(state)? {
        return Err("profile.missing".into());
    }
    Ok(())
}

pub(super) fn dispatch(
    state: &ServerState,
    method: &str,
    params: &Value,
    cancelled: &dyn Fn() -> bool,
) -> Result<Value, String> {
    let db = state.db_path();
    let dir = state.sources_dir();
    directories(state)?;
    match method {
        "terminal_update_plan" => {
            let input = Plan::deserialize(params).map_err(|_| "update.invalid")?;
            super::super::encode(update::plan(
                &db,
                &dir,
                input.after,
                input.through,
                input.limit,
            )?)
        }
        "terminal_update_book" => {
            let input = Apply::deserialize(params).map_err(|_| "update.invalid")?;
            if !input.consent {
                return Err("update.consent".into());
            }
            // Only one terminal guest session at a time for this profile.
            // No SQLite, platform or installation guard spans a guest call.
            let _permit = state
                .terminal_update
                .try_lock()
                .map_err(|_| "update.busy")?;
            let denied = Cell::new(None);
            let stop = || {
                if cancelled() {
                    return true;
                }
                if let Err(error) = check_access(state) {
                    denied.set(Some(error));
                    return true;
                }
                false
            };
            let result = update::apply(&db, &dir, input.book_id, &input.selection, &stop);
            if let Some(error) = denied.take() {
                return Err(error);
            }
            super::super::encode(result?)
        }
        _ => Err("platform.unavailable".into()),
    }
}
