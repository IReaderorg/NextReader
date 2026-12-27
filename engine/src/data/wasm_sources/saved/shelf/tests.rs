use super::*;
use crate::data::{linked::linked_digest, sqlite::evict_path, wasm_sources::saved::insert_in};

const SOURCE: &str = "example.library";
const WORK: &str = "https://works.example.org/library/one";

fn with_profile(test: impl FnOnce(&str)) {
    let dir = tempfile::tempdir().expect("profile");
    let path = dir.path().join("library.sqlite");
    let db = path.to_str().expect("path");
    test(db);
    evict_path(db);
}

#[test]
fn matching_happens_before_cursor_and_search_does_not_suggest_an_unrelated_resume() {
    with_profile(|db| {
        let mut library = SqliteLibrary::open(db).expect("fresh profile");
        let conn = library.connection();
        let first = insert_in(conn, SOURCE, WORK, "Coast One", "manhwa").expect("first");
        let mut newest = first;
        for (slug, kind) in [("two", "manhua"), ("three", "series"), ("four", "audio")] {
            let url = format!("{WORK}/{slug}");
            let id = insert_in(conn, SOURCE, &url, &format!("Coast {slug}"), kind).expect("save");
            if kind == "manhua" {
                newest = id;
            }
        }
        let work = linked_digest(SOURCE, WORK);
        conn.execute(
            "INSERT INTO media_illustrated_positions VALUES(?1,?2,'',?3,?4,1,500000,3)",
            params![first, &work[..], "a".repeat(64), "b".repeat(64)],
        )
        .expect("page position");
        reading(conn, first, 4, "One", Some("Two")).expect("checkpoint");
        drop(library);
        evict_path(db);
        let top = page(db, "manga", "", None, 1).expect("illustrated shelf");
        assert!(top.has_more);
        assert_eq!(top.items.len(), 1);
        assert_eq!(top.items[0].media.id, newest);
        let resume = top.resume.expect("older work with recent reading");
        assert_eq!(resume.media.id, first);
        assert_eq!(resume.media.position_revision, 3);
        assert_eq!(resume.progress, Some(0.375));
        assert_eq!(resume.next_title.as_deref(), Some("Two"));
        let second = page(db, "manga", "", Some(newest), 1).expect("second page");
        assert!(!second.has_more && second.resume.is_none());
        assert_eq!(second.items[0].media.id, first);
        let results = page(db, "universal", "  COAST TWo ", None, 4).expect("local search");
        assert_eq!(results.items.len(), 1);
        assert_eq!(results.items[0].media.id, newest);
        assert!(results.resume.is_none());
        assert!(
            page(db, "series", "", None, 24)
                .expect("shows")
                .resume
                .is_none()
        );
        assert!(page(db, "other", "", None, 1).is_err());
        assert!(page(db, "universal", "", None, 25).is_err());
        assert!(page(db, "manga", "", Some(0), 1).is_err());
        let mut library = SqliteLibrary::open(db).expect("reopen");
        library
            .connection()
            .execute("DELETE FROM media_illustrated_positions", [])
            .expect("clear");
        let shelf = page(db, "manga", "", None, 2).expect("after clear");
        assert!(shelf.resume.is_none());
        assert!(
            shelf
                .items
                .iter()
                .all(|item| item.progress.is_none() && item.next_title.is_none())
        );
    });
}

#[test]
fn playback_uses_its_existing_key_and_forgets_only_the_deleted_checkpoint() {
    with_profile(|db| {
        let mut library = SqliteLibrary::open(db).expect("fresh profile");
        let conn = library.connection();
        let id = insert_in(conn, SOURCE, WORK, "Summer", "anime").expect("show");
        let key = "c".repeat(64);
        conn.execute("INSERT INTO media_positions VALUES(?1,1,8000,2000)", [&key])
            .expect("playback position");
        playback(conn, "example.other", WORK, &key, None, None).expect("provider mismatch");
        assert!(
            page(db, "series", "", None, 1)
                .expect("show")
                .resume
                .is_none()
        );
        playback(
            conn,
            SOURCE,
            WORK,
            &key,
            Some("Episode 1"),
            Some("Episode 2"),
        )
        .expect("associate");
        let resume = page(db, "series", "", None, 1)
            .expect("series")
            .resume
            .expect("continue");
        assert_eq!(resume.media.id, id);
        assert_eq!(resume.progress, Some(0.25));
        assert_eq!(resume.position_title.as_deref(), Some("Episode 1"));
        conn.execute("UPDATE media_positions SET position_ms=0", [])
            .expect("ended");
        assert!(
            page(db, "series", "", None, 1)
                .expect("next episode")
                .resume
                .is_some()
        );
        playback(
            conn,
            SOURCE,
            WORK,
            &key,
            Some("https://invalid.example/stream"),
            None,
        )
        .expect("redact");
        let ended = page(db, "series", "", None, 1).expect("ended");
        assert!(ended.resume.is_none() && ended.items[0].position_title.is_none());
        conn.execute("DELETE FROM media_positions", [])
            .expect("forget");
        let shelf = page(db, "series", "", None, 1).expect("still saved");
        assert_eq!(shelf.items[0].media.id, id);
        assert!(shelf.items[0].progress.is_none());
    });
}

#[test]
fn earlier_profile_keeps_saved_items_without_inventing_activity_on_upgrade() {
    with_profile(|db| {
        let mut library = SqliteLibrary::open(db).expect("profile");
        let conn = library.connection();
        let id = insert_in(conn, SOURCE, WORK, "Original", "movie").expect("save");
        conn.execute_batch(
            "DROP TRIGGER saved_media_forget_reading;
             DROP INDEX saved_media_current_page;
             DROP TABLE saved_media_activity;
             DROP TABLE saved_media_artwork;
             PRAGMA user_version=54;",
        )
        .expect("pre-shelf schema");
        drop(library);
        for _ in 0..2 {
            evict_path(db);
            let shelf = page(db, "movies", "", None, 1).expect("upgrade and reopen");
            assert_eq!(shelf.items[0].media.id, id);
            assert!(shelf.items[0].artwork.is_none() && shelf.resume.is_none());
        }
    });
}
