//! Device-local account use cases. Remote reads and explicitly approved writes
//! use fresh snapshots. All public failures are stable tracking issue codes.
mod authorization;
mod http;
mod manifest;
mod progress;
mod provider;
mod snapshot;
mod storage;
pub(super) use storage::{before_book_restore, has_links};
mod sync;
pub(super) use manifest::{import_manifest, sync_manifest};
pub use progress::{review_progress, send_progress};
pub use sync::{linked, sync_policy, sync_reviewed};

#[cfg(test)]
mod tests;

use crate::domain::tracking::{
    Reading, TrackIssue, Tracker, TrackerInfo, TrackerTitle, TrackingAction, TrackingAuthorization,
    TrackingChange, TrackingSignIn,
};
use TrackIssue::{Busy, Conflict, Rejected, Stale, Storage};
use provider::Client;
use std::collections::VecDeque;
use std::sync::Mutex;
use storage::Operation;

type Result<T, E = TrackIssue> = std::result::Result<T, E>;

/// Desktop and mobile clients can import the previous OS vault one provider
/// at a time. Only true permits compare-and-delete of the original value.
pub fn import(db: &str, tracker: Tracker, legacy: String) -> Result<bool, String> {
    storage::import(db, tracker, legacy).map_err(TrackIssue::public)
}

pub fn origin(address: &str) -> Result<String, String> {
    http::origin(address).map_err(TrackIssue::public)
}

pub fn accounts(db: &str, book_id: Option<u32>) -> Result<Vec<TrackerInfo>, String> {
    if book_id == Some(0) {
        return Err(Rejected.public());
    }
    storage::scan(db, |tracker, row| {
        let unreadable = row.snapshot.is_err();
        let state = row.snapshot.ok().flatten();
        let (registration, redirect) = authorization::registration(tracker);
        let host = state
            .as_ref()
            .and_then(|s| s.origin.as_deref())
            .and_then(|s| s.strip_prefix("https://"))
            .or_else(|| provider::host(tracker));
        let issue = if unreadable {
            Some(Storage)
        } else {
            automatic_issue(&row.revision)
        };
        Some(TrackerInfo {
            tracker,
            connected: state.is_some(),
            unreadable,
            issue,
            revision: row.revision,
            host: host.map(str::to_owned),
            registration,
            redirect,
            scores: tracker.scores(),
            rereading: tracker.rereading(),
            name: state.as_ref().map(|s| s.name.clone()).unwrap_or_default(),
            count: state.as_ref().map_or(0, |s| s.count()),
            link: book_id.and_then(|id| state.as_ref()?.link(id)),
        })
    })
    .map_err(TrackIssue::public)
}

pub fn connect(db: &str, input: TrackingSignIn) -> Result<(), String> {
    authorization::connect(db, input).map_err(TrackIssue::public)
}

pub fn authorize(
    db: &str,
    tracker: Tracker,
    client_id: &str,
    reply: &str,
) -> Result<TrackingAuthorization, String> {
    authorization::authorize(db, tracker, client_id, reply).map_err(TrackIssue::public)
}

pub fn finish(db: &str, attempt_id: &str) -> Result<(), String> {
    authorization::finish(db, attempt_id).map_err(TrackIssue::public)
}

pub fn cancel(db: &str, attempt_id: &str) -> Result<(), String> {
    authorization::cancel(db, attempt_id).map_err(TrackIssue::public)
}

pub fn search(
    db: &str,
    tracker: Tracker,
    revision: &str,
    query: &str,
) -> Result<Vec<TrackerTitle>, String> {
    let search = || {
        let text = query.trim();
        if text.is_empty() || text.encode_utf16().count() > 200 {
            return Err(Rejected);
        }
        let (operation, row) = Operation::begin(db, tracker, Some(revision))?;
        let state = row.snapshot?.ok_or(Stale)?;
        let titles = Client::for_account(&state)?.search(text)?;
        operation.current()?;
        Ok(titles)
    };
    search().map_err(TrackIssue::public)
}

pub fn change(db: &str, change: TrackingChange) -> Result<(), String> {
    let manual = matches!(
        change.action,
        TrackingAction::Refresh | TrackingAction::Send
    );
    let result = apply(db, change).map_err(TrackIssue::public);
    if manual {
        sync::log(db, false, result.is_ok());
    }
    result
}

fn apply(db: &str, change: TrackingChange) -> Result<()> {
    use TrackingAction::{Automatic, Disconnect, Link, Refresh, Send, Unlink};
    change.validate()?;
    let (operation, row) = Operation::begin(db, change.tracker, Some(&change.revision))?;
    if change.action == Disconnect {
        if row.revision.is_empty() {
            return Err(Stale);
        }
        return operation.save(None);
    }
    let book = change.book_id.ok_or(Rejected)?;
    let mut state = row.snapshot?.ok_or(Stale)?;
    match change.action {
        Disconnect => return Err(Rejected),
        Link => {
            if state.link(book).is_some() {
                return Err(Conflict);
            }
            let mut title = change.title.ok_or(Rejected)?;
            title.title = provider::clean_label(&title.title).map_err(|_| Rejected)?;
            if !(0..=1_000_000).contains(&title.chapters) {
                return Err(Rejected);
            }
            let entry = Client::for_account(&state)?.lookup(&title.id)?;
            state.add(book, title, entry.map(|e| e.reading))?;
        }
        Unlink => state.remove(book)?,
        Automatic => {
            let link = state.binding(book)?;
            let enabled = change.enabled.ok_or(Rejected)?;
            if enabled && link.reading.is_none() {
                return Err(Rejected);
            }
            link.automatic = enabled;
            if let Some(key) = change.review_key {
                let current = sync::current_book(db, &operation, book)?;
                if current.review_key.as_deref() != Some(key.as_str()) {
                    return Err(Stale);
                }
                return operation.save_reviewed_automatic(&state, book, &key);
            }
        }
        Refresh | Send => {
            let link = state.link(book).ok_or(Stale)?;
            let client = Client::for_account(&state)?;
            // The proposed reading is an explicit edit and may deliberately
            // differ from the local chapter, status or score.
            let send = if let Some(reading) = change.reading {
                let current = sync::current_book(db, &operation, book)?;
                if change.review_key.is_some() && change.review_key != current.review_key {
                    return Err(Stale);
                }
                Some((reading, current))
            } else {
                None
            };
            let remote = client.lookup(&link.title.id)?;
            let previous = remote.as_ref().map(|r| r.reading);
            if let Some((mut reading, reviewed)) = send {
                if previous != link.last {
                    return Err(Conflict);
                }
                if sync::current_book(db, &operation, book)? != reviewed {
                    return Err(Stale);
                }
                client.push(&link.title.id, reading, remote.as_ref())?;
                reading.score = reading.score.or(previous.and_then(|v| v.score));
                state.binding(book)?.reading = Some(reading);
            } else {
                refresh_binding(state.binding(book)?, previous);
            }
        }
    }
    operation.save(Some(&state))
}

fn refresh_binding(binding: &mut snapshot::Binding, reading: Option<Reading>) {
    binding.reading = reading;
    // A replacement entry must receive its own automatic-update approval.
    binding.automatic &= reading.is_some();
}

// The current account revision is random per commit. Successful changes,
// including disconnect, automatically make earlier transient errors irrelevant.
static ISSUES: Mutex<VecDeque<(String, TrackIssue)>> = Mutex::new(VecDeque::new());

fn automatic_issue(revision: &str) -> Option<TrackIssue> {
    ISSUES
        .lock()
        .ok()?
        .iter()
        .find(|(key, _)| key == revision)
        .map(|(_, value)| *value)
}

fn remember(revision: &str, issue: TrackIssue) {
    if let Ok(mut issues) = ISSUES.lock() {
        issues.retain(|(key, _)| key != revision);
        if issues.len() >= 64 {
            issues.pop_front();
        }
        issues.push_back((revision.into(), issue));
    }
}

/// True only when the remote progress was advanced and saved locally.
fn advance(
    db: &str,
    tracker: Tracker,
    revision: &str,
    book: u32,
    chapter: i32,
    wifi_connected: bool,
) -> Result<bool> {
    let (operation, row) = Operation::begin(db, tracker, Some(revision))?;
    let mut state = row.snapshot?.ok_or(Stale)?;
    let Some(link) = state.link(book).filter(|link| link.should_check(chapter)) else {
        return Ok(false);
    };
    let reviewed = sync::current_book(db, &operation, book)?;
    let client = Client::for_account(&state)?;
    let remote = client.lookup(&link.title.id)?;
    let previous = remote.as_ref().map(|entry| entry.reading);
    let Some(mut reading) = previous.and_then(|value| value.advance(chapter)) else {
        if previous != link.last {
            refresh_binding(state.binding(book)?, previous);
            operation.save(Some(&state))?;
        }
        return Ok(false);
    };
    if !sync::can_push_automatic(db, &operation, wifi_connected, &reviewed, chapter)? {
        return Ok(false);
    }
    client.push(&link.title.id, reading, remote.as_ref())?;
    reading.score = previous.and_then(|value| value.score);
    state.binding(book)?.reading = Some(reading);
    operation.save(Some(&state))?;
    Ok(true)
}

/// A missed update never blocks reading or becomes a later unsolicited push.
/// At most one operation per provider is allowed across processes.
pub fn record(
    db: &str,
    book_id: u32,
    chapter: i32,
    total: i32,
    incognito: bool,
) -> Result<(), String> {
    record_network(db, book_id, chapter, total, incognito, false)
}

pub fn record_network(
    db: &str,
    book_id: u32,
    chapter: i32,
    total: i32,
    incognito: bool,
    wifi_connected: bool,
) -> Result<(), String> {
    if incognito || book_id == 0 || !(1..=1_000_000).contains(&chapter) || chapter > total {
        return Ok(());
    }
    let Ok(mut candidates) = storage::scan(db, |tracker, row| {
        row.snapshot
            .ok()??
            .link(book_id)?
            .should_check(chapter)
            .then_some((tracker, row.revision))
    }) else {
        return Ok(());
    };
    if candidates.is_empty() || !sync::allowed(db, wifi_connected) {
        return Ok(());
    }
    let run = |tracker: Tracker, revision: &str| match advance(
        db,
        tracker,
        revision,
        book_id,
        chapter,
        wifi_connected,
    ) {
        Ok(false) => {}
        Ok(true) => sync::log(db, true, true),
        Err(issue) => {
            sync::log(db, true, false);
            remember(revision, issue);
        }
    };
    if let Some((first, key)) = candidates.pop() {
        std::thread::scope(|scope| {
            for (tracker, revision) in &candidates {
                if std::thread::Builder::new()
                    .name("tracker-progress".into())
                    .spawn_scoped(scope, || run(*tracker, revision))
                    .is_err()
                {
                    remember(revision, Busy)
                }
            }
            run(first, &key)
        });
    }
    Ok(())
}
