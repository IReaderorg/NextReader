use super::*;
use crate::data::{
    sqlite::{SqliteLibrary, evict_path},
    wasm_sources::{
        WasmIllustratedVisit, WasmSourceSelection,
        saved::{insert_in, shelf},
    },
};
use crate::domain::{
    activity::ActivityRepository,
    illustrated::{IllustratedChapter, IllustratedEdit, IllustratedPage, IllustratedPlan},
    linked::{LinkedChapter, LinkedRepository},
};

const SOURCE: &str = "example.library";
const WORK: &str = "https://works.example.org/library/one";
const CHAPTER: &str = "https://works.example.org/library/one/c2";
const NAME: &str = "Coast";

fn with_profile(test: impl FnOnce(&str)) {
    let dir = tempfile::tempdir().expect("create isolated visit profile");
    let path = dir.path().join("library.sqlite");
    let db = path
        .to_str()
        .expect("encode the temporary database path as UTF-8");
    test(db);
    evict_path(db);
}

fn leaf() -> IllustratedPosition {
    IllustratedPosition {
        chapter_key: "a".repeat(64),
        page_key: "b".repeat(64),
        page: 1,
        offset: 250000,
    }
}

fn frame(id: u32, revision: u32, position: &IllustratedPosition) -> IllustratedVisitWrite<'_> {
    IllustratedVisitWrite {
        source: SOURCE,
        book: WORK,
        title: NAME,
        chapter: Some(CHAPTER),
        label: "Second",
        pages: 4,
        position,
        id,
        revision,
    }
}

fn record(
    conn: &Connection,
    id: u32,
    revision: u32,
    page: &IllustratedPosition,
) -> IllustratedProgress {
    reading(conn, frame(id, revision, page)).expect("record the rendered illustrated page")
}

#[test]
fn recording_disabled_neither_opens_a_profile_nor_accepts_a_checkpoint() {
    with_profile(|db| {
        let selection = WasmSourceSelection {
            source_id: SOURCE.into(),
            expected_sha256: "1".repeat(64),
            expected_origins: vec!["https://works.example.org".into()],
            expected_cover_origins: vec![],
        };
        let mut request = WasmIllustratedVisit {
            book_url: WORK.into(),
            book_title: NAME.into(),
            chapter_url: Some(CHAPTER.into()),
            recording: false,
            edit: None,
        };
        assert!(
            progress::visit(db, db, &selection, &request)
                .expect("skip the disabled history lookup")
                .is_none()
        );
        request.edit = Some(IllustratedEdit {
            book_id: 0,
            revision: 0,
            chapter_key: leaf().chapter_key,
            page_id: "synthetic".into(),
            offset: 0,
            action: "resume".into(),
        });
        assert_eq!(
            progress::visit(db, db, &selection, &request)
                .expect_err("reject a checkpoint with recording disabled"),
            "source.permission"
        );
        assert!(!std::path::Path::new(db).exists());

        let mut library = SqliteLibrary::open(db).expect("seed a previously enabled profile");
        let conn = library.connection();
        let previous = record(conn, 0, 0, &leaf());
        let mut edit = request
            .edit
            .take()
            .expect("reuse the disabled checkpoint request");
        assert!(
            progress::visit(db, db, &selection, &request)
                .expect("skip reading a real position while recording is disabled")
                .is_none()
        );
        edit.book_id = previous.book_id;
        edit.revision = previous.revision;
        request.edit = Some(edit);
        assert_eq!(
            progress::visit(db, db, &selection, &request)
                .expect_err("deny even the current visit ID while recording is disabled"),
            "source.permission"
        );
        assert_eq!(
            illustrated(conn, SOURCE, WORK)
                .expect("read the unchanged position after the rejected write"),
            Some(previous)
        );
    });
}

#[test]
fn competing_first_frame_and_foreign_visit_id_cannot_replace_or_fork_a_visit() {
    with_profile(|db| {
        let mut library = SqliteLibrary::open(db).expect("open a profile for concurrent readers");
        let conn = library.connection();
        let first = record(conn, 0, 0, &leaf());
        let late = IllustratedPosition {
            offset: 750_000,
            ..leaf()
        };
        assert_eq!(
            reading(conn, frame(0, 0, &late)).expect_err("reject a second initial checkpoint"),
            STALE
        );
        let other = "example.other";
        assert_eq!(
            reading(
                conn,
                IllustratedVisitWrite {
                    source: other,
                    ..frame(first.book_id, first.revision, &late)
                }
            )
            .expect_err("reject a visit ID borrowed from another source"),
            STALE
        );
        assert_eq!(
            illustrated(conn, SOURCE, WORK)
                .expect("read the winning checkpoint after both conflicts"),
            Some(first)
        );
        assert_eq!(
            illustrated(conn, other, WORK)
                .expect("check the other source for a spurious visit")
                .expect("keep the other work eligible for its own first frame")
                .book_id,
            0
        );
    });
}

#[test]
fn visit_is_not_membership_and_survives_reopen_but_not_removal_or_a_stale_write() {
    with_profile(|db| {
        let mut library = SqliteLibrary::open(db).expect("open an empty visit profile");
        let initial = illustrated(library.connection(), SOURCE, WORK)
            .expect("look up an unowned illustrated work")
            .expect("return a writable initial position for an unowned work");
        assert_eq!((initial.book_id, initial.revision), (0, 0));
        assert_eq!(
            library
                .preview_activity_clear(true)
                .expect("preview History before the first rendered page")
                .count,
            0
        );
        let first = record(library.connection(), 0, 0, &leaf());
        drop(library);
        evict_path(db);
        assert!(
            shelf::page(db, "universal", "", None, 8)
                .expect("read Library after reopening an unsaved visit")
                .items
                .is_empty()
        );
        let visible = history::page(db, "", None, 1, true)
            .expect("load the latest visit after a cold reopen");
        assert_eq!(visible.items.len(), 1);
        assert_eq!(visible.items[0].progress, Some(0.3125));
        let json = serde_json::to_string(&visible)
            .expect("serialize History display data for the privacy assertion");
        assert!(!json.contains("https:") && !json.contains(&leaf().page_key));
        let old = &visible.items[0].token;
        let mut library =
            SqliteLibrary::open(db).expect("reopen the profile to resume the illustrated work");
        let restored = illustrated(library.connection(), SOURCE, WORK)
            .expect("read the persisted illustrated position")
            .expect("retain the unsaved checkpoint after reopen");
        assert_eq!(restored.resume, Some(leaf()));
        let review = library
            .preview_activity_clear(true)
            .expect("capture the first revision for a reviewed clear");
        assert_eq!(review.count, 1);
        let next = record(
            library.connection(),
            first.book_id,
            1,
            &IllustratedPosition {
                offset: 500_000,
                ..leaf()
            },
        );
        assert!(library.clear_activity_reviewed(&review).is_err());
        drop(library);
        assert!(history::remove(db, old, true).is_err());
        let visible = history::page(db, "coa", None, 8, false)
            .expect("find the updated visit by title after stale removal");
        assert_eq!(visible.items.len(), 1);
        assert_eq!(visible.items[0].progress, Some(0.375));
        let token = &visible.items[0].token;
        assert!(history::remove(db, token, false).is_err());
        history::remove(db, token, true).expect("remove the exact approved visit");
        assert!(
            history::page(db, "", None, 8, false)
                .expect("list History after removing the visit")
                .items
                .is_empty()
        );
        let mut library = SqliteLibrary::open(db).expect("reopen the profile after visit removal");
        let conn = library.connection();
        let cleared = illustrated(conn, SOURCE, WORK)
            .expect("read the position after History removal")
            .expect("keep the unsaved resume position after removal");
        assert_eq!(cleared.resume, next.resume);
        assert!(cleared.revision > next.revision);
        let forgotten: bool = conn.query_row(
            "SELECT source_id='' AND book_url='' AND title='' AND chapter_url IS NULL AND position_title IS NULL FROM media_visits",
            [], |row| row.get(0)).expect("inspect the redacted visit metadata");
        assert!(forgotten);
        assert!(reading(conn, frame(first.book_id, next.revision, &leaf())).is_err());
        record(conn, cleared.book_id, cleared.revision, &leaf());
        library
            .clear_history(None)
            .expect("clear all History after a new visit");
        assert!(
            history::page(db, "", None, 8, false)
                .expect("list History after the global clear")
                .items
                .is_empty()
        );
    });
}

#[test]
fn saved_and_unsaved_history_page_independently_with_equal_ids_and_timestamps() {
    with_profile(|db| {
        let mut library =
            SqliteLibrary::open(db).expect("open the profile for tied visit timestamps");
        let conn = library.connection();
        let preview = record(conn, 0, 0, &leaf());
        let other = "example.other";
        let id = insert_in(conn, other, WORK, NAME, "comic")
            .expect("save the same work locator from the other source");
        assert_eq!(id, preview.book_id);
        let hash = linked_digest(other, WORK);
        progress::restore_positions(&progress::MEDIA, conn, Some(id), &hash, &[leaf()], true)
            .expect("restore the saved comic position for the pagination fixture");
        shelf::reading(conn, id, 4, "One", None).expect("record the saved comic visit");
        conn.execute(
            "UPDATE saved_media_activity SET updated_ms=(SELECT updated_ms FROM media_visits)",
            [],
        )
        .expect("align saved and unsaved timestamps for the cursor boundary");
        drop(library);
        let head =
            history::page(db, "Coast", None, 1, false).expect("read the first tied History row");
        assert!(head.has_more);
        let first = &head.items[0];
        let rest = history::page(db, "Coast", Some(&first.token), 1, false)
            .expect("resume paging at the saved visit cursor");
        assert!(!rest.has_more);
        assert_eq!(rest.items.len(), 1);
        assert_ne!(rest.items[0].source_id, first.source_id);
        assert_ne!(rest.items[0].token, first.token);
        assert_eq!(first.source_id, other);
        history::remove(db, &first.token, true)
            .expect("remove only the saved visit at the tied timestamp");
        assert_eq!(
            shelf::page(db, "universal", "", None, 1)
                .expect("read the saved position after removing its visit")
                .items[0]
                .progress,
            Some(0.3125)
        );
        let mut library = SqliteLibrary::open(db)
            .expect("reopen the profile with only the unsaved visit visible");
        let preview = library
            .preview_activity_clear(true)
            .expect("preview clearing the remaining unsaved visit");
        assert_eq!(preview.count, 1);
        library
            .clear_activity_reviewed(&preview)
            .expect("clear the reviewed unsaved visit");
        assert!(
            history::page(db, "", None, 1, true)
                .expect("query the latest visit after the reviewed clear")
                .items
                .is_empty()
        );
    });
}

#[test]
fn restored_link_keeps_the_local_visit_until_a_matching_linked_checkpoint_commits() {
    with_profile(|db| {
        let mut library = SqliteLibrary::open(db).expect("open the local reader profile");
        let conn = library.connection();
        let original = record(conn, 0, 0, &leaf());
        let work = linked_digest(SOURCE, WORK);
        // Portable restore inserts text and links directly. It never goes
        // through the reader's explicit add_if_absent/adopt_link action.
        conn.execute(
            "INSERT INTO books(id,digest,title,author,chapter_count) VALUES(42,?1,'Imported','',1)",
            params![&work[..]],
        )
        .expect("restore the linked book");
        conn.execute_batch(
            "INSERT INTO chapters(book_id,ordinal,title,body,available)
                VALUES(42,0,'Second','offline text',1);",
        )
        .expect("restore the offline chapter");
        conn.execute(
            crate::data::linked::INSERT_LINK,
            params![42, SOURCE, WORK, ""],
        )
        .expect("restore the work mapping");
        conn.execute(
            crate::data::linked::INSERT_CHAPTER_LINK,
            params![42, 0, CHAPTER, None::<i64>],
        )
        .expect("restore the exact chapter mapping");
        let plan = IllustratedPlan {
            chapter: IllustratedChapter {
                key: leaf().chapter_key,
                title: "Second".into(),
                direction: Some("vertical".into()),
            },
            pages: vec![IllustratedPage {
                id: "reviewed".into(),
                key: leaf().page_key,
                width: 300,
                height: 720,
                alt: None,
                before_text: None,
                after_text: None,
            }],
            origins: vec!["https://works.example.org".into()],
            download: None,
            text_omitted: None,
        };
        let unchanged = conn.total_changes();
        assert_eq!(
            illustrated(conn, SOURCE, WORK).expect("read the local checkpoint after restore"),
            Some(original.clone())
        );
        let mut linked = progress::positions_in(&progress::LINKED, conn, 42, &work)
            .expect("read the restored ledger");
        assert!(linked.resume.is_none());
        let mut wrong = plan.clone();
        wrong.chapter.key = "c".repeat(64);
        assert!(
            review_link(conn, SOURCE, WORK, CHAPTER, &wrong, &mut linked)
                .expect("ignore a different semantic chapter")
                .is_none()
        );
        wrong = plan.clone();
        wrong.pages[0].key = "d".repeat(64);
        assert!(
            review_link(conn, SOURCE, WORK, CHAPTER, &wrong, &mut linked)
                .expect("ignore a removed page")
                .is_none()
        );
        assert!(
            review_link(
                conn,
                SOURCE,
                WORK,
                "https://works.example.org/different",
                &plan,
                &mut linked
            )
            .expect("reject an unrelated chapter URL")
            .is_none()
        );
        assert!(linked.resume.is_none());
        let prior = review_link(conn, SOURCE, WORK, CHAPTER, &plan, &mut linked)
            .expect("review the exact restored chapter")
            .expect("match the local visit");
        assert_eq!((linked.book_id, linked.revision), (42, 0));
        assert_eq!(linked.resume, Some(leaf()));
        assert_eq!(conn.total_changes(), unchanged);
        let moved = IllustratedPosition {
            offset: 750_000,
            ..leaf()
        };
        let next = record(conn, original.book_id, original.revision, &moved);
        {
            let tx = conn.transaction().expect("start a stale linked save");
            assert_eq!(
                prior
                    .retire(&tx, &work, &plan.chapter.key)
                    .expect_err("protect a visit advanced by a second reader"),
                STALE
            );
        }
        assert_eq!(
            illustrated(conn, SOURCE, WORK).expect("keep the newer visit"),
            Some(next)
        );
        let review = review_link(conn, SOURCE, WORK, CHAPTER, &plan, &mut linked)
            .expect("review the updated visit")
            .expect("match the new checkpoint");
        assert_eq!(linked.resume.as_ref(), Some(&moved));
        {
            let tx = conn.transaction().expect("start a cancelled linked save");
            review
                .retire(&tx, &work, &plan.chapter.key)
                .expect("stage retirement");
            tx.rollback()
                .expect("roll back both owners on cancellation");
        }
        // The approved plan moved the same page key to ordinal zero.
        let displayed = IllustratedPosition { page: 0, ..moved };
        let tx = conn.transaction().expect("start an approved linked save");
        assert_eq!(
            progress::restore_positions(
                &progress::LINKED,
                &tx,
                Some(42),
                &work,
                std::slice::from_ref(&displayed),
                true
            )
            .expect("write the actual linked position"),
            (true, 0)
        );
        crate::data::sqlite::write_illustrated_position(&tx, 42, 0, 0.75)
            .expect("record the linked chapter visit");
        review
            .retire(&tx, &work, &plan.chapter.key)
            .expect("retire only the reviewed local visit");
        tx.commit().expect("commit the linked save");
        assert_eq!(
            progress::positions_in(&progress::LINKED, conn, 42, &work)
                .expect("read the confirmed linked position")
                .resume,
            Some(displayed)
        );
        assert_eq!(
            reading(conn, frame(0, 0, &leaf()))
                .expect_err("reject a delayed first frame after linked save"),
            STALE
        );
        assert!(
            illustrated(conn, SOURCE, WORK)
                .expect("prevent a second unsaved owner")
                .is_none()
        );
        let text: String = conn
            .query_row(
                "SELECT body FROM chapters WHERE book_id=42 AND ordinal=0",
                [],
                |r| r.get(0),
            )
            .expect("retrieve the imported offline chapter");
        assert_eq!(text, "offline text");
        assert_eq!(
            library.page(true, 0, 8).expect("list linked history").len(),
            1
        );
        assert!(
            history::page(db, "", None, 8, false)
                .expect("check for duplicate unsaved History")
                .items
                .is_empty()
        );
    });
}

#[test]
fn explicit_link_adopts_only_the_exact_remote_chapter_without_changing_visit_time() {
    for cleared in [false, true] {
        with_profile(|db| {
            let mut library =
                SqliteLibrary::open(db).expect("open the profile for explicit chapter linking");
            record(library.connection(), 0, 0, &leaf());
            library
                .connection()
                .execute("UPDATE media_visits SET updated_ms=13000", [])
                .expect("pin the original illustrated visit timestamp");
            if cleared {
                library
                    .clear_history(None)
                    .expect("clear History before linking the work");
            }
            let mut details = LinkedDetails {
                source_id: "example.other".into(),
                book_url: WORK.into(),
                title: NAME.into(),
                author: String::new(),
                synopsis: String::new(),
                genres: None,
                publication_status: None,
                chapters: ["https://works.example.org/c1", CHAPTER]
                    .into_iter()
                    .map(|url| LinkedChapter {
                        title: "Same label".into(),
                        url: url.into(),
                        uploaded_at_ms: None,
                    })
                    .collect(),
            };
            let other = library
                .add_if_absent(&details)
                .expect("link the same locator under a different source")
                .expect("create a separate book for the other source");
            assert_eq!(other.chapter, 0);
            details.source_id = SOURCE.into();
            let book = library
                .add_if_absent(&details)
                .expect("link the exact source and work")
                .expect("create the book that adopts the unsaved position");
            assert_eq!(book.chapter, 1);
            assert!(
                library
                    .add_if_absent(&details)
                    .expect("retry linking the same reviewed work")
                    .is_none()
            );
            let state = progress::positions_in(
                &progress::LINKED,
                library.connection(),
                book.id,
                &linked_digest(SOURCE, WORK),
            )
            .expect("read the linked chapter position after transfer");
            assert_eq!(state.resume, Some(leaf()));
            let rows = library
                .page(true, 0, 10)
                .expect("list chapter History after explicit linking");
            if cleared {
                assert!(rows.is_empty());
            } else {
                assert_eq!(rows.len(), 1);
                assert_eq!(
                    (rows[0].book_id, rows[0].index, rows[0].time),
                    (book.id, 1, 13.0)
                );
            }
            assert!(
                history::page(db, "", None, 8, false)
                    .expect("list remaining media visits after chapter transfer")
                    .items
                    .is_empty()
            );
        });
    }
}

#[test]
fn explicit_media_save_transfers_exact_visits_once_and_clear_keeps_the_positions() {
    with_profile(|db| {
        let mut library =
            SqliteLibrary::open(db).expect("open the profile for explicit media saves");
        let conn = library.connection();
        let video = "https://works.example.org/series";
        let episode = "e".repeat(64);
        let part = "c".repeat(64);
        conn.execute(
            "INSERT INTO media_positions VALUES(?1,1,8000,2000)",
            [&episode],
        )
        .expect("seed the exact episode playback position");
        for _ in 0..2 {
            playback(
                conn,
                SOURCE,
                video,
                NAME,
                "series",
                (&episode, &part),
                ("Opening", None),
            )
            .expect("record or refresh the episode visit");
        }
        let pending = record(conn, 0, 0, &leaf());
        conn.execute("UPDATE media_visits SET updated_ms=17000", [])
            .expect("pin both visit times before saving");
        let preview = history::page(db, "", None, 8, false)
            .expect("list unsaved visits before shelf transfer");
        assert_eq!(preview.items.len(), 2);
        let first =
            insert_in(conn, SOURCE, video, NAME, "series").expect("save the series to the shelf");
        assert_eq!(
            adopt_media(conn, first, SOURCE, video).expect("adopt the existing episode checkpoint"),
            Some(0)
        );
        let second = insert_in(conn, SOURCE, WORK, NAME, "manhwa")
            .expect("save the illustrated work to the shelf");
        assert_eq!(
            adopt_media(conn, second, SOURCE, WORK)
                .expect("adopt the existing illustrated checkpoint"),
            Some(1)
        );
        assert_eq!(
            adopt_media(conn, second, SOURCE, WORK).expect("retry adoption after explicit save"),
            None
        );
        assert_eq!(
            reading(conn, frame(pending.book_id, pending.revision, &leaf()))
                .expect_err("refuse a late unsaved checkpoint after shelf transfer"),
            STALE
        );
        assert!(
            illustrated(conn, SOURCE, WORK)
                .expect("look for an unsaved owner after shelf transfer")
                .is_none()
        );
        let rows: u32 = conn
            .query_row(
                "SELECT count(*) FROM saved_media_activity WHERE updated_ms=17000",
                [],
                |row| row.get(0),
            )
            .expect("count transferred visits with their original timestamp");
        assert_eq!(rows, 2);
        let saved_part: String = conn
            .query_row(
                "SELECT part_digest FROM saved_media_activity WHERE book_id=?1",
                [first],
                |row| row.get(0),
            )
            .expect("read the original catalog identity after adopting a preview");
        assert_eq!(saved_part, part);
        drop(library);
        evict_path(db);
        for old in preview.items {
            assert!(history::remove(db, &old.token, true).is_err());
        }
        let saved = history::page(db, "", None, 8, false)
            .expect("reload saved History after transferring both visits");
        assert_eq!(saved.items.len(), 2);
        assert_eq!(saved.items[0].progress, Some(0.3125));
        assert_eq!(saved.items[1].progress, Some(0.25));
        let mut library =
            SqliteLibrary::open(db).expect("reopen the profile before clearing saved visits");
        library
            .clear_history(None)
            .expect("clear saved media History");
        assert!(
            history::page(db, "", None, 8, false)
                .expect("list History after clearing saved visits")
                .items
                .is_empty()
        );
        let shelf = shelf::page(db, "universal", "", None, 8)
            .expect("read shelf positions after clearing History");
        assert_eq!(shelf.items[0].progress, Some(0.3125));
        assert_eq!(shelf.items[1].progress, Some(0.25));
    });
}

#[test]
fn visit_locator_never_accepts_unrelated_hosts_queries_or_signed_page_links() {
    assert!(public_chapter(WORK, CHAPTER));
    assert!(public_chapter(
        "https://works.example.org/.omnira/illustrated/v1/demo",
        "https://works.example.org/.omnira/illustrated/v1/demo/1?work=demo"
    ));
    assert!(public_chapter(WORK, &format!("{CHAPTER}?work=library/one")));
    for bad in [
        "https://elsewhere.example.org/chapter",
        "https://works.example.org/chapter?work=library/two",
        "https://works.example.org/chapter?token=sample",
        "https://works.example.org/chapter#fragment",
        "https://user@works.example.org/chapter",
        "https://works.example.org/chapter%3Faccess%3Dx",
    ] {
        assert!(!public_chapter(WORK, bad));
    }
}
