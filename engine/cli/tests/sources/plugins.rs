use super::source_fixture::run;
use serde_json::json;
use std::{fs, path::Path};

const ID: &str = "org.example.voice";

fn package(file: &Path, version: u32) -> String {
    let bytes = serde_json::to_vec(&json!({
        "id": ID, "name": "Ocean", "version": version, "abi": 1, "author": "Fixture",
        "description": "A test voice", "kind": "tts",
        "config": {
            "address": "https://voice.example.org", "apiName": "predict",
            "parameters": ["{text}", "{studio.voice}", "{studio.speed}"],
            "speaker": "en-US-AriaNeural", "language": "", "outputIndex": 0
        }
    }))
    .expect("encode");
    fs::write(file, &bytes).expect("package");
    nextreader_source_host::runtime::sha256_hex(&bytes)
}

#[test]
fn offline_review_rejects_replaced_bytes_before_creating_a_profile() {
    let tmp = tempfile::tempdir().expect("temp");
    let root = tmp.path().join("uninitialized");
    let file = tmp.path().join("sensitive-example.json");
    let path = file.to_str().expect("path");
    let digest = package(&file, 1);
    let info = run(&root, &["plugin", "inspect", path], 0);
    assert_eq!(info["id"], ID);
    assert_eq!(info["sha256"], digest);
    assert_eq!(info["origins"], json!(["https://voice.example.org"]));
    assert!(!info.to_string().contains("AriaNeural"));
    let args = [
        "plugin",
        "import",
        path,
        "--expect-sha256",
        &digest,
        "--revision",
        "0",
    ];
    let preview = run(&root, &[&args[..], &["--dry-run"]].concat(), 0);
    assert_eq!(preview["dryRun"], true);
    run(&root, &[&args[..], &["--yes"]].concat(), 4);
    run(&root, &[&args[..], &["--consent"]].concat(), 4);
    package(&file, 2);
    let result = run(&root, &[&args[..], &["--yes", "--consent"]].concat(), 5);
    assert_eq!(result["code"], "conflict");
    fs::write(&file, b"sensitive-example").expect("invalid package");
    run(&root, &["plugin", "inspect", path], 2);
    fs::File::create(&file)
        .expect("file")
        .set_len(32 * 1024 + 1)
        .expect("oversized");
    assert_eq!(run(&root, &["plugin", "inspect", path], 2)["code"], "limit");
    assert!(!root.exists());
}

#[test]
fn plugin_updates_respect_disabled_state_and_rollback_across_processes() {
    for mode in ["local", "server"] {
        lifecycle(mode);
    }
}

fn lifecycle(mode: &str) {
    let tmp = tempfile::tempdir().expect("temp");
    let root = tmp.path();
    let _server = (mode == "server").then(|| {
        let mut config = nextreader_server::ServerConfig::new(root.to_owned());
        config.bind = "127.0.0.1:0".into();
        nextreader_server::start(config).expect("loopback server")
    });
    let call = |args: &[&str], code| run(root, &[&["--mode", mode][..], args].concat(), code);
    let file = root.join("sensitive-example.json");
    let import = |version, revision| {
        call(
            &[
                "plugin",
                "import",
                file.to_str().expect("path"),
                "--expect-sha256",
                &package(&file, version),
                "--revision",
                revision,
                "--yes",
                "--consent",
            ],
            0,
        )
    };
    let change = |action, revision, flags: &[&str], code| {
        let args = ["plugin", action, ID, "--revision", revision];
        call(&[&args[..], flags].concat(), code)
    };
    let yes = &["--yes"];
    let approve = &["--yes", "--consent"];
    let list = || call(&["plugin", "list", "--page-size", "1"], 0);
    assert_eq!(list()["revision"], 0);
    assert_eq!(import(1, "0")["revision"], 1);
    assert_eq!(list()["items"][0]["enabled"], true);
    change("disable", "1", &[], 4);
    change("disable", "1", yes, 0);
    import(2, "2");
    let saved = list();
    assert_eq!(saved["items"][0]["enabled"], false);
    assert_eq!(saved["items"][0]["version"], 2);
    assert_eq!(saved["items"][0]["rollbackVersion"], 1);
    let next = call(&["plugin", "list", "--offset", "1"], 0);
    assert_eq!(next["total"], 1);
    assert_eq!(next["items"], json!([]));
    assert_eq!(next["revision"], 3);
    assert_eq!(change("remove", "2", yes, 5)["code"], "conflict");
    change("rollback", "3", yes, 4);
    change("rollback", "3", approve, 0);
    assert_eq!(list()["items"][0]["version"], 1);
    change("enable", "4", approve, 0);
    assert_eq!(list()["items"][0]["enabled"], true);
    change("remove", "5", yes, 0);
    let empty = list();
    assert_eq!(empty["revision"], 6);
    assert_eq!(empty["total"], 0);
}

#[test]
fn plugin_network_requires_explicit_review_and_never_echoes_a_catalog_url() {
    let tmp = tempfile::tempdir().expect("temp");
    let root = tmp.path();
    let url = "https://repo.example.org/sensitive-example/index.min.json";
    run(root, &["plugin", "catalog", url], 4);
    let private = format!("{url}?key=sensitive-example");
    run(root, &["plugin", "catalog", &private, "--dry-run"], 2);
    let cmd = [
        "plugin",
        "install",
        url,
        ID,
        "--revision",
        "0",
        "--expect-sha256",
    ];
    let dry = run(
        root,
        &[&cmd[..], &[&"a".repeat(64), "--dry-run"]].concat(),
        0,
    );
    assert_eq!(dry["requiresConsent"], true);
    run(root, &[&cmd[..], &[&"a".repeat(64), "--yes"]].concat(), 4);
    run(
        root,
        &[&cmd[..], &[&"A".repeat(64), "--dry-run"]].concat(),
        2,
    );
    assert_eq!(run(root, &["plugin", "list"], 0)["total"], 0);
}
