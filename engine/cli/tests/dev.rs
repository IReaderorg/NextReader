//! Exercise the real process boundary with only synthetic, isolated roots.
#[path = "dev/reproduction.rs"]
mod reproduction;

use nextreader_engine::{api, data::ownership};
use serde_json::Value;
use std::{
    fs,
    path::{Path, PathBuf},
    process::Command,
};

struct Home(tempfile::TempDir);

#[path = "dev/snapshots.rs"]
mod snapshots;

impl Home {
    fn new() -> Self {
        Self(tempfile::tempdir().expect("test home"))
    }

    fn root(&self) -> PathBuf {
        // macOS may expose the system temp root through a symlink.
        let home = self.0.path();
        #[cfg(target_os = "macos")]
        let home = home.canonicalize().expect("private home");
        home.join("developer")
    }

    fn call(&self, args: &[&str], expected: i32) -> Value {
        let production = self.0.path().join("do-not-open");
        let run = Command::new(env!("CARGO_BIN_EXE_nextreader"))
            .env("NEXTREADER_DATA_DIR", &production)
            .env("NEXTREADER_DEV_HOME", self.root())
            .args(["--json", "--quiet"])
            .args(args)
            .output()
            .expect("run CLI");
        assert_eq!(run.status.code(), Some(expected), "{args:?} {run:?}");
        assert!(!production.exists(), "must not create a regular library");
        let stdout = String::from_utf8(run.stdout).expect("utf8");
        let stderr = String::from_utf8(run.stderr).expect("utf8");
        for output in [&stdout, &stderr] {
            assert!(!output.contains(self.0.path().to_str().expect("test path")));
            assert!(!output.contains("Starlight Harbor"));
            assert!(!output.contains("private-fixture"));
            assert!(!output.contains("Chronicle 00002"));
            assert!(!output.contains("before dawn"));
            assert!(!output.contains("fixture.invalid"));
            assert!(!output.contains("synthetic-public-key"));
            assert!(!output.contains("synthetic-user-session"));
            assert!(!output.contains("fixture-only"));
            assert!(!output.contains("reader@example.test"));
            assert!(!output.contains("voice.invalid"));
            assert!(!output.contains("The bell rings twice"));
        }
        let mut envelope: Value = serde_json::from_str(&stdout).expect("one JSON envelope");
        assert_eq!(envelope["version"], 1);
        assert_eq!(envelope["ok"], expected == 0);
        envelope[if expected == 0 { "result" } else { "error" }].take()
    }

    fn ok(&self, args: &[&str]) -> Value {
        self.call(args, 0)
    }

    fn profile(&self, name: &str) -> PathBuf {
        self.root().join(name)
    }

    fn active(&self, name: &str) -> PathBuf {
        let directory = self.profile(name);
        let marker = fs::read(directory.join(".owner.json")).expect("marker");
        let value: Value = serde_json::from_slice(&marker).expect("versioned marker");
        let generation = value["generation"].as_str().expect("generation");
        assert!(generation.starts_with("run-"));
        assert!(!generation.contains(['/', '\\']));
        directory.join(generation)
    }

    fn db(&self, name: &str) -> String {
        self.active(name)
            .join("library.sqlite3")
            .to_str()
            .expect("path")
            .to_owned()
    }
}

#[test]
fn separate_profiles_reopen_and_reset_only_the_authorized_generation() {
    let home = Home::new();
    let dry = home.ok(&["dev", "profile", "create", "agent-1", "--dry-run"]);
    assert_eq!(dry["dryRun"], true);
    assert!(!home.root().exists());
    home.ok(&["dev", "profile", "create", "agent-1"]);
    home.ok(&["dev", "profile", "create", "agent-2", "--preset", "small"]);
    let list = home.ok(&["dev", "profile", "list"]);
    assert_eq!(list["profiles"], serde_json::json!(["agent-1", "agent-2"]));
    let before = home.active("agent-1");
    for name in ["wasm_sources", "tmp", "logs"] {
        assert!(before.join(name).is_dir());
    }
    let empty = home.ok(&["dev", "profile", "inspect", "agent-1"]);
    assert_eq!(empty["database"]["counts"]["books"], 0);
    home.ok(&["--profile", "agent-2", "database", "verify"]);
    assert_eq!(
        home.call(&["dev", "profile", "create", "agent-2"], 5)["code"],
        "conflict"
    );
    let reset = ["dev", "profile", "reset", "agent-1", "--preset", "rtl"];
    assert_eq!(home.call(&reset, 4)["code"], "confirmation_required");
    home.ok(&[&reset[..], &["--dry-run"]].concat());
    assert_eq!(home.active("agent-1"), before);
    home.ok(&[&reset[..], &["--yes"]].concat());
    assert_ne!(home.active("agent-1"), before);
    assert!(!before.exists());
    let first = home.ok(&["dev", "profile", "inspect", "agent-1"]);
    let second = home.ok(&["dev", "profile", "inspect", "agent-2"]);
    assert_eq!(first["fixture"]["preset"], "rtl");
    assert_eq!(second["fixture"]["preset"], "small");
    let first_db = home.db("agent-1");
    let second_db = home.db("agent-2");
    let local = |db: &str| nextreader_engine::data::kv::get_all(db).expect("settings");
    assert!(
        local(&first_db)
            .iter()
            .any(|e| e.key == "flutter.languageTag" && e.value_json == "\"fa\"")
    );
    assert!(local(&second_db).is_empty());
    api::release_idle_library(first_db);
    api::release_idle_library(second_db);
}

#[test]
fn configured_profiles_can_reset_after_a_loopback_server_stops() {
    let home = Home::new();
    home.ok(&["dev", "profile", "create", "configured"]);
    home.ok(&[
        "--profile",
        "configured",
        "config",
        "set",
        "page-size",
        "12",
    ]);
    let before = home.active("configured");
    let mut config = nextreader_server::ServerConfig::new(&before);
    config.bind = "127.0.0.1:0".to_owned();
    let server = nextreader_server::start(config).expect("loopback server");
    let reset = ["dev", "profile", "reset", "configured", "--yes"];
    assert_eq!(home.call(&reset, 5)["code"], "busy");
    server.stop();
    api::release_idle_library(home.db("configured"));
    let result = home.ok(&reset);
    assert_eq!(result["cleanupPending"], false);
    assert!(!before.exists());
    let value = home.ok(&["--profile", "configured", "config", "get", "page-size"]);
    assert_eq!(value["value"], 64);
}

#[test]
fn active_cli_and_server_handles_block_external_reset_even_with_confirmation() {
    let home = Home::new();
    home.ok(&["dev", "profile", "create", "active", "--preset", "small"]);
    let before = home.active("active");
    let reset = ["dev", "profile", "reset", "active", "--yes"];
    let profile = fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(home.profile("active").join(".lease"))
        .expect("lease");
    profile.try_lock().expect("first CLI");
    assert_eq!(home.call(&reset, 5)["code"], "busy");
    drop(profile);
    let server = ownership::exclusive(&before).expect("server lease");
    let connection = rusqlite::Connection::open(home.db("active")).expect("open");
    let count = || {
        connection
            .query_row("SELECT COUNT(*) FROM books", [], |row| row.get::<_, u32>(0))
            .expect("live database")
    };
    let records = count();
    assert!(records > 0);
    assert_eq!(home.call(&reset, 5)["code"], "busy");
    assert_eq!(home.active("active"), before);
    assert_eq!(count(), records);
    drop(connection);
    drop(server);
    home.ok(&reset);
    assert!(!before.exists());
}

#[test]
fn reject_paths_unowned_roots_markers_and_surprise_files_without_deleting_them() {
    let home = Home::new();
    for invalid in ["../other", "A profile", "x/y", "con", "aux", "one.two"] {
        home.call(&["dev", "profile", "create", invalid], 2);
    }
    let unknown = home.root().join("personal");
    fs::create_dir_all(&unknown).expect("folder");
    let evidence = unknown.join("library.sqlite3");
    fs::write(&evidence, b"private sentinel").expect("unowned file");
    home.call(&["dev", "profile", "reset", "personal", "--yes"], 4);
    home.call(&["dev", "profile", "create", "other"], 4);
    assert_eq!(fs::read(evidence).expect("untouched"), b"private sentinel");

    let home = Home::new();
    home.ok(&["dev", "profile", "create", "safe"]);
    let extra = home.active("safe").join("user-work.txt");
    fs::write(&extra, b"do not delete").expect("unowned file");
    let reset = ["dev", "profile", "reset", "safe", "--yes"];
    home.call(&reset, 4);
    assert_eq!(fs::read(&extra).expect("still there"), b"do not delete");
    fs::remove_file(extra).expect("test file");
    let marker = home.profile("safe").join(".owner.json");
    let before = home.db("safe");
    fs::write(&marker, br#"{"version":1,"generation":"../outside"}"#).expect("malformed fixture");
    assert_eq!(
        home.call(&reset, 4)["details"]["reason"],
        "profileOwnership"
    );
    assert!(Path::new(&before).exists());
}

#[cfg(unix)]
#[test]
fn refuse_a_link_in_the_owned_tree_or_in_a_developer_home() {
    let home = Home::new();
    home.ok(&["dev", "profile", "create", "links"]);
    let foreign = home.0.path().join("untouched");
    fs::create_dir(&foreign).expect("foreign");
    fs::write(foreign.join("keep"), [1]).expect("sentinel");
    std::os::unix::fs::symlink(&foreign, home.active("links").join("tmp").join("escape"))
        .expect("link");
    home.call(&["--profile", "links", "database", "info"], 4);
    home.call(&["dev", "profile", "reset", "links", "--yes"], 4);
    assert_eq!(fs::read(foreign.join("keep")).expect("preserved"), [1]);

    let other = Home::new();
    std::os::unix::fs::symlink(home.root(), other.root()).expect("home alias");
    other.call(&["dev", "profile", "inspect", "links"], 4);
}

#[test]
fn seed_and_limits_are_reproducible_without_reaching_the_user_library() {
    let home = Home::new();
    let command = [
        "dev",
        "fixture",
        "create",
        "--books",
        "12",
        "--chapters",
        "25",
        "--categories",
        "4",
        "--seed",
        "42",
    ];
    let summary = home.ok(&command);
    assert_eq!(summary["kept"], false);
    assert!(!home.root().exists());
    let counts = &summary["database"]["counts"];
    assert_eq!(counts["books"], 12);
    assert_eq!(counts["chapters"], 25);
    assert_eq!(counts["categories"], 4);
    assert_eq!(counts["linkedBooks"], 2);
    assert_eq!(counts["downloadedChapters"], 23);
    let mut first = None;
    for name in ["a", "b", "c"] {
        let mut custom = command;
        if name == "c" {
            custom[10] = "43";
        }
        home.ok(&[&custom[..], &["--profile", name]].concat());
        let db = home.db(name);
        let value = api::read_chapter(db.clone(), 2, 0).expect("body");
        let books = api::list_books(db.clone()).expect("titles");
        assert_eq!(
            books
                .iter()
                .find(|book| book.id == 1)
                .expect("first")
                .chapter_count,
            3
        );
        api::release_idle_library(db);
        if let Some(previous) = &first {
            assert_eq!(previous == &value, name == "b");
        } else {
            first = Some(value);
        }
    }
    let keep = home.ok(&["dev", "fixture", "create", "--keep", "--preset", "small"]);
    let name = keep["profile"].as_str().expect("generated handle");
    assert!(name.starts_with("fixture-"));
    home.ok(&["dev", "profile", "inspect", name]);
    for args in [
        ["--books", "0"],
        ["--books", "10001"],
        ["--chapters", "100001"],
        ["--categories", "10001"],
        ["--seed", "invalid"],
    ] {
        home.call(&[&command[..3], &args].concat(), 2);
    }
    home.call(
        &[
            "dev",
            "fixture",
            "create",
            "--books",
            "10",
            "--chapters",
            "9",
        ],
        2,
    );
    home.call(
        &[
            "dev",
            "fixture",
            "create",
            "--books",
            "1",
            "--chapters",
            "10001",
        ],
        2,
    );
}

#[test]
fn inspecting_recovery_and_migration_profiles_leaves_the_original_bytes_in_place() {
    let home = Home::new();
    for (name, status) in [("migration", "needsUpgrade"), ("corrupted", "damaged")] {
        let created = home.ok(&["dev", "profile", "create", name, "--preset", name]);
        assert_eq!(created["database"]["status"], status);
        let before = fs::read(home.db(name)).expect("fixture");
        let inspected = home.ok(&["dev", "profile", "inspect", name]);
        assert_eq!(created["database"], inspected["database"]);
        assert_eq!(fs::read(home.db(name)).expect("untouched"), before);
        let reset = home.ok(&["dev", "profile", "reset", name, "--yes"]);
        assert_eq!(reset["database"]["status"], "healthy");
        assert_eq!(reset["cleanupPending"], false);
    }
}

#[test]
fn parallel_first_use_mints_independent_profile_generations() {
    let home = Home::new();
    std::thread::scope(|scope| {
        for name in ["worker-a", "worker-b", "worker-c"] {
            let home = &home;
            scope.spawn(move || {
                home.ok(&["dev", "profile", "create", name, "--preset", "small"]);
            });
        }
    });
    let profiles = home.ok(&["dev", "profile", "list"]);
    assert_eq!(
        profiles["profiles"],
        serde_json::json!(["worker-a", "worker-b", "worker-c"])
    );
    let a = home.db("worker-a");
    let b = home.db("worker-b");
    api::set_favorite(a.clone(), 2, true).expect("only this profile");
    assert!(api::shelf_page(a.clone(), vec![2]).expect("first")[0].favorite);
    assert!(!api::shelf_page(b.clone(), vec![2]).expect("second")[0].favorite);
    api::release_idle_library(a);
    api::release_idle_library(b);
}

#[test]
fn large_preset_reaches_both_limits_without_returning_the_corpus() {
    let home = Home::new();
    let created = home.ok(&["dev", "fixture", "create", "--preset", "large"]);
    let counts = &created["database"]["counts"];
    assert_eq!(counts["books"], 10_000);
    assert_eq!(counts["chapters"], 100_000);
    assert_eq!(counts["linkedBooks"], 1_000);
    assert_eq!(counts["downloadedChapters"], 99_000);
    assert!(!home.root().exists());
}

#[test]
fn developer_checks_use_the_typed_api_and_the_server_rpc_adapter() {
    let home = Home::new();
    let report = home.ok(&["dev", "contracts", "verify"]);
    assert!(report["checks"].as_u64().expect("count") >= 6);
    let migrations = home.ok(&["dev", "migration", "test"]);
    assert_eq!(migrations["fromVersions"], serde_json::json!([1, 3, 5]));
    assert_eq!(migrations["rollbackVerified"], true);
    let scenarios = home.ok(&["dev", "scenario", "list"]);
    let names = scenarios["scenarios"].as_array().expect("scenarios");
    assert!(names.iter().any(|s| s == "backup-restore"));
    let results = home.ok(&["dev", "scenario", "run", "--all"]);
    assert_eq!(results["passed"], names.len());
    assert_eq!(
        results["skipped"],
        serde_json::json!([{"scenario":"source-lifecycle", "reason":"fixtureUnavailable"}])
    );
    home.ok(&["dev", "scenario", "run", "sync-conflict"]);
    home.call(&["dev", "scenario", "run", "unknown"], 2);
    home.ok(&["dev", "diagnostics"]);
    assert!(!home.root().exists());
}

#[test]
fn recovery_and_reader_settings_are_repeatable_without_a_persistent_profile() {
    let home = Home::new();
    let listed = home.ok(&["dev", "scenario", "list"]);
    for name in ["backup-recovery", "reader-settings", "download-and-read"] {
        assert!(
            listed["scenarios"]
                .as_array()
                .expect("names")
                .iter()
                .any(|value| value == name)
        );
        let dry = home.ok(&["dev", "scenario", "run", name, "--dry-run"]);
        assert_eq!(dry["passed"], 0);
        assert_eq!(dry["dryRun"], true);
        let first = home.ok(&["dev", "scenario", "run", name]);
        assert_eq!(first["scenarios"], serde_json::json!([name]));
        assert_eq!(first["passed"], 1);
        assert_eq!(first, home.ok(&["dev", "scenario", "run", name]));
    }
    assert!(!home.root().exists());
}

#[test]
fn isolated_provider_workflows_are_bounded_and_close_without_a_cli_service() {
    let home = Home::new();
    for name in ["speech-session", "translation-retry", "sync-reconnect"] {
        let run = home.ok(&["dev", "scenario", "run", name]);
        assert_eq!(run["scenarios"], serde_json::json!([name]));
        assert_eq!(run["passed"], 1);
        assert!(!home.root().exists());
    }
}

#[test]
fn source_scenario_distinguishes_unavailable_input_from_a_rejected_fixture() {
    let home = Home::new();
    let list = home.ok(&["dev", "scenario", "list"]);
    assert_eq!(
        list["optionalScenarios"],
        serde_json::json!([
            {"name":"source-lifecycle", "requires":"fixtureWasm"}
        ])
    );
    let unavailable = home.call(&["dev", "scenario", "run", "source-lifecycle"], 7);
    assert_eq!(unavailable["code"], "unavailable");
    assert_eq!(unavailable["details"]["stage"], "fixtureUnavailable");
    assert_eq!(unavailable["details"]["scenario"], "source-lifecycle");
    let file = home.0.path().join("private-fixture.wasm");
    let path = file.to_str().expect("private file");
    let args = [
        "dev",
        "scenario",
        "run",
        "source-lifecycle",
        "--fixture-wasm",
        path,
    ];
    assert_eq!(home.call(&args, 7)["code"], "unavailable");
    let mut dry = args.to_vec();
    dry.push("--dry-run");
    let plan = home.ok(&dry);
    assert_eq!(plan["passed"], 0);
    assert_eq!(plan["skipped"], serde_json::json!([]));
    assert!(!file.exists());
    fs::write(&file, b"private-fixture").expect("synthetic malformed module");
    assert_eq!(home.call(&args, 2)["code"], "invalid_input");
    assert_eq!(fs::read(&file).expect("unchanged"), b"private-fixture");
    fs::File::create(&file)
        .expect("new file")
        .set_len(8 * 1024 * 1024 + 1)
        .expect("above limit");
    assert_eq!(home.call(&args, 2)["code"], "limit");
    home.call(
        &[
            "dev",
            "scenario",
            "run",
            "backup-restore",
            "--fixture-wasm",
            path,
        ],
        2,
    );
    assert!(!home.root().exists());
}

#[test]
fn compiled_source_scenario_runs_only_when_explicitly_supplied() {
    let home = Home::new();
    let fixture = Path::new(env!("CARGO_MANIFEST_DIR")).join(
        "../source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm",
    ).canonicalize().expect("build the existing fixture_novel first");
    let path = fixture.to_str().expect("fixture path");
    let result = home.ok(&[
        "dev",
        "scenario",
        "run",
        "source-lifecycle",
        "--fixture-wasm",
        path,
    ]);
    assert_eq!(result["passed"], 1);
    assert_eq!(result["skipped"], serde_json::json!([]));
    let all = home.ok(&["dev", "scenario", "run", "--all", "--fixture-wasm", path]);
    let names = all["scenarios"].as_array().expect("names");
    assert!(names.iter().any(|name| name == "source-lifecycle"));
    assert_eq!(all["passed"], names.len());
    assert_eq!(all["skipped"], serde_json::json!([]));
    assert!(!home.root().exists());
}
