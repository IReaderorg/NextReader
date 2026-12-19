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
