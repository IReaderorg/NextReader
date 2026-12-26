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
        assert_eq!(schema_version(&conn, false), Ok(54), "update v50 fixture");
        conn.execute_batch(LEGACY_SCHEMA).expect("legacy owner");
        // Undo all four migrations before writing any user rows. VACUUM
        // removes freed pages so the existing disk-full budget is effective.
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
        restrict_growth(&conn);
        assert!(SqliteLibrary::configure(&mut conn, &db, false).is_err());
        assert!(conn.is_autocommit());
        assert_eq!(schema_version(&conn, false), Ok(50));
        assert_eq!(additions(&conn), 0);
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
