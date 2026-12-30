use super::*;
use std::fs;

#[test]
fn an_arrival_after_initialization_begins_is_never_replaced() {
    for suffix in ["", "-journal", "-wal", "-shm"] {
        let dir = tempfile::tempdir().expect("folder");
        let path = dir.path().join("library.sqlite3");
        let other = dir.path().join(format!("library.sqlite3{suffix}"));
        let published = publish(&path, |conn| {
            conn.execute_batch(
                "PRAGMA journal_mode=WAL;CREATE TABLE draft(id);INSERT INTO draft VALUES(1);",
            )
            .map_err(db_error)?;
            fs::write(&other, b"another writer").expect("arrival");
            Ok(())
        });
        if suffix.is_empty() {
            assert!(!published.expect("other publication won"));
        } else {
            assert_eq!(published.expect_err("recovery required"), "profile.damaged");
            assert!(!path.exists());
        }
        assert_eq!(fs::read(other).expect("saved"), b"another writer");
        assert_eq!(dir.path().read_dir().expect("folder").count(), 1);
    }
}

#[test]
fn interrupted_wal_initialization_leaves_no_database_or_staging_files() {
    let dir = tempfile::tempdir().expect("folder");
    let path = dir.path().join("library.sqlite3");
    let result = publish(&path, |conn| {
        conn.execute_batch("PRAGMA journal_mode=WAL;CREATE TABLE synthetic(id);")
            .map_err(db_error)?;
        Err("interrupted".to_owned())
    });
    assert_eq!(result.expect_err("interrupted"), "interrupted");
    assert_eq!(dir.path().read_dir().expect("folder").count(), 0);
    assert!(publish(&path,|conn| {
        conn.execute_batch("PRAGMA journal_mode=WAL;CREATE TABLE recovered(id);INSERT INTO recovered VALUES(99);").map_err(db_error)
    }).expect("retry"));
    assert_eq!(dir.path().read_dir().expect("folder").count(), 1);
    assert_eq!(
        existing(&path)
            .expect("cold")
            .query_row("SELECT id FROM recovered", [], |row| row.get::<_, u32>(0))
            .expect("retained"),
        99
    );
}

// Exercise SQLITE_FULL without filling a filesystem or changing any other
// connection's budget. A trigger's RAISE(ABORT) has different rollback rules.
fn restrict_growth(conn: &Connection) {
    let pages: u32 = conn
        .query_row("PRAGMA page_count", [], |row| row.get(0))
        .expect("pages");
    let limit: u32 = conn
        .query_row(&format!("PRAGMA max_page_count={}", pages + 1), [], |row| {
            row.get(0)
        })
        .expect("private page budget");
    assert_eq!(limit, pages + 1);
    let error = conn
        .execute("UPDATE chapters SET body=zeroblob(524288)", [])
        .expect_err("insufficient growth budget");
    assert_eq!(
        error.sqlite_error_code(),
        Some(rusqlite::ErrorCode::DiskFull)
    );
    assert!(conn.is_autocommit());
}

#[test]
fn disk_full_during_upgrade_or_import_preserves_offline_edits_and_retries_once() {
    use crate::data::sqlite::{SCHEMA_VERSION, evict_path};
    use crate::domain::{Chapter, LibraryRepository, Manuscript, import_book};

    let dir = tempfile::tempdir().expect("private folder");
    let db = dir.path().join("library.sqlite3").display().to_string();
    {
        let mut conn = Connection::open(&db).expect("old library");
        conn.execute_batch("PRAGMA journal_mode=WAL").expect("wal");
        conn.execute_batch(include_str!("../../library.sql"))
            .expect("initial schema");
        conn.execute_batch(
            "INSERT INTO books(id,digest,title,author,chapter_count,progress)
             VALUES(7,zeroblob(32),'Voyage','Writer',1,0.25);
             INSERT INTO chapters(book_id,ordinal,title,body,bookmarked)
             VALUES(7,0,'Arrival','A sail.',1);",
        )
        .expect("old reading progress");
        restrict_growth(&conn);
        for _ in 0..2 {
            assert!(SqliteLibrary::configure(&mut conn, &db, false).is_err());
            assert!(conn.is_autocommit());
            let version: u32 = conn
                .query_row("PRAGMA user_version", [], |row| row.get(0))
                .expect("unchanged version");
            assert_eq!(version, 1);
            let added: u32 = conn
                .query_row(
                    "SELECT count(*) FROM pragma_table_info('chapters')
                     WHERE name IN ('available','was_read')",
                    [],
                    |row| row.get(0),
                )
                .expect("no partial migration");
            assert_eq!(added, 0);
        }
    }

    let manuscript = || Manuscript {
        title: "Light".into(),
        author: "Writer".into(),
        chapters: vec![
            Chapter {
                title: "First".into(),
                text: "At sunrise.".into(),
            },
            Chapter {
                title: "Next".into(),
                text: "x".repeat(512 * 1024),
            },
        ],
        cover: None,
    };
    {
        let mut lib = SqliteLibrary::open(&db).expect("retry upgrade");
        let version: u32 = lib
            .connection()
            .query_row("PRAGMA user_version", [], |row| row.get(0))
            .expect("upgraded");
        assert_eq!(version, SCHEMA_VERSION);
        restrict_growth(lib.connection());
        for _ in 0..2 {
            assert!(import_book(&mut lib, manuscript()).is_err());
            assert!(lib.connection().is_autocommit());
            let books = lib.list().expect("readable shelf");
            assert_eq!(books.len(), 1);
            assert_eq!((books[0].id, books[0].progress), (7, 0.25));
            assert!(lib.contents(7).expect("bookmark")[0].bookmarked);
            assert_eq!(lib.chapter(7, 0).expect("offline").text, "A sail.");
        }
    }
    evict_path(&db);
    {
        let mut lib = SqliteLibrary::open(&db).expect("reopen");
        let saved = import_book(&mut lib, manuscript()).expect("retry");
        let again = import_book(&mut lib, manuscript()).expect("repeat");
        assert_eq!(saved.id, again.id);
        assert_eq!(lib.list().expect("complete shelf").len(), 2);
        assert_eq!(
            lib.chapter(saved.id, 1).expect("body").text.len(),
            512 * 1024
        );
        let integrity: String = lib
            .connection()
            .query_row("PRAGMA integrity_check", [], |row| row.get(0))
            .expect("integrity");
        assert_eq!(integrity, "ok");
    }
    evict_path(&db);
}

fn remove_v55_and_later(conn: &Connection) {
    conn.execute_batch(
        "DROP TABLE media_visits;
         DROP TABLE saved_media_artwork;
         DROP TRIGGER saved_media_forget_reading;
         DROP INDEX saved_media_current_page;
         DROP INDEX saved_media_recent;
         DROP INDEX saved_media_episode;
         DROP TABLE saved_media_activity;",
    )
    .expect("remove visit and shelf schemas");
}

#[test]
fn v55_upgrade_preserves_anonymous_progress_without_inventing_a_visit() {
    use crate::data::sqlite::{evict_path, schema_version};
    let dir = tempfile::tempdir().expect("temporary v55 profile");
    let db = dir.path().join("library.sqlite3").display().to_string();
    {
        let mut conn = Connection::open(&db).expect("create profile");
        SqliteLibrary::configure(&mut conn, &db, true).expect("build current schema");
        conn.execute_batch(
            "ALTER TABLE saved_media_activity DROP COLUMN part_digest;
             DROP TABLE media_visits; PRAGMA user_version=55;",
        )
        .expect("reconstruct a v55 profile");
        conn.execute(
            "INSERT INTO media_positions VALUES(?1,3,8000,2000)",
            ["a".repeat(64)],
        )
        .expect("store anonymous video progress");
    }
    for _ in 0..2 {
        let mut library = SqliteLibrary::open(&db).expect("open upgraded profile");
        let conn = library.connection();
        assert_eq!(schema_version(conn, false), Ok(57));
        let result: (u32, u32, u32) = conn
            .query_row(
                "SELECT revision,position_ms,(SELECT count(*) FROM media_visits) FROM media_positions",
                [],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
            .expect("read preserved progress and visit count");
        assert_eq!(result, (3, 2000, 0));
        drop(library);
        evict_path(&db);
    }
}

#[test]
fn v56_keeps_the_saved_position_without_guessing_an_episode() {
    use crate::data::sqlite::{evict_path, schema_version};
    let dir = tempfile::tempdir().expect("temporary v56 profile");
    let db = dir.path().join("library.sqlite3").display().to_string();
    {
        let mut conn = Connection::open(&db).expect("create profile");
        SqliteLibrary::configure(&mut conn, &db, true).expect("build current schema");
        conn.execute_batch(
            "ALTER TABLE saved_media_activity DROP COLUMN part_digest;
             INSERT INTO saved_media(id,source_id,book_url,title,kind,search_title)
             VALUES (1,'test.series','https://works.example.org/show','Show','series','show');
             INSERT INTO media_positions VALUES (hex(zeroblob(32)),2,8000,3400);
             INSERT INTO saved_media_activity(book_id,updated_ms,episode,position_title)
             VALUES (1,12000,hex(zeroblob(32)),'Episode 1');
             PRAGMA user_version=56;",
        )
        .expect("reconstruct a saved v56 episode");
    }
    for _ in 0..2 {
        let mut library = SqliteLibrary::open(&db).expect("open upgraded profile");
        let conn = library.connection();
        assert_eq!(schema_version(conn, false), Ok(57));
        let result: (u32, u32, Option<String>) = conn
            .query_row(
                "SELECT updated_ms,position_ms,part_digest FROM saved_media_activity
                 JOIN media_positions USING(episode) WHERE book_id=1",
                [],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
            .expect("read the same episode checkpoint after upgrade");
        assert_eq!(result, (12000, 3400, None));
        drop(library);
        evict_path(&db);
    }
}

fn v55_shelf_objects(conn: &Connection) -> u32 {
    conn.query_row(
        "SELECT count(*) FROM sqlite_schema WHERE name IN
         ('saved_media_activity','saved_media_episode','saved_media_recent',
          'saved_media_current_page','saved_media_forget_reading','saved_media_artwork')",
        [],
        |row| row.get(0),
    )
    .expect("v55 shelf objects")
}

#[test]
fn populated_v50_rolls_back_disk_full_and_keeps_visits_and_sync_on_reopen() {
    use crate::data::{
        restore::{LEGACY_SCHEMA, legacy_digest},
        sqlite::{SCHEMA_VERSION, evict_path, schema_version},
    };
    use crate::domain::{LibraryRepository, activity::recent_chapters};

    let dir = tempfile::tempdir().expect("private folder");
    let db = dir.path().join("library.sqlite3").display().to_string();
    let additions = |conn: &Connection| {
        conn.query_row(
            "SELECT (SELECT count(*) FROM sqlite_schema WHERE name IN
              ('dismissed_updates','chapter_additions_by_book',
               'personal_bookmark_base','personal_bookmark_reset'))
             + (SELECT count(*) FROM pragma_table_info('chapters') WHERE name='imported_upload_ms')
             + (SELECT count(*) FROM pragma_table_info('legacy_books') WHERE name='legacy_genres')",
            [],
            |r| r.get::<_, u32>(0),
        )
        .expect("post-50 objects")
    };
    {
        let mut conn = Connection::open(&db).expect("profile");
        SqliteLibrary::configure(&mut conn, &db, true).expect("build schema");
        assert_eq!(schema_version(&conn, false), Ok(57), "update v50 fixture");
        conn.execute_batch(LEGACY_SCHEMA).expect("legacy owner");
        // Undo all later migrations before writing any user rows. VACUUM
        // removes freed pages so the existing disk-full budget is effective.
        remove_v55_and_later(&conn);
        conn.execute_batch(
            "DROP TRIGGER personal_bookmark_reset;
             DROP TABLE personal_bookmark_base;
             ALTER TABLE legacy_books DROP COLUMN legacy_genres;
             ALTER TABLE chapters DROP COLUMN imported_upload_ms;
             DROP INDEX chapter_additions_by_book;
             DROP TABLE dismissed_updates;
             PRAGMA user_version=50;",
        )
        .expect("v50 schema");
        conn.execute(
            "INSERT INTO books(id,digest,title,author,chapter_count,chapter,progress,last_read)
             VALUES(7,?1,'Voyage','Writer',2,1,0.25,300)",
            [&legacy_digest(42, "/voyage")[..]],
        )
        .expect("book");
        conn.execute_batch(
            "INSERT INTO chapters(book_id,ordinal,title,body,bookmarked,available,
                                  was_read,added_at,visited_at)
             VALUES(7,0,'Arrival','A sail.',1,1,1,100.5,200.5),(7,1,'Storm','',0,0,0,101,300);
             INSERT INTO legacy_books(source_id,book_key,book_id,title,author,
                                      description,cover_url,category_names)
             VALUES(42,'/voyage',7,'Voyage','Writer','','','[]');
             INSERT INTO legacy_chapters(book_id,ordinal,chapter_key,source_order,chapter_number,
                                         last_page_read,last_read_ms,progress)
             VALUES(7,0,'/first',0,1,8,200500,1),(7,1,'/next',1,2,2,300000,0.25);
             UPDATE personal_sync SET revision=7,provider='drive',drive_scope=zeroblob(32),
                watch=1,dirty=0,last_sync=300000,applied=3 WHERE singleton=1;
             VACUUM;",
        )
        .expect("populated v50");
        assert_eq!(additions(&conn), 0);
        assert_eq!(v55_shelf_objects(&conn), 0);
        restrict_growth(&conn);
        assert!(SqliteLibrary::configure(&mut conn, &db, false).is_err());
        assert!(conn.is_autocommit());
        assert_eq!(schema_version(&conn, false), Ok(50));
        assert_eq!(additions(&conn), 0);
        assert_eq!(v55_shelf_objects(&conn), 0);
    }

    for _ in 0..2 {
        let mut lib = SqliteLibrary::open(&db).expect("retry upgrade and cold reopen");
        let history = recent_chapters(&mut lib, true, 0, 2).expect("visits");
        assert_eq!(history.len(), 2);
        assert_eq!((history[0].index, history[0].time), (1, 300.0));
        assert_eq!((history[1].index, history[1].time), (0, 200.5));
        assert_eq!(lib.chapter(7, 0).expect("offline").text, "A sail.");
        let rows = lib.contents(7).expect("chapter state");
        assert_eq!(rows.len(), 2);
        assert!(rows[0].bookmarked && rows[0].was_read && !rows[1].available);
        assert_eq!(rows[0].added_at, Some(100.5));
        assert!(rows.iter().all(|row| row.uploaded_at_ms.is_none()));
        let conn = lib.connection();
        assert_eq!(schema_version(conn, false), Ok(SCHEMA_VERSION));
        assert_eq!(additions(conn), 6);
        assert_eq!(v55_shelf_objects(conn), 6);
        let retained: bool = conn
            .query_row(
                "SELECT b.chapter=1 AND b.progress=0.25 AND l.legacy_genres IS NULL
                    AND c.chapter_key='/next' AND c.last_read_ms=300000 AND c.last_page_read=2
                    AND s.revision=7 AND s.provider='drive' AND s.drive_scope=zeroblob(32)
                    AND s.watch=1 AND s.dirty=0 AND s.last_sync=300000 AND s.applied=3
                    AND NOT EXISTS(SELECT 1 FROM personal_bookmark_base)
                    AND NOT EXISTS(SELECT 1 FROM pragma_foreign_key_check)
                 FROM books b JOIN legacy_books l ON l.book_id=b.id
                 JOIN legacy_chapters c ON c.book_id=b.id AND c.ordinal=b.chapter
                 CROSS JOIN personal_sync s WHERE b.id=7 AND s.singleton=1",
                [],
                |row| row.get(0),
            )
            .expect("progress and personal sync");
        assert!(retained);
        drop(lib);
        evict_path(&db);
    }
}

#[test]
fn v53_busy_commit_preserves_both_books_marks_and_progress_on_retry() {
    use crate::data::sqlite::{evict_path, schema_version};

    let dir = tempfile::tempdir().expect("private folder");
    let db = dir.path().join("library.sqlite3").display().to_string();
    // Both books mark ordinal zero. Only the second also marks ordinal one.
    let books = [(7_u8, 0_u32, 0.25, false), (8, 1, 0.75, true)];
    let check = |conn: &Connection, version| {
        assert_eq!(schema_version(conn, false), Ok(version));
        let objects: u32 = conn
            .query_row(
                "SELECT count(*) FROM sqlite_schema
                 WHERE name IN ('personal_bookmark_base','personal_bookmark_reset')",
                [],
                |row| row.get(0),
            )
            .expect("bookmark schema");
        assert_eq!(objects, if version == 53 { 0 } else { 2 });
        assert_eq!(v55_shelf_objects(conn), if version == 53 { 0 } else { 6 });
        for (id, chapter, progress, second) in books {
            let saved: (u32, f64, bool, bool) = conn
                .query_row(
                    "SELECT b.chapter,b.progress,a.bookmarked,z.bookmarked FROM books b
                     JOIN chapters a ON a.book_id=b.id AND a.ordinal=0
                     JOIN chapters z ON z.book_id=b.id AND z.ordinal=1 WHERE b.id=?1",
                    [id],
                    |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
                )
                .expect("book and both chapters");
            assert_eq!(saved, (chapter, progress, true, second));
        }
    };
    {
        let mut conn = Connection::open(&db).expect("profile");
        SqliteLibrary::configure(&mut conn, &db, true).expect("build schema");
        assert_eq!(schema_version(&conn, false), Ok(57), "update v53 fixture");
        let journal: String = conn
            .query_row("PRAGMA journal_mode=DELETE", [], |row| row.get(0))
            .expect("rollback journal");
        assert_eq!(journal, "delete");
        remove_v55_and_later(&conn);
        conn.execute_batch(
            "DROP TRIGGER personal_bookmark_reset;
             DROP TABLE personal_bookmark_base;
             PRAGMA user_version=53;
             PRAGMA cache_spill=OFF;",
        )
        .expect("v53 schema");
        for (id, chapter, progress, second) in books {
            conn.execute(
                "INSERT INTO books(id,digest,title,author,chapter_count,chapter,progress)
                 VALUES(?1,?2,'Voyage','Writer',2,?3,?4)",
                rusqlite::params![id, &[id; 32][..], chapter, progress],
            )
            .expect("book");
            conn.execute(
                "INSERT INTO chapters(book_id,ordinal,title,body,available,bookmarked)
                 VALUES(?1,0,'Arrival','A sail.',1,1),(?1,1,'Storm','Rain.',1,?2)",
                rusqlite::params![id, second],
            )
            .expect("bookmarks");
        }

        // A shared read lock permits BEGIN IMMEDIATE. With no dirty-page
        // spill, only COMMIT needs an exclusive lock. Keep the reader open.
        let mut reader = Connection::open(&db).expect("reader");
        let snapshot = reader.transaction().expect("read transaction");
        check(&snapshot, 53);
        let error = SqliteLibrary::configure(&mut conn, &db, false).expect_err("busy commit");
        assert!(error.contains("database is locked"));
        assert!(conn.is_autocommit());
        snapshot.rollback().expect("release reader");
    }
    check(
        &existing(Path::new(&db)).expect("reopen after rollback"),
        53,
    );

    for _ in 0..2 {
        let mut lib = SqliteLibrary::open(&db).expect("retry upgrade and cold reopen");
        check(lib.connection(), 57);
        drop(lib);
        evict_path(&db);
    }
}

fn retained_upgrade_profile() -> Connection {
    let mut conn = Connection::open_in_memory().expect("private profile");
    SqliteLibrary::configure(&mut conn, ":memory:", true).expect("current schema");
    conn.execute_batch(
        "INSERT INTO books(id,digest,title,author,chapter_count)
         VALUES(7,zeroblob(32),'Voyage','Writer',1);
         INSERT INTO chapters(book_id,ordinal,title,body,bookmarked,added_at)
         VALUES(7,0,'Arrival','A sail.',1,100.5);
         INSERT INTO dismissed_updates VALUES(7,0,100.5);
         INSERT INTO personal_bookmark_base VALUES(1,zeroblob(32),zeroblob(32),1);
         PRAGMA user_version=50;",
    )
    .expect("recovery copy retaining later objects");
    conn
}

#[test]
fn retained_update_and_bookmark_objects_keep_rows_and_reset_behavior() {
    use crate::data::sqlite::{SCHEMA_VERSION, schema_version};

    for renamed in [false, true] {
        let mut conn = retained_upgrade_profile();
        if renamed {
            conn.execute_batch(
                "ALTER TABLE chapters RENAME TO chapters_held;
                 ALTER TABLE chapters_held RENAME TO chapters;",
            )
            .expect("recovered chapter table");
        }
        SqliteLibrary::configure(&mut conn, ":memory:", false).expect("compatible upgrade");
        assert_eq!(schema_version(&conn, false), Ok(SCHEMA_VERSION));
        let retained: bool = conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM dismissed_updates
                    WHERE book_id=7 AND ordinal=0 AND added_at=100.5)
                 AND EXISTS(SELECT 1 FROM personal_bookmark_base
                    WHERE singleton=1 AND marks=zeroblob(32) AND conflicts=1)",
                [],
                |row| row.get(0),
            )
            .expect("retained rows");
        assert!(retained);
        conn.execute(
            "UPDATE personal_sync SET provider='drive' WHERE singleton=1",
            [],
        )
        .expect("change provider");
        assert_eq!(
            conn.query_row("SELECT count(*) FROM personal_bookmark_base", [], |row| {
                row.get::<_, u32>(0)
            })
            .expect("reset"),
            0
        );
    }
}

#[test]
fn conflicting_update_and_bookmark_objects_roll_back_the_upgrade() {
    use crate::data::sqlite::schema_version;

    let generation = |conn: &Connection| {
        conn.query_row("PRAGMA schema_version", [], |row| row.get::<_, u32>(0))
            .expect("schema generation")
    };
    for conflict in [
        "ALTER TABLE saved_media_activity DROP COLUMN part_digest;
         ALTER TABLE saved_media_activity ADD COLUMN part_digest BLOB;",
        "DROP INDEX saved_media_episode;",
        "CREATE TABLE dismissed_updates(book_id INTEGER,ordinal INTEGER,added_at REAL);",
        "DROP INDEX chapter_additions_by_book;
         CREATE TABLE older_chapters(book_id INTEGER,added_at REAL);
         CREATE INDEX chapter_additions_by_book ON older_chapters(book_id,added_at DESC);",
        "DROP TABLE personal_bookmark_base;
         CREATE TABLE personal_bookmark_base(singleton INTEGER PRIMARY KEY,scope BLOB,marks BLOB);",
        "DROP TRIGGER personal_bookmark_reset;
         CREATE TRIGGER personal_bookmark_reset AFTER UPDATE ON personal_sync BEGIN SELECT 1; END;",
    ] {
        let mut conn = retained_upgrade_profile();
        // Later conflicts must roll back even the newly installed v51 table.
        conn.execute_batch("DROP TABLE dismissed_updates;")
            .expect("remove v51");
        conn.execute_batch(conflict).expect("conflicting object");
        let before = generation(&conn);
        assert!(
            SqliteLibrary::configure(&mut conn, ":memory:", false).is_err(),
            "{conflict}"
        );
        assert!(conn.is_autocommit());
        assert_eq!(schema_version(&conn, false), Ok(50));
        assert_eq!(generation(&conn), before);
        let preserved: bool = conn
            .query_row(
                "SELECT bookmarked AND body='A sail.' FROM chapters WHERE book_id=7 AND ordinal=0",
                [],
                |row| row.get(0),
            )
            .expect("chapter");
        assert!(preserved);
    }
}

#[test]
fn a_racing_alias_cannot_be_initialized_or_followed() {
    let dir = tempfile::tempdir().expect("folder");
    let path = dir.path().join("library.sqlite3");
    let other = dir.path().join("unrelated");
    fs::write(&other, b"retained").expect("unrelated");
    assert_eq!(
        publish(&path, |conn| {
            conn.execute_batch("CREATE TABLE draft(id)")
                .map_err(db_error)?;
            fs::hard_link(&other, &path).expect("alias");
            Ok(())
        })
        .expect_err("unsafe"),
        "profile.unsafe"
    );
    assert_eq!(fs::read(&other).expect("preserved"), b"retained");
}
