//! Exercise the real CLI and a private copy of the checkout tools. Never run SDK commands.
use serde_json::{Value, json};
use std::{
    fs,
    path::{Path, PathBuf},
    process::Command,
};

#[path = "checkout/architecture.rs"]
mod architecture;
#[path = "checkout/contracts.rs"]
mod contracts;

const BEFORE: &str = "11111111111111111111111111111111";
const AFTER: &str = "22222222222222222222222222222222";

struct Checkout {
    _home: tempfile::TempDir,
    project: PathBuf,
    caller: PathBuf,
}

impl Checkout {
    fn new() -> Self {
        let home = tempfile::tempdir().expect("private test folder");
        let project = home.path().join("checkout with spaces");
        let caller = home.path().join("elsewhere");
        fs::create_dir_all(&caller).expect("caller");
        for child in ["engine", "app", "tool/verification"] {
            fs::create_dir_all(project.join(child)).expect("checkout");
        }
        fs::write(project.join("engine/Cargo.toml"), "[workspace]\n").expect("engine");
        fs::write(project.join("app/pubspec.yaml"), "name: nextreader\n").expect("app");
        fs::write(
            caller.join("sitecustomize.py"),
            "open('profile-leak','w').close()",
        )
        .expect("untrusted module");
        Self {
            project: project.canonicalize().expect("canonical checkout"),
            caller,
            _home: home,
        }
    }

    fn tools(&self) {
        let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tool");
        for path in [
            "dev.py",
            "dev_metrics.py",
            "owned_files.py",
            "verification/__init__.py",
            "verification/ledger.py",
            "verification/resources.py",
        ] {
            fs::copy(source.join(path), self.project.join("tool").join(path)).expect("tool source");
        }
    }

    fn script(&self, source: &str) {
        fs::write(self.project.join("tool/dev.py"), source).expect("script");
    }

    fn call(&self, operation: &str, options: &[&str], code: i32) -> Value {
        let mut args = vec![
            operation,
            "--project",
            self.project.to_str().expect("project"),
        ];
        args.extend_from_slice(options);
        self.invoke(&args, code)
    }

    fn invoke(&self, args: &[&str], code: i32) -> Value {
        self.tool("metrics", args, code)
    }

    fn tool(&self, name: &str, args: &[&str], code: i32) -> Value {
        let private = self.caller.join("unopened");
        let out = Command::new(env!("CARGO_BIN_EXE_nextreader"))
            .current_dir(&self.caller)
            .env("NEXTREADER_DATA_DIR", &private)
            .env("NEXTREADER_DEV_HOME", &private)
            .env("PYTHONPATH", &self.caller)
            .env("NEXTREADER_SECRET", "private-string")
            .args(["--json", "dev", name])
            .args(args)
            .output()
            .expect("CLI");
        assert!(!private.exists());
        for root in [&self.project, &self.caller] {
            assert!(!root.join("profile-leak").exists());
        }
        for bytes in [&out.stdout, &out.stderr] {
            let text = String::from_utf8_lossy(bytes);
            for secret in ["private-string", "checkout with spaces", "sitecustomize.py"] {
                assert!(!text.contains(secret));
            }
        }
        assert_eq!(out.status.code(), Some(code));
        let mut body: Value = serde_json::from_slice(&out.stdout).expect("one JSON document");
        assert_eq!(body["version"], 1);
        assert_eq!(body["ok"], code == 0);
        body[if code == 0 { "result" } else { "error" }].take()
    }

    fn record(&self, key: &str, time: u64, digest: &str) {
        let folder = self.project.join(".local/verification/evidence");
        fs::create_dir_all(&folder).expect("ledger");
        let report = json!({
            "schemaVersion": 1, "owner": "nextreader.verification.v1", "runId": key,
            "recordedAtMs": if key == BEFORE {1_000} else {2_000}, "command":"verify",
            "status":"passed",
            "evidence":{"version":1,"revision":"a".repeat(40),"inputDigest":digest.repeat(64),
                        "environmentDigest":"c".repeat(64),"clean":true,"unchanged":true},
            "plans":[{"level":"feature","recipeDigest":"e".repeat(64),"elapsedMs":time,
                      "capacity":{"threads":4,"requested":2,"jobs":2,
                                  "availableMemoryMiB":null,"freeDiskMiB":1024},
                      "results":[{"id":"rust.test","status":"passed","exitCode":0,"startedMs":5,
                                  "elapsedMs":time - 5, "waitMs":5, "contended":false},
                                 {"id":"server.build","status":"passed","exitCode":0,"startedMs":0,
                                  "elapsedMs":4,"waitMs":0,"contended":false}]}],
        });
        fs::write(folder.join(format!("{key}.json")), report.to_string()).expect("synthetic run");
    }
}

#[test]
fn the_real_metrics_tool_reads_only_the_requested_project() {
    let c = Checkout::new();
    c.tools();
    assert_eq!(c.call("tests", &[], 0)["status"], "unavailable");
    let pair = ["--before", BEFORE, "--after", AFTER];
    assert_eq!(c.call("compare", &pair, 3)["code"], "not_found");
    c.record(BEFORE, 100, "b");
    c.record(AFTER, 50, "b");
    let tests = c.call("tests", &["--limit", "1"], 0);
    assert_eq!(tests["runs"][0]["runId"], AFTER);
    assert_eq!(tests["execution"]["totalMs"], 45);
    assert_eq!(c.call("builds", &[], 0)["execution"]["totalMs"], 8);
    let all = c.call("bottlenecks", &[], 0);
    assert_eq!(all["verification"]["totalMs"], 150);
    assert_eq!(all["readyWait"]["totalMs"], 10);
    let comparison = c.call("compare", &pair, 0);
    assert_eq!(comparison["speedup"], 2.0);
    assert_eq!(comparison["deltaMs"], -50);
    assert!(!c.project.join("tool/__pycache__").exists());

    c.record(AFTER, 50, "d");
    let issue = c.call("compare", &pair, 8);
    assert_eq!(issue["code"], "incompatible");
    assert_eq!(issue["details"]["reasons"][0], "differentInputs");
}

#[test]
fn no_discovery_or_execution_on_preview_or_invalid_requests() {
    let c = Checkout::new();
    c.script("open('ran','w').close()");
    assert_eq!(c.call("tests", &["--dry-run"], 0)["dryRun"], true);
    for args in [
        vec!["tests"],
        vec!["tests", "--project", "."],
        vec!["tests", "--project", "../checkout with spaces"],
        vec!["tests", "--script", "private-string.py"],
    ] {
        assert_eq!(c.invoke(&args, 2)["code"], "invalid_input");
    }
    for args in [
        vec!["--limit", "0"],
        vec!["--limit", "65"],
        vec!["--profile", "private-string"],
        vec!["--mode", "server"],
        vec!["--limit", "1 && private-string"],
        vec!["--", "private-string"],
    ] {
        assert_eq!(c.call("tests", &args, 2)["code"], "invalid_input");
    }
    for after in [BEFORE, "-c", "../private-string", "0000;private-string"] {
        let pair = ["--before", BEFORE, "--after", after];
        assert_eq!(c.call("compare", &pair, 2)["code"], "invalid_input");
    }
    assert!(!c.project.join("ran").exists());
    fs::hard_link(c.project.join("tool/dev.py"), c.caller.join("alias.py")).expect("alias");
    assert_eq!(c.call("builds", &[], 4)["code"], "permission");
    assert!(!c.project.join("ran").exists());
}

#[test]
fn rejects_forged_responses_and_discards_interpreter_diagnostics() {
    let c = Checkout::new();
    c.script(
        r#"import json, os, sys
assert 'NEXTREADER_SECRET' not in os.environ
assert 'PYTHONPATH' not in os.environ
assert sys.flags.ignore_environment and sys.flags.no_site and sys.flags.dont_write_bytecode
assert sys.argv[1:] == ['metrics','tests','--json','--limit','2']
print('private-string', file=sys.stderr)
print(json.dumps(dict(command='metrics', operation='tests', schemaVersion=1,
                      status='unavailable', reason='noHistory', runs=[],
                      limitations=['private-string'])))"#,
    );
    assert_eq!(
        c.call("tests", &["--limit", "2"], 0)["status"],
        "unavailable"
    );
    for script in [
        "print('private-string')",
        "print('{\"schemaVersion\":2,\"command\":\"metrics\",\"operation\":\"tests\"}')",
        "print('{\"schemaVersion\":1,\"command\":\"metrics\",\"operation\":\"tests\",\"status\":\"ok\"}')",
        "print('{\"schemaVersion\":1,\"command\":\"metrics\",\"operation\":\"tests\",\"status\":\"unavailable\",\"reason\":\"private-string\"}')",
        "print('{\"schemaVersion\":1,\"command\":\"metrics\",\"operation\":\"builds\",\"status\":\"unavailable\",\"reason\":\"noHistory\"}')",
    ] {
        c.script(script);
        assert_eq!(c.call("tests", &[], 9)["code"], "contract");
    }
}

#[test]
fn bounds_subprocess_output_and_deadline() {
    let c = Checkout::new();
    c.script("print('x' * 1048576)");
    assert_eq!(c.call("tests", &[], 2)["code"], "limit");
    c.script("import time; time.sleep(20)");
    assert_eq!(
        c.call("tests", &["--timeout", "100ms"], 124)["code"],
        "timeout"
    );
}
