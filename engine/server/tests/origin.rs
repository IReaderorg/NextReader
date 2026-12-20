//! Exercise the actual listener with an empty, isolated library. No browser,
//! external provider or installed application storage participates.
use nextreader_server::{
    LanIdentity, RunningServer, ServerConfig, ServerState, rpc::dispatch, start,
};
use std::io::{Read, Write};
use std::net::{Shutdown, SocketAddr, TcpStream};
use std::time::Duration;

struct Reply {
    status: u16,
    head: String,
    body: String,
}

impl Reply {
    fn header(&self, name: &str) -> Option<&str> {
        self.head
            .lines()
            .filter_map(|line| line.split_once(':'))
            .find(|(key, _)| key.eq_ignore_ascii_case(name))
            .map(|(_, value)| value.trim())
    }
}

fn send(addr: SocketAddr, request: &str) -> Reply {
    let mut client = TcpStream::connect(addr).expect("local server");
    client
        .set_read_timeout(Some(Duration::from_secs(4)))
        .expect("timeout");
    client.write_all(request.as_bytes()).expect("request");
    client.shutdown(Shutdown::Write).expect("sent");
    let mut response = String::new();
    client.read_to_string(&mut response).expect("reply");
    let (head, body) = response.split_once("\r\n\r\n").expect("headers");
    let status = head
        .split_ascii_whitespace()
        .nth(1)
        .expect("status")
        .parse()
        .expect("number");
    Reply {
        status,
        head: head.to_owned(),
        body: body.to_owned(),
    }
}

fn local() -> (tempfile::TempDir, RunningServer) {
    let dir = tempfile::tempdir().expect("private library");
    let mut config = ServerConfig::new(dir.path());
    config.bind = "127.0.0.1:0".to_owned();
    (dir, start(config).expect("loopback listener"))
}

fn rpc(addr: SocketAddr, host: &str, extra: &str, mime: &str) -> Reply {
    let payload = r#"{"method":"create_category","params":{"name":"isolated"}}"#;
    send(
        addr,
        &format!(
            "POST /rpc HTTP/1.1\r\nHost: {host}\r\n{extra}Content-Type: {mime}\r\nContent-Length: {}\r\n\r\n{payload}",
            payload.len()
        ),
    )
}

#[test]
fn private_reader_images_are_unavailable_to_lan_clients_even_at_dispatch() {
    let root = tempfile::tempdir().expect("private profile");
    let mut state = ServerState::new(ServerConfig::new(root.path())).expect("state");
    // Test the handler independently of the authenticated listener.
    state.config.lan = Some(LanIdentity {
        certificate: root.path().join("cert"),
        private_key: root.path().join("key"),
        client_ca: root.path().join("ca"),
    });
    for action in ["prepare", "selection", "read", "replace", "remove"] {
        assert_eq!(
            dispatch(
                &state,
                &format!("reader_paper_{action}"),
                &serde_json::Value::Null
            )
            .expect_err("no access"),
            "paper.unavailable"
        );
    }
    assert_eq!(std::fs::read_dir(root.path()).expect("profile").count(), 0);
}

#[test]
fn no_wildcard_and_cli_or_same_origin_calls_still_work() {
    let (_root, server) = local();
    let addr = server.addr;
    let health = send(
        addr,
        &format!("GET /health HTTP/1.1\r\nHost: {addr}\r\n\r\n"),
    );
    assert_eq!(health.status, 200);
    assert_eq!(health.header("access-control-allow-origin"), None);
    let local = rpc(
        addr,
        &addr.to_string(),
        &format!("Origin: http://{addr}\r\nSec-Fetch-Site: same-origin\r\n"),
        "application/json; charset=UTF-8",
    );
    assert_eq!(local.status, 200);
    assert!(local.body.contains(r#""ok":true"#));
    let host = format!("localhost:{}", addr.port());
    let response = send(
        addr,
        &format!("GET /health HTTP/1.1\r\nHost: {host}\r\nOrigin: http://{host}\r\n\r\n"),
    );
    assert_eq!(response.status, 200);
}

#[test]
fn foreign_or_opaque_origins_never_reach_dispatch_and_cannot_read_health() {
    let (root, server) = local();
    let addr = server.addr;
    for origin in [
        "https://elsewhere.invalid".to_owned(),
        "http://127.0.0.1:8080".to_owned(),
        format!("http://localhost:{}", addr.port()),
        format!("https://{addr}"),
        format!("http://{addr}@elsewhere.invalid"),
        format!("http://{addr}/"),
        "null".to_owned(),
    ] {
        let extra = format!("Origin: {origin}\r\n");
        let denied = rpc(addr, &addr.to_string(), &extra, "application/json");
        assert_eq!(denied.status, 403, "{origin}");
        assert_eq!(denied.header("access-control-allow-origin"), None);
        let health = send(
            addr,
            &format!("GET /health HTTP/1.1\r\nHost: {addr}\r\n{extra}\r\n"),
        );
        assert_eq!(health.status, 403);
        let preflight = send(
            addr,
            &format!(
                "OPTIONS /rpc HTTP/1.1\r\nHost: {addr}\r\n{extra}Access-Control-Request-Method: POST\r\n\r\n"
            ),
        );
        assert_eq!(preflight.status, 403);
    }
    assert!(!root.path().join("library.sqlite3").exists());
}

#[test]
fn matching_a_foreign_host_to_its_origin_does_not_make_it_local() {
    let (root, server) = local();
    let addr = server.addr;
    for host in [
        format!("elsewhere.invalid:{}", addr.port()),
        format!("127.0.0.1.elsewhere.invalid:{}", addr.port()),
        "127.0.0.1:1".to_owned(),
        format!("127.0.0.2:{}", addr.port()),
    ] {
        let denied = rpc(
            addr,
            &host,
            &format!("Origin: http://{host}\r\n"),
            "application/json",
        );
        assert_eq!(denied.status, 403);
        assert_eq!(
            send(addr, &format!("GET / HTTP/1.1\r\nHost: {host}\r\n\r\n")).status,
            403
        );
    }
    assert!(!root.path().join("library.sqlite3").exists());
}

#[test]
fn reject_browser_form_posts_ambiguous_headers_and_foreign_body_before_dispatch() {
    let (root, server) = local();
    let addr = server.addr;
    for mime in [
        "text/plain",
        "application/x-www-form-urlencoded",
        "multipart/form-data",
        "application/jsonx",
    ] {
        assert_eq!(rpc(addr, &addr.to_string(), "", mime).status, 415);
    }
    for extra in [
        format!("Host: {addr}\r\n"),
        format!("Origin: http://{addr}\r\nOrigin: http://{addr}\r\n"),
        " Origin: null\r\n".to_owned(),
        "Content-Type: text/plain\r\n".to_owned(),
        "Content-Length: 3\r\n".to_owned(),
        "Transfer-Encoding: chunked\r\n".to_owned(),
        "Sec-Fetch-Site: cross-site\r\n".to_owned(),
    ] {
        let response = rpc(addr, &addr.to_string(), &extra, "application/json");
        assert!(matches!(response.status, 400 | 403), "{extra:?}");
        assert_eq!(response.header("access-control-allow-origin"), None);
    }
    let missing = send(addr, "GET /health HTTP/1.1\r\n\r\n");
    assert_eq!(missing.status, 400);
    let rejected = send(
        addr,
        &format!(
            "POST /rpc HTTP/1.1\r\nHost: {addr}\r\nOrigin: null\r\nContent-Type: application/json\r\nContent-Length: 10000000\r\n\r\n"
        ),
    );
    assert_eq!(rejected.status, 403);
    assert!(!root.path().join("library.sqlite3").exists());
}

#[test]
fn only_the_explicit_exact_loopback_ui_is_allowed_to_preflight_and_call_rpc() {
    let data = tempfile::tempdir().expect("private library");
    let mut config = ServerConfig::new(data.path());
    config.bind = "localhost:0".into();
    config.allowed_origin = Some("http://localhost:8080".into());
    let server = start(config).expect("development server");
    let addr = server.addr;
    let allowed = "Origin: http://localhost:8080\r\nSec-Fetch-Site: cross-site\r\n";
    let response = send(
        addr,
        &format!(
            "OPTIONS /rpc HTTP/1.1\r\nHost: {addr}\r\n{allowed}Access-Control-Request-Method: POST\r\nAccess-Control-Request-Headers: Content-Type\r\n\r\n"
        ),
    );
    assert_eq!(response.status, 204);
    assert_eq!(
        response.header("access-control-allow-origin"),
        Some("http://localhost:8080")
    );
    assert_eq!(
        response.header("access-control-allow-headers"),
        Some("content-type")
    );
    assert!(
        response
            .header("vary")
            .is_some_and(|v| v.contains("Origin"))
    );
    let rpc_response = rpc(addr, &addr.to_string(), allowed, "application/json");
    assert_eq!(rpc_response.status, 200);
    assert_eq!(
        rpc_response.header("access-control-allow-origin"),
        Some("http://localhost:8080")
    );
    assert!(rpc_response.body.contains(r#""ok":true"#));
    for origin in [
        "https://localhost:8080",
        "http://localhost:8081",
        "http://127.0.0.1:8080",
        "http://localhost:8080.example.invalid",
    ] {
        let response = rpc(
            addr,
            &addr.to_string(),
            &format!("Origin: {origin}\r\n"),
            "application/json",
        );
        assert_eq!(response.status, 403);
        assert_eq!(response.header("access-control-allow-origin"), None);
    }
    for preflight in [
        "Access-Control-Request-Method: DELETE",
        "Access-Control-Request-Method: POST\r\nAccess-Control-Request-Headers: content-type, authorization",
    ] {
        let response = send(
            addr,
            &format!("OPTIONS /rpc HTTP/1.1\r\nHost: {addr}\r\n{allowed}{preflight}\r\n\r\n"),
        );
        assert_eq!(response.status, 403);
        assert_eq!(response.header("access-control-allow-origin"), None);
    }
}

#[test]
fn reject_wildcards_network_interfaces_and_ambiguous_configuration() {
    let data = tempfile::tempdir().expect("private library");
    let mut config = ServerConfig::new(data.path());
    for bind in [
        "0.0.0.0:0",
        "[::]:0",
        "anything.invalid:0",
        "localhost.example:0",
    ] {
        config.bind = bind.to_owned();
        assert!(start(config.clone()).is_err(), "{bind}");
    }
    config.bind = "127.0.0.1:0".into();
    for invalid in [
        "*",
        "null",
        "http://*",
        "http://localhost:8080/path",
        "http://localhost:8080/",
        "http://localhost:8080,https://evil.invalid",
        "https://evil.invalid",
        "http://localhost:0",
        "http://user@localhost:8080",
        "http://127.0.0.1:8080\r\nX-Test: value",
    ] {
        config.allowed_origin = Some(invalid.to_owned());
        assert!(start(config.clone()).is_err(), "{invalid}");
    }
    for valid in [
        "http://localhost:8080",
        "http://127.0.0.1:8080",
        "https://[::1]:8080",
    ] {
        config.allowed_origin = Some(valid.to_owned());
        assert!(start(config.clone()).is_ok(), "{valid}");
    }
}
