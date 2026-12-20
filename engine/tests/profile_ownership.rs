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
fn pooled_reads_and_edits_reject_a_second_name_until_the_original_is_safe() {
    use nextreader_engine::domain::Chapter;
    for name in ["library.sqlite3", "restored.db"] {
        let dir = tempfile::tempdir().expect("private folder");
        let file = dir.path().join(name);
        let db = file.display().to_string();
        let other = dir.path().join("another-name");
        let book = api::save_book(
            db.clone(),
            "Kept".into(),
            "Writer".into(),
            vec![Chapter {
                title: "Opening".into(),
                text: "Saved offline".into(),
            }],
        )
        .expect("seed book");
        api::set_position(db.clone(), book.id, 0, 0.125).expect("position");
        for _ in 0..3 {
            api::list_books(db.clone()).expect("warm handle");
            fs::hard_link(&file, &other).expect("second name");
            std::thread::scope(|scope| {
                let read = scope.spawn(|| api::list_books(db.clone()));
                let write = scope.spawn(|| api::set_favorite(db.clone(), book.id, true));
                let progress = api::set_position(db.clone(), book.id, 0, 0.875);
                assert_eq!(progress.expect_err("blocked position"), "profile.unsafe");
                assert_eq!(
                    read.join().expect("reader").expect_err("blocked read"),
                    "profile.unsafe"
                );
                assert_eq!(
                    write.join().expect("writer").expect_err("blocked edit"),
                    "profile.unsafe"
                );
            });
            api::release_idle_library(db.clone());
            assert_eq!(
                api::list_books(db.clone()).expect_err("blocked cold read"),
                "profile.unsafe"
            );
            fs::remove_file(&other).expect("detach test alias");
            let saved = api::list_books(db.clone()).expect("reopen");
            assert_eq!(saved.len(), 1);
            assert!(!saved[0].favorite);
            assert_eq!(saved[0].progress, 0.125);
            assert_eq!(
                api::read_chapter(db.clone(), book.id, 0)
                    .expect("offline chapter")
                    .text,
                "Saved offline"
            );
        }
        api::release_idle_library(db);
    }
}

#[test]
fn a_new_wal_alias_cannot_receive_writes_through_an_idle_connection() {
    let dir = tempfile::tempdir().expect("private folder");
    let db = dir.path().join("library.sqlite3").display().to_string();
    let wal = dir.path().join("library.sqlite3-wal");
    let alias = dir.path().join("other-wal");
    api::create_category(db.clone(), "Original".into(), None).expect("committed edit");
    fs::hard_link(&wal, &alias).expect("second name for the live journal");
    let bytes = fs::metadata(&alias).expect("journal").len();
    for _ in 0..2 {
        assert_eq!(
            api::create_category(db.clone(), "New".into(), None).expect_err("blocked edit"),
            "profile.unsafe"
        );
        assert_eq!(fs::metadata(&alias).expect("unchanged").len(), bytes);
    }
    fs::remove_file(alias).expect("detach test alias");
    let categories = api::categories(db.clone()).expect("readable");
    assert_eq!(categories.len(), 1);
    assert_eq!(categories[0].name, "Original");
    api::create_category(db.clone(), "New".into(), None).expect("safe retry");
    api::release_idle_library(db.clone());
    assert_eq!(api::categories(db.clone()).expect("cold reopen").len(), 2);
    api::release_idle_library(db);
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
