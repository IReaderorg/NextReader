//! Server-owned library and source paths. Verification must be requested by
//! the user. Never return a challenge URL or page to the browser client.
use super::{
    ServerState, api, bool_of, collection_lock, encode, invalid, lock, opt_u32, typed, u32_list,
    u32_of, verify_challenge,
};
use nextreader_engine::domain::downloads::{DownloadChallenge, DownloadQueue};
use serde_json::{Map, Value};

fn redact_challenge(queue: &mut DownloadQueue) {
    if let Some(item) = &mut queue.challenge {
        item.request.clear();
    }
}

fn snapshot(mut queue: DownloadQueue) -> Result<Value, String> {
    redact_challenge(&mut queue);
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
        "downloads_pending_chapters" => encode(api::downloads_pending_chapters(
            db,
            u32_of(params, "bookId")?,
        )?),
        "downloads_poll" => match api::downloads_poll(db, typed(params, "revision")?)? {
            Some(queue) => snapshot(queue),
            None => Ok(Value::Null),
        },
        "downloads_add_books" => {
            let mut selection = api::downloads_add_books(
                db,
                u32_list(params, "bookIds")?,
                bool_of(params, "unreadOnly")?,
            )?;
            redact_challenge(&mut selection.queue);
            encode(selection)
        }
        "downloads_repair" => snapshot(api::downloads_repair(
            db,
            u32_of(params, "bookId")?,
            u32_list(params, "chapters")?,
            typed(params, "tokens").map_err(|_| invalid("tokens"))?,
        )?),
        "queue_reviewed_updates" => {
            snapshot(api::queue_reviewed_updates(db, typed(params, "entries")?)?)
        }
        "review_download_eviction" => encode(api::review_download_eviction(
            db,
            u32_of(params, "bookId")?,
            u32_list(params, "chapters")?,
            super::string(params, "readRevision")?,
        )?),
        "evict_reviewed_downloads" => snapshot(api::evict_reviewed_downloads(
            db,
            u32_of(params, "bookId")?,
            u32_list(params, "chapters")?,
            super::string(params, "review")?,
        )?),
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
        "downloads_review_controls" => encode(api::downloads_review_controls(
            db,
            typed(params, "revision")?,
            u32_list(params, "bookIds")?,
        )?),
        "downloads_control_reviewed" => snapshot(api::downloads_control_reviewed(
            db,
            typed(params, "operation").map_err(|_| invalid("operation"))?,
            u32_of(params, "bookId")?,
            super::string(params, "review")?,
        )?),
        "downloads_clear_reviewed" => snapshot(api::downloads_clear_reviewed(
            db,
            typed(params, "revision")?,
        )?),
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
            if !verify_challenge(state, &actual.source_id, &actual.request, || {
                if api::downloads_load(db.clone())?.challenge.as_ref() != Some(&actual) {
                    return Err("downloads.stale".into());
                }
                Ok(())
            })? {
                return Err("downloads.verification".into());
            }
            let _guard = lock(&state.db_lock);
            snapshot(api::downloads_verify(db, actual)?)
        }
        _ => Err("downloads.invalid".into()),
    }
}

/// Called only after terminal authentication, app lock and database checks.
/// The engine owns scheduling, per-job source checks and snapshot redaction.
pub(super) fn terminal(state: &ServerState, method: &str, params: &Value) -> Result<Value, String> {
    use nextreader_engine::{
        data::downloads::terminal as queue, domain::downloads::DownloadAction,
    };
    use serde::Deserialize;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields, rename_all = "camelCase")]
    struct Add {
        book_ids: [u32; 1],
        unread_only: bool,
        enqueue_only: bool,
        #[serde(default)]
        consent: bool,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields, rename_all = "camelCase")]
    struct Control {
        operation: DownloadAction,
        book_id: Option<u32>,
        #[serde(default)]
        consent: bool,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields, rename_all = "camelCase")]
    struct Repair {
        book_id: u32,
        chapters: [u32; 1],
        tokens: [String; 1],
        confirmed: bool,
    }

    const INVALID: &str = "downloads.invalid";
    let args = params.as_object().ok_or(INVALID)?;
    let db = state.db_path();
    let dir = state.sources_dir();
    let _guard = collection_lock(state)?;
    match method {
        "downloads_load" if args.is_empty() => {
            encode(queue::poll(&db, &dir, -1)?.ok_or("downloads.storage")?)
        }
        "downloads_pending_chapters" if args.len() == 1 => encode(api::downloads_pending_chapters(
            db,
            u32_of(args, "bookId")?,
        )?),
        "downloads_poll" if args.len() == 1 => {
            let revision = args
                .get("revision")
                .and_then(Value::as_i64)
                .ok_or(INVALID)?;
            encode(queue::poll(&db, &dir, revision)?)
        }
        "downloads_add_books" => {
            let request = Add::deserialize(params).map_err(|_| INVALID)?;
            if !request.enqueue_only && !request.consent {
                return Err("downloads.consent".into());
            }
            encode(queue::add(
                &db,
                &dir,
                request.book_ids[0],
                request.unread_only,
                request.enqueue_only,
            )?)
        }
        "downloads_repair" => {
            let request = Repair::deserialize(params).map_err(|_| INVALID)?;
            if !request.confirmed {
                return Err("downloads.confirmation".into());
            }
            let [token] = request.tokens;
            encode(queue::repair(
                &db,
                &dir,
                request.book_id,
                request.chapters[0],
                token,
            )?)
        }
        "downloads_control" => {
            let request = Control::deserialize(params).map_err(|_| INVALID)?;
            if matches!(
                request.operation,
                DownloadAction::Resume | DownloadAction::RetryFailed
            ) && !request.consent
            {
                return Err("downloads.consent".into());
            }
            encode(queue::control(
                &db,
                &dir,
                request.operation,
                request.book_id,
            )?)
        }
        _ => Err(INVALID.into()),
    }
}
