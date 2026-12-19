//! The server negotiates its own ephemeral endpoint. Only disposable data
//! crosses this real process and loopback HTTP boundary.
use nextreader_engine::{
    api,
    data::dev_fixture::{self, Recipe},
};
use nextreader_server::{ServerConfig, start};
use serde_json::Value;
use std::process::Command;

#[test]
fn cli_database_summary_agrees_with_a_live_server_on_the_selected_data_directory() {
    let dir = tempfile::tempdir().expect("private root");
    let recipe = Recipe::custom(2, 6, 1, 42).expect("recipe");
    dev_fixture::seed(dir.path(), recipe, || false).expect("fixture");
    let read = |mode: &str| {
        let response = Command::new(env!("CARGO_BIN_EXE_nextreader"))
            .args(["--mode", mode, "--data-dir"])
            .arg(dir.path())
            .args(["--json", "database", "info"])
            .output()
            .expect("CLI");
        assert!(response.status.success(), "{response:?}");
        let mut envelope: Value = serde_json::from_slice(&response.stdout).expect("JSON");
        assert_eq!(envelope["ok"], true);
        let result = envelope["result"].take();
        assert!(!result.to_string().contains("fixture.invalid"));
        assert!(!result.to_string().contains("before dawn"));
        result
    };
    let local = read("local");
    let mut config = ServerConfig::new(dir.path());
    config.bind = "127.0.0.1:0".to_owned();
    let server = start(config).expect("loopback server");
    assert_eq!(read("server"), local);
    // A real, healthy server without the selected launcher identity must fail
    // reuse. The same endpoint remains available for regular CLI calls.
    let probe = Command::new(env!("CARGO_BIN_EXE_nextreader"))
        .env(
            "NEXTREADER_EXPECT_WORKSPACE",
            format!("{}:{}", server.addr.port(), "1".repeat(64)),
        )
        .args(["--mode", "server", "--data-dir"])
        .arg(dir.path())
        .args(["--json", "doctor"])
        .output()
        .expect("workspace probe");
    assert!(!probe.status.success());
    let failure: Value = serde_json::from_slice(&probe.stdout).expect("JSON");
    assert_eq!(failure["error"]["code"], "unavailable");
    assert_eq!(read("server"), local);
    server.stop();
    api::release_idle_library(
        dir.path()
            .join("library.sqlite3")
            .to_str()
            .expect("path")
            .to_owned(),
    );
}
