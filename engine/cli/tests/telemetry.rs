//! Exercise the public trace contract through the binary and a real loopback server.
use nextreader_engine::{api, domain::Chapter};
use serde_json::Value;
use std::{fs, process::Command};

struct Profile(tempfile::TempDir);
impl Profile {
    fn new() -> Self {
        let profile = Self(tempfile::tempdir().expect("profile"));
        let db = profile
            .0
            .path()
            .join("library.sqlite3")
            .display()
            .to_string();
        api::save_book(
            db.clone(),
            "Private title".into(),
            "Private person".into(),
            vec![Chapter {
                title: "Private heading".into(),
                text: "Private body".into(),
            }],
        )
        .expect("fixture");
        api::release_idle_library(db);
        profile
    }
    fn run(&self, args: &[&str], exit: i32) -> Value {
        let output = Command::new(env!("CARGO_BIN_EXE_nextreader"))
            .current_dir(self.0.path())
            .arg("--data-dir")
            .arg(self.0.path())
            .args(["--quiet", "--json"])
            .args(args)
            .output()
            .expect("child");
        assert_eq!(output.status.code(), Some(exit), "{args:?} {output:?}");
        let result: Value = serde_json::from_slice(&output.stdout).expect("envelope");
        assert_eq!(result["ok"], exit == 0);
        assert!(output.stderr.is_empty());
        result
    }
}

#[test]
fn cross_process_traces_are_optional_bounded_private_and_correlated() {
    for server in [false, true] {
        let p = Profile::new();
        let recording = p.0.path().join(".nextreader.trace");
        let live = server.then(|| {
            let mut cfg = nextreader_server::ServerConfig::new(p.0.path());
            cfg.bind = "127.0.0.1:0".into();
            nextreader_server::start(cfg).expect("live server")
        });
        let result = p.run(&["library", "list"], 0);
        assert!(result.get("operationId").is_none());
        assert!(!recording.exists());
        p.run(
            &[
                "diagnostics",
                "configure",
                "--level",
                "detailed",
                "--dry-run",
            ],
            0,
        );
        assert!(!recording.exists());
        p.run(&["diagnostics", "configure", "--level", "detailed"], 0);
        let result = p.run(&["library", "search", "Private"], 0);
        let id = result["operationId"].as_str().expect("opaque id");
        assert_eq!(id.len(), 32);
        let trace = p.run(&["trace", "show", id], 0);
        let layers: Vec<_> = trace["result"]["events"]
            .as_array()
            .expect("events")
            .iter()
            .map(|event| {
                assert_eq!(event["id"], id);
                assert_eq!(event["success"], true);
                event["layer"].as_str().expect("layer")
            })
            .collect();
        for expected in ["cli", "engine", "database"] {
            assert!(layers.contains(&expected), "{layers:?}");
        }
        assert_eq!(layers.contains(&"http"), server);
        let failure = p.run(&["book", "info", "999"], 3);
        let id = failure["operationId"].as_str().expect("failed op");
        let trace = p.run(&["trace", "show", id], 0);
        assert!(
            trace["result"]["events"]
                .as_array()
                .expect("observations")
                .iter()
                .any(|event| event["layer"] == "cli" && event["error"] == "not_found")
        );
        p.run(&["trace", "show", "private-token"], 2);
        p.run(&["trace", "show", "0123456789abcdef0123456789abcdef"], 3);
        let workers = p.run(&["diagnostics", "workers"], 0);
        assert_eq!(workers["result"]["queuedChapters"], 0);
        let cache = p.run(&["diagnostics", "cache"], 0);
        assert_eq!(cache["result"]["sourceCacheFiles"], 0);
        let db = p.run(&["diagnostics", "database"], 0);
        assert_eq!(db["result"]["status"], "healthy");
        let perf = p.run(&["diagnostics", "performance"], 0);
        assert!(perf["result"]["eventCount"].as_u64().expect("count") > 0);
        assert_eq!(perf["result"]["level"], "detailed");
        p.run(&["diagnostics", "export", "--dry-run"], 0);
        let path = p.0.path().join("nextreader-diagnostics.json");
        assert!(!path.exists());
        p.run(&["diagnostics", "export"], 0);
        let raw = fs::read_to_string(&path).expect("report");
        let summary: Value = serde_json::from_str(&raw).expect("summary");
        assert_eq!(summary["version"], 1);
        assert_eq!(summary["diagnostics"]["database"]["counts"]["books"], 1);
        assert!(summary.get("events").is_none());
        assert!(!raw.contains(id));
        for text in [
            fs::read_to_string(&recording).expect("file"),
            raw,
            trace.to_string(),
        ] {
            for secret in [
                "Private",
                "private-token",
                "library.sqlite3",
                "http://",
                p.0.path()
                    .file_name()
                    .expect("name")
                    .to_str()
                    .expect("temporary path"),
            ] {
                assert!(!text.contains(secret), "private fields escaped");
            }
        }
        p.run(&["diagnostics", "export"], 5);
        p.run(&["diagnostics", "configure", "--level", "off"], 4);
        p.run(&["diagnostics", "configure", "--level", "off", "--yes"], 0);
        p.run(&["trace", "show", id], 3);
        assert!(
            p.run(&["book", "info", "1"], 0)
                .get("operationId")
                .is_none()
        );
        drop(live);
        api::release_idle_library(p.0.path().join("library.sqlite3").display().to_string());
    }
}

#[test]
fn malformed_record_and_locked_profile_cannot_change_results_or_disclose_values() {
    let p = Profile::new();
    let path = p.0.path().join(".nextreader.trace");
    fs::write(&path, "sensitive-token").expect("unrecognized");
    let list = p.run(&["library", "list"], 0);
    assert_eq!(list["result"]["total"], 1);
    let status = p.run(&["diagnostics", "performance"], 6);
    assert!(!status.to_string().contains("sensitive-token"));
    assert_eq!(fs::read_to_string(path).expect("intact"), "sensitive-token");
    fs::write(p.0.path().join("vault.json"), "sensitive-token").expect("locked");
    p.run(&["diagnostics", "configure", "--level", "detailed"], 4);
}
