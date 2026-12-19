use serde_json::Value;
use std::{
    io::{Read, Write},
    net::TcpListener,
    process::Command,
    thread,
};

const FILE: &str = concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm"
);

#[test]
fn legacy_commands_use_bounded_file_errors_and_keep_the_explicit_origin_harness() {
    let exe = env!("CARGO_BIN_EXE_nextreader-source");
    let inspect = Command::new(exe)
        .args(["inspect", FILE])
        .output()
        .expect("inspect");
    assert!(inspect.status.success());
    let report: Value = serde_json::from_slice(&inspect.stdout).expect("manifest");
    assert_eq!(report["manifest"]["id"], "test.fixture.novel");
    let missing = Command::new(exe)
        .args(["inspect", "absent-sensitive-example.wasm"])
        .output()
        .expect("invalid file");
    assert!(!missing.status.success());
    assert!(!String::from_utf8_lossy(&missing.stderr).contains("sensitive-example"));

    let listener = TcpListener::bind("127.0.0.1:0").expect("loopback");
    let origin = format!("http://{}", listener.local_addr().expect("address"));
    let worker = thread::spawn(move || {
        let (mut stream, _) = listener.accept().expect("request");
        let mut bytes = [0; 4096];
        let n = stream.read(&mut bytes).expect("read");
        assert!(String::from_utf8_lossy(&bytes[..n]).starts_with("GET /popular?page=1 "));
        let html = r#"<article class="book"><a class="link" href="/book/1"></a><h2>Fixture</h2></article>"#;
        write!(&mut stream,"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{html}",html.len()).expect("reply");
    });
    let popular = Command::new(exe)
        .args(["popular", FILE, &origin, "1"])
        .output()
        .expect("popular");
    assert!(popular.status.success());
    worker.join().expect("controlled server");
    let page: Value = serde_json::from_slice(&popular.stdout).expect("page");
    assert_eq!(page["books"][0]["title"], "Fixture");
}
