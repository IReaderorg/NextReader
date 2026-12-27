//! Public application operations exercised against real local HTTP and
//! temporary, device-sealed libraries. No test accounts or provider access.
use super::*;
use crate::{
    data::service_fixture::{Received, Reply, json, provider, provider_with},
    domain::tracking::*,
};
use rusqlite::Connection;
use serde_json::{Value, json as value};
use std::collections::HashMap;

mod oauth;
mod providers;
mod recovery;

const TOKEN: &str = "synthetic-tracker-session";
const BOOK: u32 = 42;
const MAL: &str = "https://api.myanimelist.net";
const ANILIST: &str = "https://graphql.anilist.co";
const KITSU: &str = "https://kitsu.app";
const MANGA: &str = "https://api.mangaupdates.com";
const NOVEL: &str = "https://novel.example";

struct TestLibrary {
    dir: tempfile::TempDir,
    #[cfg(not(target_os = "windows"))]
    slot: String,
}

impl Drop for TestLibrary {
    fn drop(&mut self) {
        crate::data::sqlite::evict_path(
            &self.dir.path().join("books.sqlite").display().to_string(),
        );
        #[cfg(not(target_os = "windows"))]
        crate::data::credentials::device::release_slot(&self.slot);
    }
}

fn library() -> (TestLibrary, String) {
    let dir = tempfile::tempdir().expect("library");
    let db = dir.path().join("books.sqlite").display().to_string();
    #[cfg(not(target_os = "windows"))]
    let slot = {
        use crate::data::credentials::device;
        let slot = device::slot(&db).expect("slot");
        let key = device::create(&db).expect("provision");
        device::unlock(&db, key).expect("unlock");
        slot
    };
    let initial = accounts(&db, None).expect("read accounts");
    assert_eq!(initial.len(), 5);
    assert!(initial.iter().all(|row| !row.connected && !row.unreadable));
    // A progress write requires a real, still-present library edition.
    let mut conn = Connection::open(&db).expect("fixture database");
    let count = 12u32;
    let chapters: Vec<_> = (1..=count).map(|n| format!("Chapter {n}")).collect();
    let digest = crate::domain::book_digest(
        "Moon",
        "Fixture",
        chapters.iter().map(|title| (title.as_str(), "Text")),
    )
    .expect("portable edition");
    let tx = conn.transaction().expect("seed edition");
    tx.execute(
        "INSERT INTO books(id,digest,title,author,chapter_count)
         VALUES (?1,?2,'Moon','Fixture',?3)",
        rusqlite::params![BOOK, &digest[..], count],
    )
    .expect("linked edition");
    for (i, title) in (0..count).zip(chapters) {
        tx.execute(
            "INSERT INTO chapters(book_id,ordinal,title,body,was_read)
             VALUES(?1,?2,?3,'Text',?4)",
            rusqlite::params![BOOK, i, title, i < 4],
        )
        .expect("chapter history");
    }
    tx.commit().expect("save fixture");
    (
        TestLibrary {
            dir,
            #[cfg(not(target_os = "windows"))]
            slot,
        },
        db,
    )
}

fn sign_in(tracker: Tracker) -> TrackingSignIn {
    TrackingSignIn {
        tracker,
        method: TrackingMethod::Token,
        secret: TOKEN.into(),
        client_id: String::new(),
        username: String::new(),
        code: String::new(),
        origin: (tracker == Tracker::MyNovelList).then(|| NOVEL.into()),
        replace_revision: None,
    }
}

fn info(db: &str, tracker: Tracker) -> TrackerInfo {
    accounts(db, Some(BOOK))
        .expect("read status")
        .into_iter()
        .find(|a| a.tracker == tracker)
        .expect("tracker")
}

fn request(db: &str, tracker: Tracker, action: TrackingAction) -> TrackingChange {
    TrackingChange {
        tracker,
        revision: info(db, tracker).revision,
        action,
        book_id: (action != TrackingAction::Disconnect).then_some(BOOK),
        title: None,
        enabled: None,
        reading: None,
        review_key: None,
    }
}

fn link_first(db: &str, tracker: Tracker) {
    let mut input = request(db, tracker, TrackingAction::Link);
    let mut titles = search(db, tracker, &input.revision, "  月 & 星  ").expect("titles");
    let title = titles.pop().expect("first");
    assert_eq!(title.title, "Moon");
    assert_eq!(title.chapters, 12);
    input.title = Some(title);
    change(db, input).expect("link");
}

fn send(
    db: &str,
    tracker: Tracker,
    chapter: i32,
    status: ReadingStatus,
    score: Option<i32>,
) -> Result<(), String> {
    let mut input = request(db, tracker, TrackingAction::Send);
    input.reading = Some(Reading {
        chapter,
        status,
        score,
    });
    change(db, input)
}

fn automatic(db: &str, tracker: Tracker, enabled: bool) -> Result<(), String> {
    let mut input = request(db, tracker, TrackingAction::Automatic);
    input.enabled = Some(enabled);
    change(db, input)
}

fn body(request: &Received) -> Value {
    serde_json::from_slice(&request.bytes).expect("JSON payload")
}
fn form(request: &Received) -> HashMap<String, String> {
    url::form_urlencoded::parse(&request.bytes)
        .into_owned()
        .collect()
}
fn query(request: &Received) -> HashMap<String, String> {
    let path = request.line.split_ascii_whitespace().nth(1).expect("path");
    let (_, query) = path.split_once('?').expect("query");
    url::form_urlencoded::parse(query.as_bytes())
        .into_owned()
        .collect()
}
fn authenticated(rows: &[Received]) {
    for row in rows {
        assert_eq!(row.headers["authorization"], format!("Bearer {TOKEN}"));
        assert!(!row.line.contains(TOKEN));
    }
}
