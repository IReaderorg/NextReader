//! Exercise the real CLI and loopback terminal with a disposable named profile.
//! The compiled fixture reads its private GET cache. No novel source is bundled.
mod source_fixture;

use nextreader_engine::{
    api,
    domain::linked::{LinkedChapter, LinkedDetails},
};
use nextreader_server::{ServerConfig, ServerState, rpc};
use serde_json::{Value, json};
use source_fixture::{ID, ORIGIN, cache, install, run};
use std::{cell::Cell, fs, path::PathBuf, process::Command};

struct Profile {
    _temp: tempfile::TempDir,
    home: PathBuf,
    root: PathBuf,
}

impl Profile {
    fn new() -> Self {
        let temp = tempfile::tempdir().expect("private temporary root");
        let base = temp.path();
        #[cfg(target_os = "macos")]
        let base = base.canonicalize().expect("canonical temp");
        let home = base.join("development");
        let result = Command::new(env!("CARGO_BIN_EXE_nextreader"))
            .env("NEXTREADER_DEV_HOME", &home)
            .env("NEXTREADER_DATA_DIR", base.join("unused"))
            .args(["dev", "profile", "create", "updates", "--json"])
            .output()
            .expect("create synthetic profile");
        assert!(result.status.success());
        let profile = home.join("updates");
        let marker: Value =
            serde_json::from_slice(&fs::read(profile.join(".owner.json")).expect("owned profile"))
                .expect("profile metadata");
        let generation = marker["generation"].as_str().expect("generation");
        assert!(generation.starts_with("run-") && !generation.contains(['/', '\\']));
        let root = profile.join(generation);
        Self {
            _temp: temp,
            home,
            root,
        }
    }

    fn db(&self) -> String {
        self.root
            .join("library.sqlite3")
            .to_string_lossy()
            .into_owned()
    }

    fn source(&self) {
        install(&self.root);
        cache(
            &self.root,
            &[
                (
                    "/book/1",
                    r#"<h1 class="title">sensitive-example</h1><div class="author">River</div>"#,
                ),
                (
                    "/book/1/chapters?page=1",
                    r#"<ul class="chapters"><li><a href="/one">One</a></li><li><a href="/two">Two</a></li></ul><a class="next-chapters">Next</a>"#,
                ),
                (
                    "/book/1/chapters?page=2",
                    r#"<ul class="chapters"><li><a href="/two">Overlap</a></li><li><a href="/three">Three</a></li></ul>"#,
                ),
            ],
        );
    }

    fn link(&self, source: &str, origin: &str) -> u32 {
        let book = api::link_source_book(
            self.db(),
            LinkedDetails {
                genres: None,
                publication_status: None,
                source_id: source.into(),
                book_url: format!("{origin}/book/1"),
                title: "sensitive-example".into(),
                author: "sensitive-example".into(),
                synopsis: String::new(),
                chapters: vec![LinkedChapter {
                    uploaded_at_ms: None,
                    title: "One".into(),
                    url: format!("{origin}/one"),
                }],
            },
        )
        .expect("link fixture");
        api::bookmark(self.db(), book.id, 0, true).expect("bookmark");
        api::release_idle_library(self.db());
        book.id
    }

    fn assert_count(&self, id: u32, expected: u32) {
        let conn = rusqlite::Connection::open_with_flags(
            self.db(),
            rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
        )
        .expect("read snapshot");
        let actual: (u32, bool) = conn
            .query_row(
                "SELECT count(*),max(bookmarked) FROM chapters WHERE book_id=?1",
                [id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .expect("book state");
        assert_eq!(actual, (expected, true));
    }

    fn call(&self, mode: &str, args: &[&str], expected: i32) -> Value {
        let production = self.home.with_file_name("unused");
        let child = Command::new(env!("CARGO_BIN_EXE_nextreader"))
            .env("NEXTREADER_DEV_HOME", &self.home)
            .env("NEXTREADER_DATA_DIR", &production)
            .args([
                "--profile",
                "updates",
                "--mode",
                mode,
                "--json",
                "--verbose",
            ])
            .args(args)
            .output()
            .expect("run update");
        assert!(!production.exists());
        for stream in [&child.stdout, &child.stderr] {
            let text = String::from_utf8_lossy(stream);
            for hidden in [
                "sensitive-example",
                ORIGIN,
                ID,
                "/book/1",
                "selection",
                "wasm_sources",
            ] {
                assert!(
                    !text.contains(hidden),
                    "update output must not contain private data"
                );
            }
            assert!(!text.contains(&*self.home.to_string_lossy()));
        }
        let mut envelope: Value = serde_json::from_slice(&child.stdout).expect("one result");
        assert_eq!(child.status.code(), Some(expected), "{envelope}");
        assert_eq!(envelope["ok"], expected == 0);
        assert_eq!(envelope["version"], 1);
        envelope[if expected == 0 { "result" } else { "error" }].take()
    }
}

impl Drop for Profile {
    fn drop(&mut self) {
        api::release_idle_library(self.db());
    }
}

fn both_modes(test: impl Fn(&Profile, &str)) {
    for mode in ["local", "server"] {
        let profile = Profile::new();
        profile.source();
        profile.link("missing.fixture", ORIGIN);
        profile.link(ID, ORIGIN);
        profile.link(ID, "https://changed.example.test");
        let server = (mode == "server").then(|| {
            let mut cfg = ServerConfig::new(&profile.root);
            cfg.bind = "127.0.0.1:0".to_owned();
            nextreader_server::start(cfg).expect("loopback server")
        });
        test(&profile, mode);
        if let Some(server) = server {
            server.stop();
        }
    }
}

#[test]
fn aliases_agree_on_empty_profiles_and_require_an_explicit_scope() {
    let profile = Profile::new();
    assert_eq!(
        profile.call("local", &["update"], 2)["code"],
        "invalid_input"
    );
    let empty = profile.call("local", &["update", "--all"], 0);
    assert_eq!(empty["total"], 0);
    assert_eq!(empty["added"], 0);
    assert_eq!(profile.call("local", &["library", "update"], 0), empty);
}

#[test]
fn preview_consent_and_real_compiled_refresh_match_local_and_http_profiles() {
    for mode in ["local", "server"] {
        let profile = Profile::new();
        profile.source();
        let id = profile.link(ID, ORIGIN);
        let server = (mode == "server").then(|| {
            let mut cfg = ServerConfig::new(&profile.root);
            cfg.bind = "127.0.0.1:0".to_owned();
            nextreader_server::start(cfg).expect("server")
        });
        let preview = profile.call(mode, &["library", "update", "--dry-run"], 0);
        assert_eq!(preview["dryRun"], true);
        assert_eq!(preview["eligible"], 1);
        assert_eq!(preview["refreshed"], 0);
        assert_eq!(
            profile.call(mode, &["update", "--all", "--yes"], 4)["code"],
            "consent_required"
        );
        profile.assert_count(id, 1);
        let applied = profile.call(mode, &["update", "--all", "--consent"], 0);
        assert_eq!(applied["checked"], 1);
        assert_eq!(applied["refreshed"], 1);
        assert_eq!(applied["added"], 2);
        assert_eq!(applied["failed"], 0);
        assert_eq!(
            profile.call(mode, &["library", "update", "--consent"], 0)["added"],
            0
        );
        profile.assert_count(id, 3);
        if let Some(server) = server {
            server.stop();
        }
    }
}

#[test]
fn partial_failures_are_nonzero_bounded_and_do_not_undo_or_repeat_success() {
    both_modes(|profile, mode| {
        let preview = profile.call(
            mode,
            &["--page-size", "1", "update", "--all", "--dry-run"],
            3,
        );
        assert_eq!(preview["code"], "not_found");
        assert_eq!(preview["details"]["failed"], 2);
        assert_eq!(preview["details"]["refreshed"], 0);
        profile.assert_count(1, 1);
        for added in [2, 0] {
            let error = profile.call(
                mode,
                &["--page-size", "1", "library", "update", "--consent"],
                3,
            );
            assert_eq!(error["code"], "not_found");
            let report = &error["details"];
            assert_eq!(report["total"], 3);
            assert_eq!(report["checked"], 3);
            assert_eq!(report["failed"], 2);
            assert_eq!(report["refreshed"], 1);
            assert_eq!(report["added"], added);
            assert_eq!(report["remaining"], 0);
            assert_eq!(report["failures"], json!([{"bookId":1,"code":"not_found"}]));
            assert_eq!(report["omittedFailures"], 1);
            profile.assert_count(1, 1);
            profile.assert_count(2, 3);
            profile.assert_count(3, 1);
        }
    });
}

#[test]
fn source_controls_hidden_installations_and_profile_lock_are_respected() {
    let profile = Profile::new();
    profile.source();
    let id = profile.link(ID, ORIGIN);
    run(&profile.root, &["source", "disable", ID, "--yes"], 0);
    let args = ["library", "update", "--consent"];
    assert_eq!(profile.call("local", &args, 4)["code"], "permission");
    run(
        &profile.root,
        &["source", "enable", ID, "--yes", "--consent"],
        0,
    );
    let path = profile.root.join("wasm_sources/registry.json");
    let mut registry: Value =
        serde_json::from_slice(&fs::read(&path).expect("registry")).expect("fixture");
    registry["sources"][0]["nsfw"] = true.into();
    fs::write(&path, registry.to_string()).expect("mark hidden");
    assert_eq!(profile.call("local", &args, 3)["code"], "not_found");
    fs::write(profile.root.join("vault.json"), b"invalid private record").expect("lock");
    assert_eq!(profile.call("local", &args, 4)["code"], "permission");
    profile.assert_count(id, 1);
}

fn request(state: &ServerState) -> Value {
    let plan = rpc::terminal(
        state,
        "terminal_update_plan",
        &json!({"after":0,"limit":128}),
    )
    .expect("plan");
    assert_eq!(plan["items"][0]["status"], "ready");
    for hidden in [ID, ORIGIN, "sensitive-example"] {
        assert!(!plan.to_string().contains(hidden));
    }
    json!({"bookId":plan["items"][0]["bookId"],"selection":plan["items"][0]["selection"],"consent":true})
}

#[test]
fn plan_is_bounded_and_later_permission_or_profile_changes_stop_publication() {
    let profile = Profile::new();
    profile.source();
    let first = profile.link(ID, ORIGIN);
    profile.link("missing.one", ORIGIN);
    let state = ServerState::new(ServerConfig::new(&profile.root)).expect("state");
    let page = |after, through: Option<u32>, limit| {
        rpc::terminal(
            &state,
            "terminal_update_plan",
            &json!({"after":after,"through":through,"limit":limit}),
        )
    };
    assert_eq!(page(0, None, 129).expect_err("oversize"), "update.invalid");
    let plan = page(0, None, 1).expect("first page");
    assert_eq!(plan["total"], 2);
    profile.link("missing.two", ORIGIN);
    let next = page(first, Some(2), 128).expect("bounded remainder");
    assert_eq!(next["items"].as_array().expect("items").len(), 1);
    assert_eq!(next["items"][0]["bookId"], 2);
    let params = request(&state);
    let path = profile.root.join("wasm_sources/registry.json");
    let original = fs::read(&path).expect("fixture registry");
    let mut registry: Value = serde_json::from_slice(&original).expect("registry");
    registry["sources"][0]["approved_origins"] = json!([ORIGIN, "https://changed.example.test"]);
    fs::write(&path, registry.to_string()).expect("synthetic new permissions");
    let retry = rpc::terminal(&state, "terminal_update_book", &params).expect("classified");
    assert_eq!(retry["issue"], "conflict");
    fs::write(&path, original).expect("restore fixture");
    let checks = Cell::new(0);
    let stopped = rpc::terminal_with_cancel(&state, "terminal_update_book", &params, &|| {
        checks.set(checks.get() + 1);
        if checks.get() == 4 {
            fs::write(profile.root.join("vault.json"), b"invalid private record").expect("lock");
        }
        false
    });
    assert_eq!(stopped.expect_err("relock"), "profile.locked");
    profile.assert_count(first, 1);
}

#[test]
fn authenticated_terminal_rechecks_consent_and_revision_and_supports_cancellation() {
    const METHOD: &str = "terminal_update_book";
    let profile = Profile::new();
    profile.source();
    let id = profile.link(ID, ORIGIN);
    let state = ServerState::new(ServerConfig::new(&profile.root)).expect("state");
    let params = request(&state);
    assert!(rpc::dispatch(&state, METHOD, &params).is_err());
    let mut denied = params.clone();
    denied["consent"] = false.into();
    assert_eq!(
        rpc::terminal(&state, METHOD, &denied).expect_err("explicit consent"),
        "update.consent"
    );
    let mut forged = params.clone();
    forged["bookUrl"] = "https://elsewhere.example.test".into();
    assert_eq!(
        rpc::terminal(&state, METHOD, &forged).expect_err("no URL injection"),
        "update.invalid"
    );
    let checks = Cell::new(0);
    let stopped = rpc::terminal_with_cancel(&state, METHOD, &params, &|| {
        checks.set(checks.get() + 1);
        if checks.get() == 2 {
            assert_eq!(
                rpc::terminal(&state, METHOD, &params).expect_err("second caller"),
                "update.busy"
            );
        }
        checks.get() >= 4
    });
    assert_eq!(stopped.expect_err("cancel"), "catalog.cancelled");
    profile.assert_count(id, 1);
    let db = rusqlite::Connection::open(profile.db()).expect("fixture");
    db.execute(
        "UPDATE books SET link_revision=link_revision+1 WHERE id=?1",
        [id],
    )
    .expect("replace link");
    drop(db);
    let stale = rpc::terminal(&state, METHOD, &params).expect("per-book outcome");
    assert_eq!(stale["issue"], "conflict");
    profile.assert_count(id, 1);
    assert_eq!(
        rpc::terminal(&state, METHOD, &request(&state)).expect("retry")["added"],
        2
    );
    profile.assert_count(id, 3);
}
