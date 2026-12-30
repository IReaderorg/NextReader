use super::*;
use crate::data::{
    backup::export,
    restore::PreparedRestore,
    sqlite::{SqliteLibrary, evict_path},
};
use crate::domain::linked::{LinkedChapter, LinkedDetails, LinkedRepository};

const SOURCE: &str = "example.reader";
const OTHER: &str = "example.other";
const WORK: &str = "https://works.example.org/one";
const MOVIE: &str = "https://works.example.org/movie";
const PART: &str = "https://works.example.org/one/chapter";

fn archive(
    root: &std::path::Path,
    seed: impl FnOnce(&mut SqliteLibrary),
) -> impl Fn() -> PreparedRestore {
    let path = root.join("portable.nrb");
    let source = root.join("from.db").display().to_string();
    seed(&mut SqliteLibrary::open(&source).expect("create source library"));
    std::fs::write(&path, export(&source).expect("export library"))
        .expect("stage portable archive");
    evict_path(&source);
    move || PreparedRestore::path(&path).expect("open archive")
}

fn page(chapter: &str) -> IllustratedPosition {
    IllustratedPosition {
        chapter_key: chapter.repeat(64),
        page_key: "d".repeat(64),
        page: 1,
        offset: 500_000,
    }
}

fn visit(conn: &Connection, source: &str, chapter: &str) {
    conn.execute(
        "INSERT INTO media_visits(source_id,book_url,title,kind,search_title,updated_ms,revision,
            work_key,chapter_key,page_key,page,[offset],pages)
         VALUES(?1,?2,'Private','comic','private',2000,1,?3,?4,?5,4,125000,7)",
        params![
            source,
            WORK,
            &linked_digest(source, WORK)[..],
            chapter.repeat(64),
            "a".repeat(64)
        ],
    )
    .expect("retain a local page");
}

fn save(conn: &Connection, source: &str) {
    let id = saved::insert_in(conn, source, WORK, "Same title", "comic").expect("saved title");
    progress::restore_positions(
        &progress::MEDIA,
        conn,
        Some(id),
        &linked_digest(source, WORK),
        &[page("c")],
        true,
    )
    .expect("archive page");
}

fn checked(read: &impl Fn() -> PreparedRestore, db: &str) -> RestoreReport {
    let preview = read().preview(db).expect("review");
    let report = read()
        .confirm(db, &preview.preview_id)
        .expect("confirm")
        .apply()
        .expect("restore");
    assert_eq!(report.warnings, preview.report.warnings);
    assert_eq!(report.added, preview.report.added);
    report
}

fn notice(report: &RestoreReport, kind: RestoreNoticeKind) -> u32 {
    report
        .warnings
        .iter()
        .filter(|n| n.kind == kind)
        .map(|n| n.count)
        .sum()
}

#[test]
fn reviewed_restore_protects_exact_visits_without_promoting_them() {
    let dir = tempfile::tempdir().expect("fixture");
    let db = dir.path().join("to.db").display().to_string();
    let read = archive(dir.path(), |s| {
        save(s.connection(), SOURCE);
        save(s.connection(), OTHER);
        saved::insert_in(s.connection(), SOURCE, MOVIE, "Same title", "movie").expect("movie");
    });
    let mut local = SqliteLibrary::open(&db).expect("destination");
    let conn = local.connection();
    let before = read().preview(&db).expect("initial preview");
    visit(conn, "example.unrelated", "c");
    let approved = read()
        .confirm(&db, &before.preview_id)
        .expect("unrelated activity stays out of the plan");
    visit(conn, SOURCE, "e");
    assert_eq!(
        approved.apply().expect_err("new matching visit"),
        "restore.stale"
    );
    saved::visits::clear(conn, None).expect("remove history but retain private checkpoints");
    let preview = read().preview(&db).expect("review cleared positions");
    assert_eq!(notice(&preview.report, RestoreNoticeKind::ExistingMedia), 1);
    let episode = "f".repeat(64);
    conn.execute(
        "INSERT INTO media_positions VALUES(?1,1,1000,100)",
        [&episode],
    )
    .expect("player");
    conn.execute(
        "INSERT INTO media_visits(source_id,book_url,title,kind,search_title,updated_ms,revision,episode,part_digest)
         VALUES(?1,?2,'Private','movie','private',3000,1,?3,?3)",
        params![SOURCE, MOVIE, episode],
    ).expect("played movie");
    assert!(matches!(read().confirm(&db, &preview.preview_id), Err(ref e) if e == "restore.stale"));
    let report = checked(&read, &db);
    assert_eq!(notice(&report, RestoreNoticeKind::ExistingMedia), 2);
    assert_eq!(notice(&report, RestoreNoticeKind::SavedMedia), 1);
    assert_eq!(notice(&report, RestoreNoticeKind::IllustratedResume), 1);
    let title: String = conn
        .query_row("SELECT source_id FROM saved_media", [], |r| r.get(0))
        .expect("only distinct title");
    assert_eq!(title, OTHER);
    let local_count: u32 = conn
        .query_row(
            "SELECT count(*) FROM media_visits
             WHERE (updated_ms=0 AND page=4 AND title='') OR episode IS NOT NULL",
            [],
            |r| r.get(0),
        )
        .expect("original checkpoints");
    assert_eq!(local_count, 3);
    let repeated = checked(&read, &db);
    assert_eq!(notice(&repeated, RestoreNoticeKind::ExistingMedia), 3);
    assert_eq!(notice(&repeated, RestoreNoticeKind::SavedMedia), 0);
    drop(local);
    evict_path(&db);
}

#[test]
fn linked_collision_retains_offline_content_and_only_defers_overlapping_resume() {
    let dir = tempfile::tempdir().expect("fixture");
    let read = archive(dir.path(), |s| {
        let id = s
            .upsert(&LinkedDetails {
                source_id: SOURCE.into(),
                book_url: WORK.into(),
                title: "Linked".into(),
                author: String::new(),
                synopsis: String::new(),
                genres: None,
                publication_status: None,
                chapters: vec![LinkedChapter {
                    title: "Part".into(),
                    url: PART.into(),
                    uploaded_at_ms: None,
                }],
            })
            .expect("link")
            .id;
        s.set_download(id, PART, Some("Keep this chapter."))
            .expect("download");
        progress::restore_positions(
            &progress::LINKED,
            s.connection(),
            Some(id),
            &linked_digest(SOURCE, WORK),
            &[page("c")],
            true,
        )
        .expect("archive resume");
    });
    for (chapter, conflicts) in [("c", 1), ("e", 0)] {
        let db = dir
            .path()
            .join(format!("{chapter}.db"))
            .display()
            .to_string();
        let mut local = SqliteLibrary::open(&db).expect("destination");
        let conn = local.connection();
        visit(conn, SOURCE, chapter);
        let report = checked(&read, &db);
        assert_eq!(report.added, 1);
        assert_eq!(notice(&report, RestoreNoticeKind::ExistingMedia), conflicts);
        assert_eq!(
            notice(&report, RestoreNoticeKind::IllustratedResume),
            1 - conflicts
        );
        assert_eq!(
            conn.query_row("SELECT body FROM chapters WHERE available=1", [], |r| {
                r.get::<_, String>(0)
            })
            .expect("offline text"),
            "Keep this chapter."
        );
        assert_eq!(
            conn.query_row("SELECT page FROM media_visits", [], |r| r.get::<_, u32>(0))
                .expect("private position"),
            4
        );
        drop(local);
        evict_path(&db);
    }
}

#[test]
fn pre_visit_schema_preview_applies_after_upgrade_and_exports_no_private_visits() {
    let dir = tempfile::tempdir().expect("fixture");
    let read = archive(dir.path(), |s| {
        save(s.connection(), SOURCE);
        visit(s.connection(), OTHER, "c");
    });
    let db = dir.path().join("v55.db").display().to_string();
    SqliteLibrary::open(&db)
        .expect("create old profile")
        .connection()
        .execute_batch("DROP TABLE media_visits; PRAGMA user_version=55;")
        .expect("v55");
    evict_path(&db);
    let report = checked(&read, &db);
    assert_eq!(notice(&report, RestoreNoticeKind::SavedMedia), 1);
    let conn = Connection::open(&db).expect("reopen");
    let counts: (u32, u32, u32) = conn
        .query_row(
            "SELECT (SELECT count(*) FROM media_visits),
                    (SELECT count(*) FROM saved_media_activity),
                    (SELECT count(*) FROM media_illustrated_positions)",
            [],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .expect("read upgraded profile");
    assert_eq!(counts, (0, 0, 1));
    evict_path(&db);
}

#[test]
fn reviewed_restore_preserves_local_history_through_v56_upgrade_and_v57_replay() {
    let dir = tempfile::tempdir().expect("fixture");
    let read = archive(dir.path(), |s| {
        save(s.connection(), SOURCE);
        save(s.connection(), OTHER);
        saved::insert_in(s.connection(), SOURCE, MOVIE, "Archive", "movie").expect("archive movie");
    });
    for version in [56, 57] {
        let db = dir
            .path()
            .join(format!("v{version}.db"))
            .display()
            .to_string();
        let mut local = SqliteLibrary::open(&db).expect("local history");
        let conn = local.connection();
        visit(conn, SOURCE, "c");
        let movie = saved::insert_in(conn, SOURCE, MOVIE, "Local", "movie").expect("local movie");
        let digest = (version == 57).then(|| "b".repeat(64));
        conn.execute(
            "INSERT INTO media_positions VALUES(?1,3,8000,3400)",
            ["a".repeat(64)],
        )
        .expect("local playback");
        conn.execute(
            "INSERT INTO saved_media_activity(book_id,updated_ms,episode,part_digest)
             VALUES(?1,12000,?2,?3)",
            params![movie, "a".repeat(64), digest],
        )
        .expect("saved playback owner");
        if version == 56 {
            conn.execute_batch(
                "ALTER TABLE saved_media_activity DROP COLUMN part_digest;
                 PRAGMA user_version=56;",
            )
            .expect("recreate pre-digest schema");
        }
        drop(local);
        evict_path(&db);

        let preview = read().preview(&db).expect("review before migration");
        let earlier = read()
            .confirm(&db, &preview.preview_id)
            .expect("second approval");
        let report = checked(&read, &db);
        assert_eq!(notice(&report, RestoreNoticeKind::ExistingMedia), 2);
        assert_eq!(notice(&report, RestoreNoticeKind::SavedMedia), 1);
        assert_eq!(notice(&report, RestoreNoticeKind::IllustratedResume), 1);
        assert_eq!(
            earlier.apply().expect_err("changed owners"),
            "restore.stale"
        );
        evict_path(&db);
        let repeated = checked(&read, &db);
        assert_eq!(notice(&repeated, RestoreNoticeKind::SavedMedia), 0);
        assert_eq!(notice(&repeated, RestoreNoticeKind::IllustratedResume), 0);
        let conn = Connection::open(&db).expect("reopen after retry");
        let playback: (String, i64, i64, Option<String>) = conn
            .query_row(
                "SELECT m.title,a.updated_ms,p.position_ms,a.part_digest
                 FROM saved_media_activity a JOIN saved_media m ON m.id=a.book_id
                 JOIN media_positions p USING(episode) WHERE a.book_id=?",
                [movie],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
            )
            .expect("original playback retained");
        assert_eq!(playback, ("Local".to_owned(), 12000, 3400, digest));
        let counts: (u32, u32, u32) = conn
            .query_row(
                "SELECT (SELECT count(*) FROM media_visits WHERE page=4 AND updated_ms=2000),
                        (SELECT count(*) FROM saved_media WHERE book_url=?1 AND source_id=?2),
                        (SELECT count(*) FROM saved_media_activity)",
                params![WORK, OTHER],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .expect("only the distinct owner was imported");
        assert_eq!(counts, (1, 1, 1));
        evict_path(&db);
    }
}

#[test]
fn one_remaining_slot_never_commits_a_partial_media_restore() {
    let occupied = i64::try_from(saved::MAX_SAVED - 1).expect("SQLite row count");
    let dir = tempfile::tempdir().expect("fixture");
    let db = dir.path().join("capacity.db").display().to_string();
    let read = archive(dir.path(), |s| {
        save(s.connection(), SOURCE);
        save(s.connection(), OTHER);
    });
    let mut local = SqliteLibrary::open(&db).expect("destination");
    let conn = local.connection();
    conn.execute(
        "WITH RECURSIVE slots(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM slots WHERE n<?1)
         INSERT INTO saved_media(source_id,book_url,title,kind,search_title)
         SELECT 'example.local','https://works.example.org/'||n,'Local','comic','local' FROM slots",
        [occupied],
    )
    .expect("leave one slot");
    assert_eq!(
        read().preview(&db).expect_err("two entries cannot fit"),
        LIMIT
    );
    assert_eq!(
        read().merge(&db, true).expect_err("atomic legacy apply"),
        LIMIT
    );
    assert_eq!(
        conn.query_row(
            "SELECT (SELECT count(*) FROM saved_media)+(SELECT count(*) FROM media_illustrated_positions)",
            [],
            |r| r.get::<_, i64>(0),
        )
        .expect("neither the first title nor its page remains"),
        occupied
    );
    visit(conn, SOURCE, "c");
    let report = checked(&read, &db);
    assert_eq!(notice(&report, RestoreNoticeKind::ExistingMedia), 1);
    assert_eq!(notice(&report, RestoreNoticeKind::SavedMedia), 1);
    assert_eq!(notice(&report, RestoreNoticeKind::IllustratedResume), 1);
    assert_eq!(
        notice(&checked(&read, &db), RestoreNoticeKind::SavedMedia),
        0
    );
    drop(local);
    evict_path(&db);
}

#[test]
fn a_late_media_write_failure_is_storage_and_rolls_back_before_retry() {
    let dir = tempfile::tempdir().expect("fixture");
    let db = dir.path().join("retry.db").display().to_string();
    let read = archive(dir.path(), |s| {
        save(s.connection(), SOURCE);
        save(s.connection(), OTHER);
    });
    let mut local = SqliteLibrary::open(&db).expect("destination");
    let conn = local.connection();
    visit(conn, "example.local", "a");
    for (table, when) in [
        ("saved_media", "NEW.source_id='example.other'"),
        (
            "media_illustrated_positions",
            "(SELECT source_id FROM saved_media WHERE id=NEW.book_id)='example.other'",
        ),
    ] {
        let preview = read().preview(&db).expect("review");
        let approved = read().confirm(&db, &preview.preview_id).expect("approve");
        conn.execute_batch(&format!(
            "CREATE TRIGGER stop_write BEFORE INSERT ON {table}
             WHEN {when} BEGIN SELECT RAISE(ABORT,'storage unavailable'); END;"
        ))
        .expect("inject a late write failure");
        let error = approved
            .apply()
            .expect_err("second owner cannot be written");
        assert_eq!(
            crate::data::restore::checked_error(error),
            "profile.storage"
        );
        let counts: (u32, u32, u32) = conn
            .query_row(
                "SELECT (SELECT count(*) FROM saved_media),
                        (SELECT count(*) FROM media_illustrated_positions),
                        (SELECT count(*) FROM media_visits WHERE page=4)",
                [],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .expect("inspect rollback");
        assert_eq!(counts, (0, 0, 1));
        conn.execute_batch("DROP TRIGGER stop_write")
            .expect("release storage");
    }
    assert_eq!(
        notice(&checked(&read, &db), RestoreNoticeKind::SavedMedia),
        2
    );
    assert_eq!(
        notice(&checked(&read, &db), RestoreNoticeKind::SavedMedia),
        0
    );
    drop(local);
    evict_path(&db);
}
