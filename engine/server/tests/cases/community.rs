//! Exercise the browser boundary against a real, local project. No external
//! credentials or network services are needed.
#[cfg(target_os = "windows")]
use super::rpc_ok;
use super::{TestServer, rpc_err};
use serde_json::json;

#[cfg(target_os = "windows")]
#[test]
fn community_uses_the_library_project_and_keeps_login_tokens_private() {
    use serde_json::Value;
    use std::io::{BufRead, BufReader, Read, Write};
    use std::net::TcpListener;
    use std::time::Duration;
    let server = TestServer::start();
    let addr = server.addr();
    let provider = TcpListener::bind("127.0.0.1:0").expect("local provider");
    provider.set_nonblocking(true).expect("poll provider");
    let origin = format!("http://{}", provider.local_addr().expect("address"));
    let fixture = std::thread::spawn(move || {
        let mut routes = Vec::new();
        loop {
            let mut socket = super::accept_provider(
                &provider,
                std::time::Instant::now() + Duration::from_secs(10),
            );
            let mut reader = BufReader::new(&mut socket);
            let mut first = String::new();
            reader.read_line(&mut first).expect("request");
            let path = first
                .split_whitespace()
                .nth(1)
                .expect("path")
                .split('?')
                .next()
                .expect("route");
            let mut headers = String::new();
            loop {
                let mut line = String::new();
                assert_ne!(reader.read_line(&mut line).expect("header"), 0);
                if line.trim().is_empty() {
                    break;
                }
                headers.push_str(&line.to_ascii_lowercase());
            }
            assert!(headers.contains("apikey: fixture-public"));
            let length = headers
                .lines()
                .find_map(|line| line.strip_prefix("content-length: "))
                .unwrap_or("0")
                .parse::<usize>()
                .expect("length");
            assert!(length <= 4096);
            let mut body = vec![0; length];
            reader.read_exact(&mut body).expect("request body");
            if path != "/auth/v1/token" {
                assert!(headers.contains("authorization: bearer sample-private"));
            }
            let reply=match path {
                "/auth/v1/token"=>{
                    assert_eq!(serde_json::from_slice::<Value>(&body).expect("login")["email"],"demo@example.test");
                    json!({"access_token":"sample-private","refresh_token":"sample-renewal","expires_in":3600,"user":{"id":"reader-7","email":"demo@example.test"}})
                }
                "/rest/v1/users"=>json!([{"id":"reader-7","display_name":"Núria","level":4,"is_admin":true}]),
                "/rest/v1/rpc/is_user_admin"=>json!(false),
                "/rest/v1/rpc/get_user_badges"=>json!([]),
                "/rest/v1/user_titles"=>{
                    assert!(first.starts_with("GET "));
                    assert!(first.contains("user_id=eq.reader-7"));
                    assert!(first.contains("is_active=eq.true"));
                    json!([{"user_id":"reader-7","title_id":"title_wanderer","title_name":"Wanderer","rarity":"rare","is_active":true}])
                }
                "/rest/v1/leaderboard"=>json!([]),
                "/rest/v1/community_books"=>json!([{"id":"story","title":"A Winter Passage"}]),
                "/auth/v1/logout"=>json!({}),
                _=>panic!("unexpected project route {path}"),
            }.to_string();
            write!(socket,"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{reply}",reply.len()).expect("reply");
            routes.push(path.to_owned());
            if path == "/auth/v1/logout" {
                return routes;
            }
        }
    });
    let config = rpc_ok(addr, "sync_config_load", json!({}));
    let project = rpc_ok(
        addr,
        "sync_config_project",
        json!({"url":origin,"anonKey":"fixture-public","revision":config["revision"]}),
    );
    let login = json!({"email":"demo@example.test","password":"fixture-password","username":""});
    let profile = rpc_ok(
        addr,
        "community_sign_in",
        json!({"input":login,"db":"ignored"}),
    );
    assert_eq!(profile["effectiveName"], "Núria");
    assert_eq!(profile["isAdmin"], false);
    assert_eq!(profile["activeTitleId"], "title_wanderer");
    assert_eq!(profile["activeTitleName"], "Wanderer");
    for secret in [
        "sample-private",
        "sample-renewal",
        "fixture-password",
        "fixture-public",
    ] {
        assert!(!profile.to_string().contains(secret));
    }
    let read = json!({"forceRefresh":false});
    assert_eq!(rpc_ok(addr, "community_profile", read.clone()), profile);
    let stories = rpc_ok(addr, "community_books", json!({"query":"winter","limit":5}));
    assert_eq!(stories[0]["id"], "story");
    for method in [
        "cloud_sync_configured_queue",
        "cloud_sync_configured_library",
    ] {
        let mut request = json!({"revision":0,"configRevision":project["revision"],"approvedUrl":"https://other.example.test","includeManifest":true});
        assert_eq!(rpc_err(addr, method, request.clone()), "cloud.config");
        request["configRevision"] = config["revision"].clone();
        request["approvedUrl"] = json!(origin);
        assert_eq!(rpc_err(addr, method, request), "cloud.stale");
    }
    rpc_ok(addr, "community_sign_out", json!({}));
    assert!(rpc_ok(addr, "community_profile", read).is_null());
    let routes = fixture.join().expect("provider");
    assert_eq!(routes.iter().filter(|s| *s == "/rest/v1/users").count(), 1);
    assert_eq!(
        routes
            .iter()
            .filter(|s| *s == "/rest/v1/user_titles")
            .count(),
        1
    );
}

#[test]
fn unavailable_vault_only_blocks_private_community_methods() {
    let server = TestServer::start();
    let vault = server.data_dir().join("vault.json");
    let original = b"NRDPAPI1invalid";
    std::fs::write(&vault, original).expect("blocked vault");
    let addr = server.addr();
    assert_eq!(
        rpc_err(addr, "community_profile", json!({"forceRefresh":false})),
        "community.storage"
    );
    for method in ["community_achievements", "community_books"] {
        assert_eq!(
            rpc_err(addr, method, json!({"limit":5})),
            "community.unconfigured"
        );
    }
    assert_eq!(std::fs::read(vault).expect("vault unchanged"), original);
}

#[cfg(target_os = "windows")]
#[test]
fn community_validates_consent_limits_and_typed_payloads_offline() {
    let server = TestServer::start();
    let addr = server.addr();
    for (method, params, error) in [
        (
            "community_sign_in",
            json!({"input":{"email":"a@example.test","password":"ignored","username":"","token":"injected"}}),
            "community.rejected",
        ),
        (
            "community_books",
            json!({"limit":201}),
            "community.rejected",
        ),
        (
            "community_profile",
            json!({"forceRefresh":"true"}),
            "community.rejected",
        ),
        (
            "community_sync_reading_stats",
            json!({"today":20260705,"approved":false}),
            "community.consent",
        ),
        (
            "community_sign_in",
            json!({"input":{"email":"a@example.test","password":"fixture-password","username":""}}),
            "community.unconfigured",
        ),
    ] {
        assert_eq!(rpc_err(addr, method, params), error, "{method}");
    }
}
