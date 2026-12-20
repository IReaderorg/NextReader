use super::*;
use crate::{api, domain::Chapter};
use std::io::Read;

fn seed(root: &Path) -> String {
    let path = root.join("library.sqlite3").display().to_string();
    api::save_book(
        path.clone(),
        "Private title".into(),
        "Author".into(),
        vec![Chapter {
            title: "First".into(),
            text: "The lantern faded.".into(),
        }],
    )
    .expect("seed book");
    path
}

#[test]
fn scheduled_copy_matches_the_manual_archive_and_never_takes_a_writer_lock() {
    let temp = tempfile::tempdir().expect("private folder");
    let db = seed(temp.path());
    let mut other = Connection::open(&db).expect("writer");
    other
        .execute("UPDATE books SET cover=X'ffd8ff0041ffd9'", [])
        .expect("cover");
    let full = crate::data::backup::export(&db).expect("default");
    let compact =
        crate::data::backup::export_configured_to(&db, Vec::new(), Some(false)).expect("no covers");
    assert_ne!(compact, full);
    let change = other.transaction().expect("writer");
    change
        .execute("UPDATE books SET favorite=1", [])
        .expect("edit");
    for (include, expected) in [(true, full), (false, compact)] {
        let mut archive = snapshot(temp.path(), include, || true).expect("read snapshot");
        let mut bytes = Vec::new();
        archive.read_to_end(&mut bytes).expect("rewound");
        assert_eq!(bytes, expected);
    }
    change.commit().expect("foreground writer");
    assert!(api::list_books(db).expect("shelf")[0].favorite);
}

#[test]
fn scheduled_snapshot_refuses_an_exclusive_profile_change_and_retries_after_release() {
    let temp = tempfile::tempdir().expect("private folder");
    let db = seed(temp.path());
    // Drop the idle foreground connection so only the worker owns its lease.
    api::release_idle_library(db);
    let reset = ownership::exclusive(temp.path()).expect("profile change");
    assert_eq!(
        snapshot(temp.path(), false, || true).expect_err("reserved profile"),
        STOPPED
    );
    drop(reset);
    let archive = snapshot(temp.path(), false, || true).expect("retry");
    assert!(archive.metadata().expect("archive").len() > 0);
}

#[test]
fn the_profile_lease_ends_before_delivery_and_on_cancellation() {
    let temp = tempfile::tempdir().expect("private folder");
    let db = seed(temp.path());
    api::release_idle_library(db);
    for cancel in [false, true] {
        let mut checkpoints = 0;
        let result = snapshot(temp.path(), true, || {
            checkpoints += 1;
            if checkpoints == 1 {
                return true;
            }
            assert_eq!(
                ownership::exclusive(temp.path()).expect_err("encoding in progress"),
                "profile.busy"
            );
            !cancel
        });
        assert!(checkpoints >= 2);
        assert_eq!(result.is_err(), cancel);
        let _reset = ownership::exclusive(temp.path()).expect("profile released");
        if let Ok(mut delivery) = result {
            let mut first = [0];
            delivery.read_exact(&mut first).expect("rewound archive");
        }
    }
}

#[test]
fn an_unavailable_library_is_not_created_repaired_or_upgraded() {
    let temp = tempfile::tempdir().expect("private folder");
    let path = temp.path().join("library.sqlite3");
    assert!(snapshot(temp.path(), true, || true).is_err());
    assert!(!path.exists());
    assert!(!temp.path().join(".nextreader.lock").exists());
    for bytes in [&b""[..], &b"not a database"[..]] {
        std::fs::write(&path, bytes).expect("damaged");
        assert!(snapshot(temp.path(), true, || true).is_err());
        assert_eq!(std::fs::read(&path).expect("preserved"), bytes);
    }
    let old = tempfile::tempdir().expect("legacy");
    let path = old.path().join("library.sqlite3");
    let db = Connection::open(path).expect("older database");
    db.execute_batch("PRAGMA user_version=1; CREATE TABLE old(a);")
        .expect("schema");
    assert!(snapshot(old.path(), true, || true).is_err());
    assert_eq!(
        db.query_row("PRAGMA user_version", [], |row| row.get::<_, u32>(0))
            .expect("unchanged"),
        1
    );
}

#[test]
fn cancellation_and_pending_legacy_import_leave_only_the_original_files() {
    let temp = tempfile::tempdir().expect("private folder");
    let db = seed(temp.path());
    let mut checkpoints = 0;
    assert!(
        snapshot(temp.path(), true, || {
            checkpoints += 1;
            checkpoints < 2
        })
        .is_err()
    );
    assert!(checkpoints >= 2);
    let translations = temp.path().join("translations");
    std::fs::create_dir(&translations).expect("incomplete legacy folder");
    assert!(snapshot(temp.path(), true, || true).is_err());
    let conn = Connection::open(db).expect("source");
    let count: u32 = conn
        .query_row("SELECT count(*) FROM translation_import", [], |row| {
            row.get(0)
        })
        .expect("no migration");
    assert_eq!(count, 0);
    assert!(translations.is_dir());
}

#[cfg(unix)]
#[test]
fn neither_a_linked_library_nor_an_additional_hard_link_is_an_approved_profile() {
    let temp = tempfile::tempdir().expect("private folder");
    let db = seed(temp.path());
    let elsewhere = tempfile::tempdir().expect("other root");
    let path = elsewhere.path().join("library.sqlite3");
    std::os::unix::fs::symlink(&db, &path).expect("symlink");
    assert!(snapshot(elsewhere.path(), false, || true).is_err());
    std::fs::remove_file(&path).expect("fixture link");
    std::fs::hard_link(&db, path).expect("hard link");
    assert!(snapshot(elsewhere.path(), false, || true).is_err());
}
