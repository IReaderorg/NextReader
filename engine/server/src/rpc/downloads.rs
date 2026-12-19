//! Server-owned library and source paths. Verification must be requested by
//! the user. Never return a challenge URL or page to the browser client.
use super::{
    ServerState, api, collection_lock, encode, invalid, lock, opt_u32, parse_challenge,
    store_verified_page, typed, u32_list, u32_of,
};
use nextreader_engine::domain::downloads::{DownloadChallenge, DownloadQueue};
use serde_json::{Map, Value};

fn snapshot(mut queue: DownloadQueue) -> Result<Value, String> {
    if let Some(item) = &mut queue.challenge {
        item.request.clear();
    }
    encode(queue)
}

pub(super) fn dispatch(
    state: &ServerState,
    method: &str,
    params: &Map<String, Value>,
) -> Result<Value, String> {
    let db = state.db_path();
    let guard = collection_lock(state)?;
    match method {
        "downloads_load" => snapshot(api::downloads_load(db)?),
        "downloads_poll" => match api::downloads_poll(db, typed(params, "revision")?)? {
            Some(queue) => snapshot(queue),
            None => Ok(Value::Null),
        },
        "downloads_add" | "downloads_exclude" => {
            let id = u32_of(params, "bookId")?;
            let chapters = u32_list(params, "chapters")?;
            let update = if method == "downloads_add" {
                api::downloads_add
            } else {
                api::downloads_exclude
            };
            snapshot(update(db, id, chapters)?)
        }
        "downloads_control" => snapshot(api::downloads_control(
            db,
            typed(params, "operation").map_err(|_| invalid("operation"))?,
            opt_u32(params, "bookId")?,
        )?),
        "downloads_work" => {
            drop(guard);
            snapshot(api::downloads_work(db, state.sources_dir())?)
        }
        "downloads_verify" => {
            let expected: DownloadChallenge =
                typed(params, "expected").map_err(|_| invalid("expected"))?;
            let Some(actual) = api::downloads_load(db.clone())?.challenge else {
                return Err("downloads.stale".into());
            };
            if !expected.request.is_empty()
                || expected.book_id != actual.book_id
                || expected.token != actual.token
                || expected.source_id != actual.source_id
            {
                return Err("downloads.stale".into());
            }
            drop(guard);
            let unavailable = "downloads.verification";
            let request = parse_challenge(&actual.request).ok_or(unavailable)?;
            let solved = state
                .challenge_solver
                .as_deref()
                .ok_or(unavailable)?
                .solve(&request)
                .map_err(|_| unavailable)?
                .ok_or(unavailable)?;
            // No database or source mutex is held while a user is in the
            // WebView. Cancellation or a source update invalidates this job.
            if api::downloads_load(db.clone())?.challenge.as_ref() != Some(&actual) {
                return Err("downloads.stale".into());
            }
            store_verified_page(state, &actual.source_id, &request, solved)
                .map_err(|_| unavailable)?;
            let _guard = lock(&state.db_lock);
            snapshot(api::downloads_verify(db, actual)?)
        }
        _ => Err("downloads.invalid".into()),
    }
}
