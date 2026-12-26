//! Manual progress is reviewed locally, then sent one approved title at a time.
use super::{
    Client, Conflict, Operation, Rejected, Result, Stale, Storage, TrackIssue, Tracker,
    snapshot::Snapshot, storage, sync,
};
use crate::{
    data::{credentials, sqlite::SqliteLibrary},
    domain::tracking::{TrackingLinkedBook, TrackingProgressItem, TrackingProgressState},
};

fn review(account: &Snapshot, book: TrackingLinkedBook) -> Result<TrackingProgressItem> {
    let link = account.link(book.book_id).ok_or(Stale)?;
    let shared = account.shares_title(book.book_id, &link.title.id);
    Ok(TrackingProgressItem::review(book, link, shared))
}

pub fn review_progress(
    db: &str,
    tracker: Tracker,
    revision: &str,
    book_ids: Vec<u32>,
) -> Result<Vec<TrackingProgressItem>, String> {
    let load = || -> Result<Vec<TrackingProgressItem>> {
        if !(1..=25).contains(&book_ids.len())
            || book_ids
                .iter()
                .enumerate()
                .any(|(i, id)| *id == 0 || book_ids[..i].contains(id))
        {
            return Err(Rejected);
        }
        let mut library = SqliteLibrary::open(db).map_err(|_| Storage)?;
        let tx = library.connection().transaction().map_err(|_| Storage)?;
        credentials::require_unlocked(&tx).map_err(|_| Storage)?;
        let row = storage::read_in(&tx, tracker)?;
        if row.revision != revision {
            return Err(Stale);
        }
        let account = row.snapshot?.ok_or(Stale)?;
        let books = sync::local_books(&tx, book_ids.iter().copied())?;
        if books.len() != book_ids.len() {
            return Err(Stale);
        }
        books
            .into_iter()
            .map(|book| review(&account, book))
            .collect()
    };
    load().map_err(TrackIssue::public)
}

// Keep the local snapshot short. Neither provider call holds a DB connection.
fn current_book(db: &str, operation: &Operation<'_>, id: u32) -> Result<TrackingLinkedBook> {
    let mut library = SqliteLibrary::open(db).map_err(|_| Storage)?;
    let tx = library.connection().transaction().map_err(|_| Storage)?;
    let book = sync::local_books(&tx, [id])?.pop().ok_or(Stale)?;
    credentials::require_unlocked(&tx).map_err(|_| Storage)?;
    operation.check(&tx)?;
    Ok(book)
}

pub fn send_progress(
    db: &str,
    tracker: Tracker,
    revision: &str,
    item: TrackingProgressItem,
) -> Result<String, String> {
    let mut attempted = false;
    let result = (|| -> Result<String> {
        let id = item.book.book_id;
        if id == 0 || item.state != TrackingProgressState::Ready {
            return Err(Rejected);
        }
        let (operation, row) = Operation::begin(db, tracker, Some(revision))?;
        let mut account = row.snapshot?.ok_or(Stale)?;
        let current = review(&account, current_book(db, &operation, id)?)?;
        if current != item {
            return Err(Stale);
        }
        let mut reading = current.advance().ok_or(Rejected)?;
        let client = Client::for_account(&account)?;
        attempted = true;
        let remote = client.lookup(&current.title.id)?.ok_or(Conflict)?;
        if Some(remote.reading) != current.previous {
            return Err(Conflict);
        }
        if current_book(db, &operation, id)? != current.book {
            return Err(Stale);
        }
        client.push(&current.title.id, reading, Some(&remote))?;
        reading.score = remote.reading.score;
        account.binding(id)?.reading = Some(reading);
        operation.save_revision(&account)
    })();
    if attempted {
        sync::log(db, false, result.is_ok());
    }
    result.map_err(TrackIssue::public)
}
