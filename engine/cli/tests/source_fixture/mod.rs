//! Real compiled module, controlled pages and an isolated CLI data directory.
use nextreader_source_host::{protocol::HostHttpResponse, repository::SourceInstaller};
use serde_json::Value;
use std::{path::Path, process::Command, time::Duration};

pub const ID: &str = "test.fixture.novel";
pub const ORIGIN: &str = "https://fixture.example.test";
pub const FILE: &str = concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm"
);

pub fn run(root: &Path, args: &[&str], code: i32) -> Value {
    let child = Command::new(env!("CARGO_BIN_EXE_nextreader"))
        .arg("--data-dir")
        .arg(root)
        .arg("--json")
        .env("NEXTREADER_DEV_HOME", root.join("unused"))
        .args(args)
        .output()
        .expect("run nextreader");
    for channel in [&child.stdout, &child.stderr] {
        let output = String::from_utf8_lossy(channel);
        assert!(!output.contains("sensitive-example"));
        assert!(!output.contains(&*root.to_string_lossy()));
    }
    let value: Value = serde_json::from_slice(&child.stdout).expect("one JSON document");
    assert_eq!(child.status.code(), Some(code), "{value}");
    assert_eq!(value["ok"], code == 0);
    value[if code == 0 { "result" } else { "error" }].clone()
}

pub fn install(root: &Path) {
    let info = run(
        root,
        &[
            "source",
            "install",
            FILE,
            "--approve-origin",
            ORIGIN,
            "--consent",
            "--yes",
        ],
        0,
    );
    assert_eq!(info["id"], ID);
}

pub fn cache(root: &Path, paths: &[(&str, &str)]) {
    let installer = SourceInstaller::new(root.join("wasm_sources"));
    let mut cache = installer.load_http_cache(ID);
    for &(path, html) in paths {
        let url = format!("{ORIGIN}{path}");
        cache.put_url(
            &url,
            &HostHttpResponse {
                status: 200,
                final_url: url.clone(),
                headers: Default::default(),
                body: html.to_owned(),
            },
            Duration::from_secs(3600),
        );
    }
    installer
        .save_http_cache(ID, &cache)
        .expect("save fixture pages");
}
