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
