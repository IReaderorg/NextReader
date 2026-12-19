use nextreader_engine::{api, data::ownership};
use std::fs;

#[test]
fn application_handles_and_exclusive_profile_changes_are_mutually_exclusive() {
    let dir = tempfile::tempdir().expect("profile");
    let db = dir
        .path()
        .join("library.sqlite3")
        .to_str()
        .expect("db")
        .to_owned();
    {
        let _init = ownership::exclusive(dir.path()).expect("guard");
        assert_eq!(
            api::categories(db.clone()).expect_err("reserved"),
            "profile.busy"
        );
        assert!(!dir.path().join("library.sqlite3").exists());
    }
    api::categories(db.clone()).expect("create");
    assert_eq!(
        ownership::exclusive(dir.path()).expect_err("pooled connection"),
        "profile.busy"
    );
    api::release_idle_library(db.clone());
    let owner = ownership::claim(dir.path()).expect("CLI lock");
    api::categories(db.clone()).expect("owner can use repository");
    assert_eq!(
        ownership::exclusive(dir.path()).expect_err("competing"),
        "profile.busy"
    );
    api::release_idle_library(db);
    drop(owner);
    ownership::exclusive(dir.path()).expect("released");
}

#[test]
fn a_linked_lock_or_an_invalid_guard_never_becomes_a_database() {
    let dir = tempfile::tempdir().expect("profile");
    let target = dir.path().join("unrelated");
    fs::write(&target, b"keep").expect("data");
    let lock = dir.path().join(".nextreader.lock");
    #[cfg(unix)]
    std::os::unix::fs::symlink(&target, &lock).expect("symlink");
    #[cfg(windows)]
    if std::os::windows::fs::symlink_file(&target, &lock).is_err() {
        fs::create_dir(&lock).expect("wrong type");
    }
    assert!(ownership::exclusive(dir.path()).is_err());
    assert_eq!(fs::read(&target).expect("preserve"), b"keep");
}

#[test]
fn profile_lock_must_have_one_name() {
    let dir = tempfile::tempdir().expect("profile");
    let other = dir.path().join("unrelated");
    fs::write(&other, b"keep").expect("data");
    let lock = dir.path().join(".nextreader.lock");
    fs::hard_link(&other, &lock).expect("hard link");
    assert_eq!(
        ownership::claim(dir.path()).expect_err("alias"),
        "profile.unsafe"
    );
    assert_eq!(fs::read(other).expect("preserve"), b"keep");
}
