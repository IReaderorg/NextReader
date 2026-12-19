//! Exercise only the standalone CLI and synthetic developer home.
use super::{Home, Value, api, fs};
use std::path::PathBuf;

fn call(home: &Home, args: &[&str], code: i32) -> Value {
    home.call(&[&["dev", "fixture", "snapshot"][..], args].concat(), code)
}

fn artifact(home: &Home, name: &str) -> PathBuf {
    home.root()
        .join(".snapshots-v1")
        .join(format!("{name}.nrs"))
}

fn restore(home: &Home, snapshot: &str, profile: &str) -> Value {
    call(home, &["restore", snapshot, "--profile", profile], 0)
}

#[test]
fn copies_are_independently_writable_and_cannot_replace_an_existing_profile() {
    let home = Home::new();
    let dry = call(
        &home,
        &["create", "reference", "--books", "100", "--dry-run"],
        0,
    );
    assert_eq!(dry["fixture"]["books"], 100);
    assert_eq!(
        call(&home, &["list"], 0)["snapshots"],
        serde_json::json!([])
    );
    assert!(!home.root().exists());
    let created = call(
        &home,
        &["create", "reference", "--books", "100", "--seed", "42"],
        0,
    );
    assert_eq!(created["fixture"]["seed"], 42);
    assert_eq!(created["fixture"]["chapters"], 1_000);
    let sealed = artifact(&home, "reference");
    assert!(
        sealed
            .metadata()
            .expect("sealed artifact")
            .permissions()
            .readonly()
    );
    let original = fs::read(&sealed).expect("snapshot bytes");
    assert_eq!(
        call(&home, &["list"], 0)["snapshots"][0]["snapshot"],
        "reference"
    );
    assert_eq!(call(&home, &["inspect", "reference"], 0)["verified"], true);
    call(&home, &["create", "reference"], 5);
    call(
        &home,
        &["restore", "reference", "--profile", "one", "--dry-run"],
        0,
    );
    assert!(!home.profile("one").exists());
    for name in ["one", "two"] {
        let copy = restore(&home, "reference", name);
        assert_eq!(copy["database"]["status"], "healthy");
        assert_eq!(copy["database"]["counts"]["books"], 100);
        assert_eq!(copy["fixture"], created["fixture"]);
        let db = home.db(name);
        assert!(
            !fs::metadata(db)
                .expect("writable database")
                .permissions()
                .readonly()
        );
        for subdir in ["tmp", "logs", "wasm_sources"] {
            assert!(home.active(name).join(subdir).is_dir());
        }
    }
    let one = home.db("one");
    let two = home.db("two");
    let original_chapter = api::read_chapter(one.clone(), 2, 0).expect("first");
    assert_eq!(
        api::read_chapter(two.clone(), 2, 0).expect("second"),
        original_chapter
    );
    api::remove_book(one.clone(), 2).expect("delete copy");
    assert!(api::read_chapter(one.clone(), 2, 0).is_err());
    assert_eq!(
        api::read_chapter(two.clone(), 2, 0).expect("second remains"),
        original_chapter
    );
    api::release_idle_library(one);
    api::release_idle_library(two);
    call(
        &home,
        &["restore", "reference", "--profile", "one", "--yes"],
        5,
    );
    assert_eq!(fs::read(&sealed).expect("same artifact"), original);
    call(&home, &["remove", "reference"], 4);
    call(&home, &["remove", "reference", "--dry-run"], 0);
    assert!(sealed.exists());
    call(&home, &["remove", "reference", "--yes"], 0);
    assert!(!sealed.exists());
    assert_eq!(
        home.ok(&["dev", "profile", "inspect", "one"])["database"]["counts"]["books"],
        99
    );
    assert_eq!(
        home.ok(&["dev", "profile", "inspect", "two"])["database"]["counts"]["books"],
        100
    );
}

#[test]
fn restores_expected_damaged_historical_offline_interrupted_and_reader_states() {
    use nextreader_engine::{data::kv, domain::downloads::DownloadState};
    let home = Home::new();
    for preset in [
        "empty",
        "migration",
        "corrupted",
        "offline",
        "downloads",
        "rtl",
        "accessibility",
    ] {
        let seed = call(&home, &["create", preset, "--preset", preset], 0);
        let expected = match preset {
            "migration" => "needsUpgrade",
            "corrupted" => "damaged",
            _ => "healthy",
        };
        let copy = restore(&home, preset, preset);
        assert_eq!(copy["database"]["status"], expected);
        assert_eq!(copy["fixture"], seed["fixture"]);
        let db = home.db(preset);
        match preset {
            "empty" => assert_eq!(copy["database"]["counts"]["books"], 0),
            "migration" => assert_eq!(copy["database"]["schemaVersion"], 5),
            "corrupted" => assert_eq!(
                fs::read(&db).expect("malformed fixture"),
                b"NextReader synthetic recovery fixture\n"
            ),
            "offline" => {
                let sync = api::cloud_load(db.clone(), "fixture".into()).expect("pending sync");
                assert_eq!(sync.queue.len(), 1);
                assert_eq!(sync.queue[0].attempts, 1);
            }
            "downloads" => {
                let queue = api::downloads_load(db.clone()).expect("queue");
                assert_eq!(queue.jobs[0].state, DownloadState::Paused);
                assert_eq!(queue.jobs[0].completed, 1);
                assert_eq!(queue.jobs[1].state, DownloadState::Failed);
            }
            _ => {
                let (key, value) = if preset == "rtl" {
                    ("flutter.languageTag", "\"fa\"")
                } else {
                    ("flutter.size", "32.0")
                };
                assert!(
                    kv::get_all(&db)
                        .expect("settings")
                        .iter()
                        .any(|entry| entry.key == key && entry.value_json == value)
                );
            }
        }
        api::release_idle_library(db);
    }
}

#[test]
fn large_snapshot_round_trips_one_hundred_thousand_chapters() {
    let home = Home::new();
    let created = call(
        &home,
        &["create", "bulk", "--preset", "large", "--timeout", "3m"],
        0,
    );
    assert_eq!(created["fixture"]["books"], 10_000);
    let copy = call(
        &home,
        &["restore", "bulk", "--profile", "copy", "--timeout", "3m"],
        0,
    );
    assert_eq!(copy["database"]["counts"]["chapters"], 100_000);
}

#[test]
fn tampered_active_writable_and_foreign_files_survive_all_snapshot_actions() {
    let home = Home::new();
    call(&home, &["create", "sealed", "--preset", "small"], 0);
    let path = artifact(&home, "sealed");
    let handle = fs::File::open(&path).expect("file");
    handle.try_lock().expect("another process");
    for action in ["inspect", "remove"] {
        call(&home, &[action, "sealed", "--yes"], 5);
    }
    call(&home, &["restore", "sealed", "--profile", "copy"], 5);
    drop(handle);
    let alias = home.0.path().join("foreign");
    fs::hard_link(&path, &alias).expect("alias");
    call(&home, &["remove", "sealed", "--yes"], 4);
    call(&home, &["restore", "sealed", "--profile", "copy"], 4);
    assert!(!home.profile("copy").exists());
    assert!(alias.exists() && path.exists());

    // A replacement with the same filename cannot become a trusted input.
    let foreign = artifact(&home, "other");
    let bytes = fs::read(&path).expect("bytes");
    fs::write(&foreign, &bytes).expect("unsealed");
    call(&home, &["inspect", "other"], 4);
    call(&home, &["remove", "other", "--yes"], 4);
    let mut permissions = foreign.metadata().expect("metadata").permissions();
    permissions.set_readonly(true);
    fs::set_permissions(&foreign, permissions).expect("seal copy");
    call(&home, &["remove", "other", "--yes"], 6);
    assert_eq!(fs::read(&foreign).expect("unchanged"), bytes);

    call(&home, &["create", "damaged", "--preset", "empty"], 0);
    let target = artifact(&home, "damaged");
    let mut bytes = fs::read(&target).expect("bytes");
    let permissions = target.metadata().expect("metadata").permissions();
    fs::rename(&target, home.0.path().join("original")).expect("keep original");
    *bytes.last_mut().expect("digest") ^= 1;
    fs::write(&target, &bytes).expect("corrupt trailer");
    fs::set_permissions(&target, permissions).expect("readonly");
    call(&home, &["restore", "damaged", "--profile", "copy"], 6);
    call(&home, &["remove", "damaged", "--yes"], 6);
    assert!(!home.profile("copy").exists());
    assert_eq!(fs::read(target).expect("preserved"), bytes);
}

#[test]
fn no_paths_named_inputs_or_existing_personal_data_can_be_snapshotted() {
    let home = Home::new();
    for name in ["../private", "C:\\private", ".lease", "CON"] {
        call(&home, &["create", name], 2);
    }
    call(&home, &["create", "x", "--profile", "existing"], 2);
    call(&home, &["create", "x", "--data-dir", "elsewhere"], 2);
    call(&home, &["create", "x", "--mode", "server"], 2);
    call(&home, &["restore", "x"], 2);
    assert!(!home.root().exists());
    fs::create_dir_all(home.root()).expect("external root");
    let file = home.root().join("library.sqlite3");
    fs::write(&file, b"private sentinel").expect("unowned contents");
    call(&home, &["create", "x"], 4);
    assert_eq!(fs::read(file).expect("sentinel"), b"private sentinel");
    assert!(!artifact(&home, "x").exists());
}
