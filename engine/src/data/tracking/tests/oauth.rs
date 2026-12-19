use super::*;
use Tracker::{AniList, Kitsu, MyAnimeList};
use std::io::{Read, Write};
use std::net::TcpStream;
use std::time::Duration;
use url::Url;

const MAL_AUTH: &str = "https://myanimelist.net";
const ANI_AUTH: &str = "https://anilist.co";
const ACCESS: &str =
    r#"{"access_token":"synthetic-tracker-session","refresh_token":"never-store"}"#;
const CLIENT: &str = "client-id";

fn callback(path: &str, query: &str, host: &str) -> String {
    let mut socket = TcpStream::connect("127.0.0.1:48652").expect("callback listener");
    socket
        .set_read_timeout(Some(Duration::from_secs(5)))
        .expect("timeout");
    write!(
        socket,
        "GET {path}?{query} HTTP/1.1\r\nHost: {host}\r\n\r\n"
    )
    .expect("send callback");
    let mut reply = String::new();
    socket.read_to_string(&mut reply).expect("reply");
    reply
}

#[test]
fn mal_binds_before_launch_checks_state_consumes_code_once_and_handles_cancel() {
    let (_dir, db) = library();
    let start = || authorize(&db, MyAnimeList, CLIENT, "Return to NextReader").expect("begin");
    let first = start();
    let id = first.attempt_id.expect("MAL attempt");
    assert_eq!(finish(&db, &id), Err("tracking.pending".into()));
    assert_eq!(finish("another", &id), Err("tracking.stale".into()));
    cancel(&db, &id).expect("cancel");
    assert_eq!(finish(&db, &id), Err("tracking.stale".into()));
    let abandoned = start();
    let stale_id = abandoned.attempt_id.expect("abandoned attempt");
    let params: HashMap<_, _> = Url::parse(&abandoned.url)
        .expect("url")
        .query_pairs()
        .into_owned()
        .collect();
    let state = &params["state"];
    assert!(
        callback(
            "/nextreader/mal",
            &format!("state={state}&code=abc"),
            "127.0.0.1:48652"
        )
        .starts_with("HTTP/1.1 200")
    );
    let from_ui = db.clone();
    let dismissed = stale_id.clone();
    let (result, _) = provider_with(
        MAL_AUTH,
        vec![json(ACCESS)],
        move || {
            cancel(&from_ui, &dismissed).expect("dismiss during HTTP");
        },
        || finish(&db, &stale_id),
    );
    assert_eq!(result, Err("tracking.stale".into()));
    assert!(!info(&db, MyAnimeList).connected);
    let next = start();
    let args: HashMap<_, _> = Url::parse(&next.url)
        .expect("url")
        .query_pairs()
        .into_owned()
        .collect();
    let id = next.attempt_id.expect("MAL attempt");
    assert_eq!(args["code_challenge_method"], "plain");
    assert_eq!(
        args["redirect_uri"],
        "http://127.0.0.1:48652/nextreader/mal"
    );
    let state = &args["state"];
    let host = "127.0.0.1:48652";
    let path = "/nextreader/mal";
    let code = format!("state={state}&code=abc");
    for (p, q, h) in [
        (path, "state=wrong&code=test", host),
        ("/", &code, host),
        (path, &code, "untrusted.example"),
        (path, &format!("{code}&state={state}"), host),
        (path, &format!("{code}&code=abc"), host),
        (path, &format!("{code}&error=denied"), host),
    ] {
        assert!(callback(p, q, h).starts_with("HTTP/1.1 400"));
        assert_eq!(finish(&db, &id), Err("tracking.pending".into()));
    }
    let reply = callback(path, &code, host);
    assert!(reply.ends_with("Return to NextReader"));
    assert!(!reply.contains(state));
    let ((result, api), grant) = provider(MAL_AUTH, vec![json(ACCESS)], || {
        provider(MAL, vec![json(r#"{"id":15,"name":"Reader"}"#)], || {
            finish(&db, &id)
        })
    });
    result.expect("exchange");
    assert!(grant[0].line.starts_with("POST /v1/oauth2/token "));
    assert_eq!(form(&grant[0])["code_verifier"], args["code_challenge"]);
    assert_eq!(form(&grant[0])["code"], "abc");
    assert!(!grant[0].headers.contains_key("authorization"));
    authenticated(&api);
    assert!(info(&db, MyAnimeList).connected);
    assert_eq!(finish(&db, &id), Err("tracking.stale".into()));
}

#[test]
fn anilist_pin_and_authorization_code_have_separate_destinations() {
    let (_dir, db) = library();
    assert_eq!(
        authorize(&db, AniList, "invalid", "reply").expect_err("client ID"),
        "tracking.rejected"
    );
    let pin = authorize(&db, AniList, "123", "reply").expect("PIN");
    assert!(pin.attempt_id.is_none());
    assert!(
        pin.url
            .starts_with("https://anilist.co/api/v2/oauth/authorize?")
    );
    let mut input = sign_in(AniList);
    input.method = TrackingMethod::AniListCode;
    input.client_id = "123".into();
    input.secret = " client-secret ".into();
    input.code = "temporary-code".into();
    let ((result, api), grant) = provider(ANI_AUTH, vec![json(ACCESS)], || {
        provider(
            ANILIST,
            vec![json(r#"{"data":{"Viewer":{"id":8,"name":"Viewer"}}}"#)],
            || connect(&db, input),
        )
    });
    result.expect("connect");
    assert_eq!(body(&grant[0])["client_secret"], "client-secret");
    assert_eq!(
        body(&grant[0])["redirect_uri"],
        "https://anilist.co/api/v2/oauth/pin"
    );
    authenticated(&api);
    let response = serde_json::to_string(&accounts(&db, None).expect("summary")).expect("json");
    for secret in [TOKEN, "temporary-code", "never-store", "client-secret"] {
        assert!(!response.contains(secret));
    }
}

#[test]
fn kitsu_password_and_refresh_never_replace_a_different_account() {
    let (_dir, db) = library();
    let mut input = sign_in(Kitsu);
    input.method = TrackingMethod::KitsuPassword;
    input.username = "  reader@example.test ".into();
    input.secret = "  password  ".into();
    let current = r#"{"data":[{"id":"u","attributes":{"name":"K"}}]}"#;
    let ((), rows) = provider(
        KITSU,
        vec![
            json(ACCESS),
            json(current),
            json(ACCESS),
            json(r#"{"data":[{"id":"different","attributes":{"name":"Other"}}]}"#),
            json(ACCESS),
            json(current),
        ],
        || {
            connect(&db, input).expect("sign in");
            let row = info(&db, Kitsu);
            let mut refresh = sign_in(Kitsu);
            refresh.method = TrackingMethod::Refresh;
            refresh.secret = "refresh-value".into();
            refresh.replace_revision = Some(row.revision.clone());
            assert_eq!(
                connect(&db, refresh.clone()),
                Err("tracking.conflict".into())
            );
            assert_eq!(info(&db, Kitsu).revision, row.revision);
            connect(&db, refresh).expect("refresh same identity");
            assert_ne!(info(&db, Kitsu).revision, row.revision);
        },
    );
    assert_eq!(form(&rows[0])["username"], "reader@example.test");
    assert_eq!(form(&rows[0])["password"], "  password  ");
    assert_eq!(form(&rows[2])["grant_type"], "refresh_token");
    assert_eq!(form(&rows[2])["refresh_token"], "refresh-value");
}

#[test]
fn mal_refresh_verifies_and_saves_without_returning_a_token() {
    let (_dir, db) = library();
    let mut input = sign_in(MyAnimeList);
    input.method = TrackingMethod::Refresh;
    input.client_id = CLIENT.into();
    input.secret = "refresh-value".into();
    let ((result, api), grant) = provider(MAL_AUTH, vec![json(ACCESS)], || {
        provider(MAL, vec![json(r#"{"id":15,"name":"Reader"}"#)], || {
            connect(&db, input)
        })
    });
    result.expect("refresh");
    assert_eq!(form(&grant[0])["grant_type"], "refresh_token");
    assert_eq!(form(&grant[0])["client_id"], CLIENT);
    authenticated(&api);
}
