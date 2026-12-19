use super::{Case, TRANSLATE};
use serde_json::Value;
use std::{
    io::Write,
    net::TcpListener,
    process::Stdio,
    time::{Duration, Instant},
};

fn unopened(listener: &TcpListener) {
    listener.set_nonblocking(true).expect("bounded listener");
    assert!(matches!(listener.accept(),Err(e) if e.kind()==std::io::ErrorKind::WouldBlock));
}

#[test]
fn translation_rejects_bad_keys_and_can_abandon_an_unfinished_pipe() {
    let case = Case::new();
    case.seed();
    let listener = TcpListener::bind("127.0.0.1:0").expect("synthetic destination");
    case.translation(&format!(
        "http://{}",
        listener.local_addr().expect("assigned address")
    ));
    let args = [TRANSLATE, &["--key-stdin", "--consent"]].concat();
    assert_eq!(
        case.ok(&[&args[..], &["--dry-run"]].concat())["dryRun"],
        true
    );
    for input in ["bad-synthetic-key\t\n".to_owned(), "x".repeat(4097)] {
        assert_eq!(case.call(&args, Some(&input), 2)["code"], "invalid_input");
    }
    let mut child = case
        .command()
        .arg("--verbose")
        .arg("--data-dir")
        .arg(case.root())
        .args(&args)
        .args(["--timeout", "1s"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("translation");
    let mut pipe = child.stdin.take().expect("stdin");
    pipe.write_all(b"bad-synthetic-key")
        .expect("unfinished line");
    let deadline = Instant::now() + Duration::from_secs(8);
    while child.try_wait().expect("CLI status").is_none() {
        if Instant::now() >= deadline {
            let _ = child.kill();
            let _ = child.wait();
            panic!("translation waited for an open pipe past its deadline");
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    drop(pipe);
    let output = child.wait_with_output().expect("one complete response");
    assert_eq!(output.status.code(), Some(124));
    for bytes in [&output.stdout, &output.stderr] {
        assert!(!String::from_utf8_lossy(bytes).contains("bad-synthetic-key"));
    }
    let response: Value = serde_json::from_slice(&output.stdout).expect("single JSON document");
    assert_eq!(response["error"]["code"], "timeout");
    assert_eq!(case.ok(&["translation", "queue"])["total"], 0);
    unopened(&listener);
}

#[cfg(windows)]
#[test]
fn sync_dry_run_with_consent_never_registers_a_device_or_contacts_the_project() {
    use super::api;
    let case = Case::new();
    case.seed();
    let listener = TcpListener::bind("127.0.0.1:0").expect("synthetic destination");
    let revision = api::sync_config_load(case.db(), None)
        .expect("local configuration")
        .revision;
    api::sync_config_project(
        case.db(),
        revision,
        format!(
            "http://{}",
            listener.local_addr().expect("assigned address")
        ),
        Some("synthetic-public-key".to_owned()),
    )
    .expect("protected project");
    case.release_owner();
    let before = std::fs::read(case.db()).expect("fixture");
    let dry = [
        "sync",
        "run",
        "--library",
        "--include-manifest",
        "--consent",
        "--dry-run",
    ];
    let result = case.ok(&dry);
    assert_eq!(result["dryRun"], true);
    assert_eq!(result["includeManifest"], true);
    assert_eq!(case.ok(&["sync", "status"])["devices"], 0);
    let mut config = nextreader_server::ServerConfig::new(case.root());
    config.bind = "127.0.0.1:0".into();
    let server = nextreader_server::start(config).expect("reader server");
    assert_eq!(
        case.ok(&[&["--mode", "server"][..], &dry[..]].concat()),
        result
    );
    server.stop();
    assert_eq!(
        std::fs::read(case.db()).expect("unmodified library"),
        before
    );
    unopened(&listener);
}
