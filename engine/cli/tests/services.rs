//! Only synthetic, disposable profile namespaces and loopback sockets.
use serde_json::Value;
use std::fs;
use std::{
    io::{Read, Write},
    net::{Ipv4Addr, SocketAddr, TcpStream},
    process::Command,
    time::{Duration, Instant},
};

struct Home(tempfile::TempDir);

impl Home {
    fn new() -> Self {
        Self(tempfile::tempdir().expect("private test home"))
    }

    fn command(&self, profile: &str) -> Command {
        let mut command = Command::new(env!("CARGO_BIN_EXE_nextreader"));
        command
            .current_dir(self.0.path())
            .env("NEXTREADER_DATA_DIR", self.0.path().join("do-not-open"))
            .env("NEXTREADER_DEV_HOME", self.0.path().join("dev"))
            .args(["--quiet", "--json", "--profile", profile, "dev", "services"]);
        command
    }

    fn call(&self, profile: &str, args: &[&str], exit: i32) -> Value {
        let output = self
            .command(profile)
            .args(args)
            .output()
            .expect("invoke CLI");
        assert_eq!(output.status.code(), Some(exit), "{args:?} {output:?}");
        assert!(!self.0.path().join("do-not-open").exists());
        for bytes in [&output.stdout, &output.stderr] {
            let text = String::from_utf8_lossy(bytes);
            for private in [
                "secret",
                "private-content",
                "synthetic-user-session",
                "controlPort",
                "token",
                self.0
                    .path()
                    .file_name()
                    .expect("home")
                    .to_str()
                    .expect("text"),
            ] {
                assert!(!text.contains(private), "private control data escaped");
            }
        }
        let mut envelope: Value = serde_json::from_slice(&output.stdout).expect("one CLI result");
        assert_eq!(envelope["ok"], exit == 0);
        envelope[if exit == 0 { "result" } else { "error" }].take()
    }

    fn start(&self, profile: &str, preset: &str) -> u16 {
        let result = self.call(
            profile,
            &["start", "--preset", preset, "--ttl-seconds", "15"],
            0,
        );
        assert_eq!(result["running"], true);
        assert_eq!(result["preset"], preset);
        assert_eq!(result["host"], "127.0.0.1");
        u16::try_from(result["port"].as_u64().expect("assigned port")).expect("port")
    }
}

impl Drop for Home {
    fn drop(&mut self) {
        if std::thread::panicking() {
            for name in ["first", "second"] {
                let _ = self.command(name).arg("stop").output();
            }
        }
    }
}

fn connect(port: u16) -> TcpStream {
    let addr = SocketAddr::from((Ipv4Addr::LOCALHOST, port));
    let stream = TcpStream::connect_timeout(&addr, Duration::from_secs(3)).expect("connect");
    stream
        .set_read_timeout(Some(Duration::from_secs(4)))
        .expect("timeout");
    stream
        .set_write_timeout(Some(Duration::from_secs(4)))
        .expect("timeout");
    stream
}

fn request(port: u16, method: &str, path: &str, headers: &str, body: &str) -> Vec<u8> {
    let mut stream = connect(port);
    write!(stream,"{method} {path} HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n{headers}Content-Length: {}\r\n\r\n{body}",body.len()).expect("write");
    let mut response = Vec::new();
    stream
        .take(256 * 1024)
        .read_to_end(&mut response)
        .expect("response");
    assert!(!String::from_utf8_lossy(&response).contains("private-content"));
    response
}

fn body(bytes: &[u8]) -> &[u8] {
    assert!(bytes.starts_with(b"HTTP/1.1 200 "));
    let head = bytes
        .windows(4)
        .position(|pair| pair == b"\r\n\r\n")
        .expect("header");
    &bytes[head + 4..]
}

#[test]
fn start_is_explicit_and_scopes_are_independent() {
    let home = Home::new();
    assert_eq!(home.call("first", &["status"], 0)["running"], false);
    assert_eq!(
        home.call("first", &["start", "--dry-run"], 0)["dryRun"],
        true
    );
    assert_eq!(
        home.call("first", &["start", "--ttl-seconds", "0"], 2)["code"],
        "invalid_input"
    );
    assert!(!home.0.path().join("dev").exists());
    let first = home.start("first", "success");
    let second = home.start("second", "rate-limit");
    assert_ne!(first, second);
    assert_eq!(
        home.call("first", &["start", "--ttl-seconds", "5"], 5)["code"],
        "busy"
    );
    assert!(request(second, "GET", "/popular", "", "").starts_with(b"HTTP/1.1 429 "));
    assert_eq!(
        home.call("first", &["stop", "--dry-run"], 0)["dryRun"],
        true
    );
    assert_eq!(home.call("first", &["status"], 0)["port"], first);
    assert!(request(first, "POST", "/stop", "", "").starts_with(b"HTTP/1.1 404 "));
    assert_eq!(home.call("first", &["status"], 0)["running"], true);
    assert_eq!(home.call("first", &["stop"], 0)["running"], false);
    assert_eq!(home.call("first", &["stop"], 0)["running"], false);
    assert!(
        !home
            .0
            .path()
            .join("dev/.services-first/active.json")
            .exists()
    );
    assert_eq!(home.call("second", &["status"], 0)["port"], second);
    home.call("second", &["stop"], 0);
}

#[test]
fn deterministic_provider_shapes_reject_foreign_credentials_and_never_echo_inputs() {
    let home = Home::new();
    let port = home.start("first", "success");
    let translate = request(
        port,
        "POST",
        "/translate",
        "",
        r#"{"q":["private-content","two"]}"#,
    );
    let response: Value = serde_json::from_slice(body(&translate)).expect("LibreTranslate");
    assert_eq!(
        response["translatedText"].as_array().expect("batch").len(),
        2
    );
    let audio = request(
        port,
        "POST",
        "/api/tts",
        "",
        r#"{"text":"private-content"}"#,
    );
    assert!(body(&audio).starts_with(b"RIFF"));
    assert!(
        String::from_utf8_lossy(body(&request(port, "GET", "/popular?page=1", "", "")))
            .contains("article")
    );
    let rejected = request(
        port,
        "GET",
        "/drive/v3/files",
        "Authorization: Bearer private-content\r\n",
        "",
    );
    assert!(rejected.starts_with(b"HTTP/1.1 401 "));
    let api_key = "apikey: synthetic-public-key\r\n";
    let refresh = request(
        port,
        "POST",
        "/auth/v1/token?grant_type=refresh_token",
        api_key,
        r#"{"refresh_token":"synthetic-refresh"}"#,
    );
    let session: Value = serde_json::from_slice(body(&refresh)).expect("auth refresh");
    assert_eq!(session["access_token"], "synthetic-user-session");
    let bearer = "Authorization: Bearer synthetic-user-session\r\n";
    for (route, key) in [("/drive/v3/files", "files"), ("/v2/users/@me", "name")] {
        let reply = request(port, "GET", route, bearer, "");
        let value: Value = serde_json::from_slice(body(&reply)).expect("authorized provider");
        assert!(value.get(key).is_some());
    }
    let signed = format!("{api_key}{bearer}");
    assert_eq!(
        body(&request(
            port,
            "GET",
            "/rest/v1/reading_progress",
            &signed,
            ""
        )),
        b"[]"
    );
    let profiles = request(port, "GET", "/rest/v1/profiles", &signed, "");
    let profile: Value = serde_json::from_slice(body(&profiles)).expect("community");
    assert!(profile[0]["id"].is_string());
    let split = request(port, "GET", "/popular", "Content-Length: 1\r\n", "");
    assert!(split.starts_with(b"HTTP/1.1 400 "));
    let origin = request(
        port,
        "GET",
        "/popular",
        "Origin: https://unrelated.invalid\r\n",
        "",
    );
    assert!(origin.starts_with(b"HTTP/1.1 403 "));
    home.call("first", &["stop"], 0);
}

#[test]
fn preset_responses_include_distinct_failures_and_bounded_truncation() {
    let home = Home::new();
    for (preset, status) in [
        ("slow", 200),
        ("failure", 500),
        ("conflict", 409),
        ("auth-rejected", 401),
        ("gateway-timeout", 504),
        ("invalid-json", 200),
        ("invalid-content-type", 200),
        ("unexpected-fields", 200),
        ("partial", 206),
        ("interrupted", 200),
    ] {
        let port = home.start("first", preset);
        let wire = request(port, "POST", "/translate", "", r#"{"q":["one"]}"#);
        let text = std::str::from_utf8(&wire).expect("HTTP text");
        let (head, content) = text.split_once("\r\n\r\n").expect("framed body");
        assert!(head.starts_with(&format!("HTTP/1.1 {status} ")), "{preset}");
        let advertised = head
            .lines()
            .find_map(|line| line.strip_prefix("Content-Length: "))
            .expect("size")
            .parse::<usize>()
            .expect("size");
        assert_eq!(advertised != content.len(), preset == "interrupted");
        match preset {
            "invalid-json" => assert!(serde_json::from_str::<Value>(content).is_err()),
            "invalid-content-type" => assert!(head.contains("Content-Type: text/plain")),
            "unexpected-fields" => assert!(content.contains("futureField")),
            "partial" => assert!(head.contains("Content-Range: bytes 0-")),
            "interrupted" => assert!(advertised > content.len()),
            _ => {}
        }
        home.call("first", &["stop"], 0);
    }
    let port = home.start("first", "offline");
    let mut client = connect(port);
    match client.read(&mut [0; 1]) {
        Ok(0) => {}
        Err(error)
            if matches!(
                error.kind(),
                std::io::ErrorKind::ConnectionReset | std::io::ErrorKind::ConnectionAborted
            ) => {}
        _ => panic!("offline peer should close without an HTTP response"),
    }
    home.call("first", &["stop"], 0);
}

#[test]
fn retry_is_per_instance_and_timeout_does_not_block_control() {
    let home = Home::new();
    let port = home.start("first", "retryable");
    assert!(request(port, "GET", "/popular", "", "").starts_with(b"HTTP/1.1 503 "));
    assert!(request(port, "GET", "/popular", "", "").starts_with(b"HTTP/1.1 200 "));
    home.call("first", &["stop"], 0);
    let port = home.start("first", "timeout");
    let mut stalled = connect(port);
    write!(
        stalled,
        "GET /popular HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n\r\n"
    )
    .expect("send");
    assert_eq!(home.call("first", &["status"], 0)["running"], true);
    assert_eq!(home.call("first", &["stop"], 0)["running"], false);
}

#[test]
fn foreign_control_data_is_preserved_and_idle_services_expire() {
    let home = Home::new();
    let command = ["start", "--ttl-seconds", "1"];
    assert_eq!(home.call("first", &command, 0)["running"], true);
    let deadline = Instant::now() + Duration::from_secs(8);
    while home.call("first", &["status"], 0)["running"] == true {
        assert!(Instant::now() < deadline, "service did not expire");
        std::thread::sleep(Duration::from_millis(100));
    }
    let foreign = home.0.path().join("dev/.services-second");
    fs::create_dir(&foreign).expect("foreign folder");
    let file = foreign.join("active.json");
    fs::write(&file, b"private-content").expect("unrelated");
    assert_eq!(
        home.call("second", &["start", "--ttl-seconds", "5"], 4)["code"],
        "permission"
    );
    assert_eq!(fs::read(file).expect("untouched"), b"private-content");
}

#[test]
fn existing_speech_clients_decode_real_pcm_and_compiled_wasm_reads_the_same_server() {
    use nextreader_engine::{
        data::speech_service,
        domain::speech_service::{SpeechProvider as Kind, SpeechServer},
    };
    use nextreader_source_host::{
        http::UreqTransport,
        policy::NetworkPolicy,
        runtime::{SourceContext, WasmSourceHost},
        webview::UnavailableWebView,
    };
    use std::{path::Path, sync::Arc};
    let home = Home::new();
    let port = home.start("first", "success");
    let base = format!("http://127.0.0.1:{port}");
    for kind in [Kind::Coqui, Kind::Piper, Kind::Openai] {
        let server = SpeechServer {
            kind,
            address: base.clone(),
            speaker: String::new(),
            language: String::new(),
            model: String::new(),
            speed: 1.0,
            api_name: String::new(),
            parameters: String::new(),
            output_index: 0,
            legacy: false,
        };
        let sample = speech_service::probe(
            server,
            "A small boat.".into(),
            true,
            format!("service-{kind:?}"),
        )
        .expect("validated audio");
        assert_eq!(
            (sample.channels, sample.sample_rate, sample.bytes),
            (1, 16_000, 3244)
        );
    }
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join(
        "../source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm",
    );
    let wasm = fs::read(path).expect("build the existing fixture_novel first");
    let host = WasmSourceHost::new(Arc::new(UreqTransport::new()), Arc::new(UnavailableWebView));
    let mut strict = SourceContext::new(NetworkPolicy::strict(vec![base.clone()]));
    strict.settings.insert("base_url".into(), base.clone());
    assert!(
        host.book_list(&wasm, "popular", 1, vec![], &mut strict)
            .is_err()
    );
    let mut local = SourceContext::new(NetworkPolicy::for_local_test(vec![base.clone()]));
    local.settings.insert("base_url".into(), base);
    let list = host
        .book_list(&wasm, "popular", 1, vec![], &mut local)
        .expect("fixture listing");
    assert_eq!(list.books[0].title, "Starlight Harbor");
    let details = host
        .book_details(&wasm, "/book/starlight", &mut local)
        .expect("details");
    assert_eq!(details.title, list.books[0].title);
    let chapters = host
        .chapters(&wasm, "/book/starlight", Some(1), &mut local)
        .expect("chapters");
    assert_eq!(chapters.chapters.len(), 1);
    let pages = host
        .chapter_content(&wasm, "/chapter/1", &mut local)
        .expect("content");
    assert_eq!(pages.len(), 1);
    home.call("first", &["stop"], 0);
}

#[test]
fn worker_requires_valid_private_handoff_and_rejects_anonymous_control() {
    let home = Home::new();
    // Command::output closes stdin. A hidden worker invocation alone cannot
    // reserve a namespace, bind a socket or activate a service.
    home.call("first", &["worker"], 4);
    assert!(!home.0.path().join("dev").exists());
    let port = home.start("first", "success");
    let path = home.0.path().join("dev/.services-first/active.json");
    let record: Value =
        serde_json::from_slice(&fs::read(&path).expect("active marker")).expect("private marker");
    let private =
        u16::try_from(record["control_port"].as_u64().expect("private port")).expect("port");
    assert_ne!(private, port);
    let mut stream = connect(private);
    stream.read_exact(&mut [0; 16]).expect("proof");
    let mut frame = [0u8; 33];
    frame[0] = 3; // Stop opcode, invalid capability.
    stream.write_all(&frame).expect("frame");
    assert_eq!(stream.read(&mut [0; 1]).expect("closed"), 0);
    assert_eq!(home.call("first", &["status"], 0)["port"], port);
    home.call("first", &["stop"], 0);
    // An abandoned record cannot redirect the CLI to a recycled port.
    fs::write(&path, record.to_string()).expect("abandoned marker");
    assert_eq!(home.call("first", &["status"], 0)["running"], false);
    home.start("first", "success");
    home.call("first", &["stop"], 0);
    assert!(!path.exists());
}

#[test]
fn rejected_auth_refresh_does_not_change_the_expired_preset() {
    let home = Home::new();
    let port = home.start("first", "expired");
    let bearer = "Authorization: Bearer synthetic-user-session\r\n";
    let key = "apikey: synthetic-public-key\r\n";
    let path = "/auth/v1/token?grant_type=refresh_token";
    for _ in 0..2 {
        assert!(request(port, "GET", "/v2/users/@me", bearer, "").starts_with(b"HTTP/1.1 401 "));
        assert!(
            request(
                port,
                "POST",
                path,
                key,
                r#"{"refresh_token":"private-content"}"#
            )
            .starts_with(b"HTTP/1.1 401 ")
        );
    }
    assert!(
        request(
            port,
            "POST",
            path,
            key,
            r#"{"refresh_token":"synthetic-refresh"}"#
        )
        .starts_with(b"HTTP/1.1 200 ")
    );
    assert!(request(port, "GET", "/v2/users/@me", bearer, "").starts_with(b"HTTP/1.1 200 "));
    home.call("first", &["stop"], 0);
}
