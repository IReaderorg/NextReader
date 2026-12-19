use nextreader_engine::api;
use serde_json::Value;
use std::{
    fs,
    path::Path,
    process::{Command, Output},
};

fn cli(dir: &Path) -> Command {
    let mut command = Command::new(env!("CARGO_BIN_EXE_nextreader"));
    command
        .env("NEXTREADER_DATA_DIR", dir.join("ignored"))
        .env("NEXTREADER_DEV_HOME", dir.join("dev"))
        .env("NEXTREADER_TOKEN", "secret-marker")
        .current_dir(dir.parent().expect("arbitrary directory"))
        .arg("--data-dir")
        .arg(dir);
    command
}

fn json(run: Output, code: i32) -> Value {
    assert_eq!(run.status.code(), Some(code), "{run:?}");
    let out = String::from_utf8(run.stdout).expect("utf8");
    let err = String::from_utf8(run.stderr).expect("utf8");
    assert!(
        !format!("{out}{err}").contains("secret-marker"),
        "redaction"
    );
    assert_eq!(out.lines().count(), 1);
    let response: Value = serde_json::from_str(&out).expect("envelope");
    assert_eq!(response["version"], 1);
    assert_eq!(response["ok"], code == 0);
    assert!(response["command"].is_string());
    if code == 0 {
        assert!(response.get("result").is_some());
        assert!(response.get("error").is_none());
    } else {
        for key in ["code", "message", "hint"] {
            assert!(
                response["error"][key]
                    .as_str()
                    .is_some_and(|s| !s.is_empty())
            );
        }
        assert!(response.get("result").is_none());
    }
    response
}

fn run(dir: &Path, args: &[&str], code: i32) -> Value {
    let output = cli(dir).args(args).arg("--json").output().expect("run CLI");
    let response = json(output, code);
    assert!(
        !response
            .to_string()
            .contains(dir.file_name().expect("name").to_str().expect("utf8"))
    );
    response
}

#[test]
fn discovery_and_completions_are_independent_of_the_working_directory() {
    let home = tempfile::tempdir().expect("root");
    let data = home.path().join("unused");
    for (args, expected) in [
        (vec!["--help"], "doctor"),
        (vec!["--version"], env!("CARGO_PKG_VERSION")),
        (vec!["completion", "bash"], "nextreader"),
        (vec!["completion", "powershell"], "nextreader"),
        (vec!["completion", "fish"], "nextreader"),
        (vec!["completion", "zsh"], "nextreader"),
    ] {
        let output = cli(&data).args(args).output().expect("start");
        assert!(output.status.success());
        assert!(
            String::from_utf8(output.stdout)
                .expect("utf8")
                .contains(expected)
        );
    }
    assert_eq!(
        run(&data, &["--version"], 0)["result"]["version"],
        env!("CARGO_PKG_VERSION")
    );
    assert!(!data.exists());
}

#[test]
fn doctor_and_read_only_database_probes_never_initialize_storage() {
    let home = tempfile::tempdir().expect("root");
    let data = home.path().join("private-dir-marker");
    let status = run(&data, &["doctor"], 0);
    assert_eq!(status["result"]["database"]["status"], "missing");
    assert_eq!(status["result"]["authRequired"], false);
    assert_eq!(
        run(&data, &["database", "migration-status"], 0)["result"]["status"],
        "missing"
    );
    assert_eq!(
        run(&data, &["database", "verify"], 3)["error"]["code"],
        "not_found"
    );
    assert!(!data.exists());
    fs::create_dir(&data).expect("make");
    let db = data.join("library.sqlite3");
    fs::write(&db, b"secret-marker").expect("corrupt");
    assert_eq!(
        run(&data, &["database", "verify"], 6)["error"]["code"],
        "damaged"
    );
    assert_eq!(
        run(&data, &["database", "info"], 0)["result"]["status"],
        "damaged"
    );
    assert_eq!(fs::read(&db).expect("untouched"), b"secret-marker");
}

#[test]
fn diagnostics_report_counts_without_titles_or_configuration() {
    let work = tempfile::tempdir().expect("home");
    let data = work.path();
    let db = data
        .join("library.sqlite3")
        .to_str()
        .expect("path")
        .to_owned();
    api::create_category(db.clone(), "secret-marker".into(), None).expect("category");
    api::release_idle_library(db);
    fs::write(data.join("preferences.json"), "secret-marker").expect("legacy");
    let report = run(data, &["diagnostics"], 0);
    assert_eq!(report["result"]["database"]["counts"]["categories"], 1);
    assert_eq!(
        run(data, &["database", "verify"], 0)["result"]["status"],
        "healthy"
    );
    assert_eq!(
        fs::read_to_string(data.join("preferences.json")).expect("old"),
        "secret-marker"
    );
}

#[test]
fn strict_config_preview_persists_only_allowlisted_values_and_localizes() {
    let work = tempfile::tempdir().expect("home");
    let data = work.path().join("private-dir-marker");
    assert_eq!(
        run(&data, &["config", "get", "locale"], 0)["result"]["value"],
        "en"
    );
    assert_eq!(
        run(&data, &["--dry-run", "config", "set", "locale", "es"], 0)["result"]["dryRun"],
        true
    );
    assert!(!data.exists());
    run(&data, &["config", "set", "locale", "es"], 0);
    assert_eq!(run(&data, &["config", "list"], 0)["result"]["locale"], "es");
    let human = cli(&data)
        .args(["--no-color", "doctor"])
        .output()
        .expect("run");
    let text = String::from_utf8(human.stdout).expect("utf8");
    assert!(text.contains("Base de datos"), "{text}");
    assert!(text.contains("No disponible"), "{text}");
    assert!(!text.contains('\x1b'));
    for bad in [
        vec!["config", "set", "token", "secret-marker"],
        vec!["config", "set", "page-size", "0"],
        vec!["config", "get", "secret-marker"],
        vec!["secret-marker"],
        vec!["--timeout", "bogus", "doctor"],
    ] {
        assert_eq!(run(&data, &bad, 2)["error"]["code"], "invalid_input");
    }
    assert!(!data.join("library.sqlite3").exists());
    assert_eq!(
        run(&data, &["config", "get", "locale"], 0)["result"]["value"],
        "es"
    );
}

#[test]
fn quiet_json_is_one_envelope_and_local_mode_never_probes_another_database() {
    let home = tempfile::tempdir().expect("dir");
    let data = home.path().join("isolated");
    let result = cli(&data)
        .args(["--mode", "local", "--json", "doctor", "--quiet"])
        .output()
        .expect("quiet");
    assert!(result.stderr.is_empty());
    assert_eq!(json(result, 0)["result"]["mode"], "local");
    assert_eq!(
        run(&data, &["--mode", "server", "doctor"], 7)["error"]["code"],
        "unavailable"
    );
    assert!(!data.exists());
}

#[test]
fn corrupt_configuration_and_active_writers_are_never_overwritten() {
    let home = tempfile::tempdir().expect("home");
    let data = home.path();
    let lock = fs::File::create(data.join(".nextreader-cli.lock")).expect("lock file");
    lock.try_lock().expect("exclusive");
    let set = ["config", "set", "locale", "es"];
    assert_eq!(run(data, &set, 5)["error"]["code"], "busy");
    let config = data.join("nextreader-cli.v1.json");
    assert!(!config.exists());
    drop(lock);
    fs::write(&config, b"secret-marker").expect("old");
    assert_eq!(run(data, &set, 6)["error"]["code"], "damaged");
    assert_eq!(fs::read(config).expect("preserved"), b"secret-marker");
}

#[test]
fn changed_registration_does_not_send_a_body_or_fall_back_to_local() {
    use std::{
        io::{Read, Write},
        net::TcpListener,
        time::Duration,
    };
    let home = tempfile::tempdir().expect("home");
    let dir = home.path();
    let lease = fs::File::create(dir.join(".nextreader-server.lock")).expect("lease");
    lease.try_lock().expect("lock");
    let listener = TcpListener::bind("127.0.0.1:0").expect("listen");
    let forged = serde_json::json!({"address":listener.local_addr().expect("addr"),"instance":"a".repeat(32)});
    fs::write(dir.join(".nextreader-server.v1.json"), forged.to_string()).expect("record");
    let peer = std::thread::spawn(move || {
        let (mut stream, _) = listener.accept().expect("local");
        stream
            .set_read_timeout(Some(Duration::from_secs(5)))
            .expect("timeout");
        let mut data = Vec::new();
        while !data.ends_with(b"\r\n\r\n") && data.len() < 8192 {
            let mut next = [0];
            stream.read_exact(&mut next).expect("headers");
            data.push(next[0]);
        }
        stream
            .write_all(b"HTTP/1.1 100 Continue\r\nNextReader-Instance: stale\r\n\r\n")
            .expect("send");
        let mut body = Vec::new();
        stream.read_to_end(&mut body).expect("close");
        assert!(body.is_empty());
        assert!(!String::from_utf8_lossy(&data).contains(&"a".repeat(32)));
    });
    assert_eq!(run(dir, &["doctor"], 7)["error"]["code"], "unavailable");
    peer.join().expect("peer");
    drop(lease);
    assert_eq!(run(dir, &["doctor"], 0)["result"]["mode"], "local");
}
