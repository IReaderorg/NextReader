//! Loopback-only provider tests. TLS policy is unchanged outside this test thread.
use super::{
    apply, begin, configure, delete, discard, exchange, list, preview, refresh, save_token, upload,
};
use crate::domain::cloud_sync::CloudSyncState;
use crate::{
    api,
    data::{
        backup, cloud_sync,
        service_fixture::{Reply, json, provider, provider_with},
    },
    domain::Chapter,
};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::io::{Read, Write};
use std::net::TcpStream;
use std::time::Duration;
use url::Url;

fn library() -> (tempfile::TempDir, String, i64) {
    let dir = tempfile::tempdir().expect("private library");
    let db = dir.path().join("test.sqlite3").display().to_string();
    let state = cloud_sync::load(&db, "windows".to_owned()).expect("cloud state");
    (dir, db, state.revision)
}

fn authorize(db: &str, revision: i64) -> CloudSyncState {
    save_token(db, "access", Some("refresh"), revision).expect("session")
}

#[test]
fn browser_receipt_verifies_state_and_exchanges_a_matching_pkce_proof_once() {
    let (_root, db, revision) = library();
    let configured = configure(
        &db,
        "client.apps.googleusercontent.com",
        "Example",
        revision,
    )
    .expect("client");
    let auth = begin(&db, configured.revision, "Volver a la aplicación").expect("authorize");
    let args: HashMap<_, _> = Url::parse(&auth.url)
        .expect("url")
        .query_pairs()
        .into_owned()
        .collect();
    let origin = args["redirect_uri"]
        .trim_start_matches("http://")
        .trim_end_matches('/');
    let send = |state: &str| {
        let mut stream = TcpStream::connect(origin).expect("callback");
        stream
            .set_read_timeout(Some(Duration::from_secs(5)))
            .expect("timeout");
        write!(
            stream,
            "GET /?code=fixture&state={state} HTTP/1.1\r\nHost: {origin}\r\n\r\n"
        )
        .expect("request");
        let mut reply = String::new();
        stream.read_to_string(&mut reply).expect("reader");
        reply
    };
    assert!(!send("invalid").contains("Volver"));
    assert!(send(&args["state"]).contains("Volver a la aplicación"));
    let (session, requests) = provider(
        "https://oauth2.googleapis.com",
        vec![json(
            r#"{"access_token":"access","refresh_token":"refresh","expires_in":3600}"#,
        )],
        || exchange(&db, "", Some("optional"), auth.state.revision),
    );
    let connected = session.expect("connected");
    assert!(connected.drive.connected && !connected.drive.pending);
    let form: HashMap<_, _> = url::form_urlencoded::parse(&requests[0].bytes)
        .into_owned()
        .collect();
    assert_eq!(form["code"], "fixture");
    assert_eq!(form["redirect_uri"], args["redirect_uri"]);
    assert_eq!(
        URL_SAFE_NO_PAD.encode(Sha256::digest(form["code_verifier"].as_bytes())),
        args["code_challenge"]
    );
    assert!(exchange(&db, "", None, connected.revision).is_err());
}

#[test]
fn metadata_is_paginated_and_only_private_backups_are_eligible_for_deletion() {
    let (_root, db, rev) = library();
    authorize(&db, rev);
    let (result, requests) = provider(
        "https://www.googleapis.com",
        vec![
            json(
                r#"{"files":[{"id":"first","name":"First.nrb"},{"id":"other","name":"file.txt"}],"nextPageToken":"next"}"#,
            ),
            json(r#"{"files":[{"id":"last","name":"Last.nrb"}]}"#),
        ],
        || list(&db),
    );
    assert_eq!(
        result
            .expect("listed")
            .iter()
            .map(|f| f.id.as_str())
            .collect::<Vec<_>>(),
        ["first", "last"]
    );
    assert!(requests[0].line.contains("spaces=appDataFolder"));
    assert!(requests[1].line.contains("pageToken=next"));
    assert_eq!(requests[0].headers["authorization"], "Bearer access");
    let public = json(r#"{"id":"first","name":"First.nrb","spaces":["drive"],"trashed":false}"#);
    let (denied, req) = provider("https://www.googleapis.com", vec![public], || {
        delete(&db, "first")
    });
    assert!(denied.is_err());
    assert!(req[0].line.starts_with("GET "));
    let private =
        json(r#"{"id":"first","name":"First.nrb","spaces":["appDataFolder"],"trashed":false}"#);
    let (deleted, req) = provider(
        "https://www.googleapis.com",
        vec![private, Reply(204, Vec::new(), None)],
        || delete(&db, "first"),
    );
    deleted.expect("deleted");
    assert!(req[1].line.starts_with("DELETE /drive/v3/files/first "));
}

#[test]
fn preview_does_not_commit_and_approval_uses_the_same_downloaded_file_once() {
    let (_root, db, rev) = library();
    authorize(&db, rev);
    let book = api::save_book(
        db.clone(),
        "Tale".into(),
        "Author".into(),
        vec![Chapter {
            title: "One".into(),
            text: "Original".into(),
        }],
    )
    .expect("book");
    let mut bytes = Vec::new();
    backup::export_file(&db)
        .expect("snapshot")
        .read_to_end(&mut bytes)
        .expect("archive");
    api::remove_book(db.clone(), book.id).expect("empty library");
    let load = |key: &str| {
        let metadata = json(&format!(
            r#"{{"id":"book","name":"Backup.nrb","spaces":["appDataFolder"],"trashed":false,"size":"{}"}}"#,
            bytes.len()
        ));
        provider(
            "https://www.googleapis.com",
            vec![metadata, Reply(200, bytes.clone(), None)],
            || preview(&db, "book", key),
        )
    };
    let second = load("two").0.expect("parallel preview");
    let (loaded, req) = load("one");
    assert!(req[1].line.contains("alt=media"));
    let checked = loaded.expect("preview");
    assert_eq!(checked.report.added, 1);
    let (_other, other, _) = library();
    assert!(apply(&other, &checked.token).is_err());
    let applied = apply(&db, &checked.token).expect("approved");
    assert_eq!(applied.added, 1);
    assert_eq!(
        apply(&db, &second.token).expect_err("stale plan"),
        "drive.preview"
    );
    assert_eq!(
        apply(&db, &checked.token).expect_err("already consumed"),
        "drive.preview"
    );
    discard(&db, &checked.token).expect("cleanup idempotent");
}

#[test]
fn upload_approval_expires_on_account_replacement_or_sign_out() {
    use super::files::upload_checked;

    let (_root, db, revision) = library();
    let first = authorize(&db, revision);
    let second = save_token(&db, "newer", None, first.revision).expect("replacement");
    let (fresh, requests) = provider(
        "https://www.googleapis.com",
        vec![json(r#"{"id":"created"}"#)],
        || {
            let stale = upload_checked(&db, "old", first.revision);
            assert_eq!(stale.err().as_deref(), Some("cloud.stale"));
            upload_checked(&db, "fresh", second.revision)
        },
    );
    assert_eq!(fresh.expect("approved upload").id, "created");
    assert_eq!(requests.len(), 1);
    assert_eq!(requests[0].headers["authorization"], "Bearer newer");

    super::disconnect(&db, second.revision).expect("sign out");
    let (stale, _) = provider("https://www.googleapis.com", vec![], || {
        upload_checked(&db, "signed-out", second.revision)
    });
    assert_eq!(stale.err().as_deref(), Some("cloud.stale"));
}

#[test]
fn uploads_are_private_and_an_invalid_grant_revokes_only_the_current_credentials() {
    let (_root, db, rev) = library();
    let configured =
        configure(&db, "client.apps.googleusercontent.com", "Test", rev).expect("client");
    let session = authorize(&db, configured.revision);
    let (sent, req) = provider(
        "https://www.googleapis.com",
        vec![json(r#"{"id":"created"}"#)],
        || upload(&db, "one"),
    );
    assert_eq!(sent.expect("uploaded").id, "created");
    assert!(req[0].line.contains("uploadType=multipart"));
    assert!(req[0].headers["content-type"].starts_with("multipart/related;"));
    assert!(
        req[0]
            .bytes
            .windows(13)
            .any(|part| part == b"appDataFolder")
    );
    let (expired, _) = provider(
        "https://oauth2.googleapis.com",
        vec![Reply(
            400,
            br#"{"error":"invalid_grant","error_description":"private"}"#.to_vec(),
            None,
        )],
        || refresh(&db, None, session.revision),
    );
    assert_eq!(expired.expect_err("expired"), "drive.expired");
    assert!(
        !cloud_sync::load(&db, "windows".into())
            .expect("state")
            .drive
            .connected
    );
}

#[test]
fn concurrent_login_or_logout_wins_against_late_refresh_results() {
    for reconnect in [true, false] {
        let (_root, db, rev) = library();
        let initial =
            configure(&db, "client.apps.googleusercontent.com", "Test", rev).expect("configure");
        let logged_in = authorize(&db, initial.revision);
        let revision = logged_in.revision;
        let target = db.clone();
        let response = if reconnect {
            Reply(400, br#"{"error":"invalid_grant"}"#.to_vec(), None)
        } else {
            json(r#"{"access_token":"late-result","refresh_token":"rotated"}"#)
        };
        let (stale, _) = provider_with(
            "https://oauth2.googleapis.com",
            vec![response],
            move || {
                if reconnect {
                    save_token(&target, "newer", None, revision).expect("new account");
                } else {
                    super::disconnect(&target, revision).expect("sign out");
                }
            },
            || refresh(&db, None, revision),
        );
        assert_eq!(stale.expect_err("old result"), "cloud.stale");
        let current = cloud_sync::load(&db, "windows".into()).expect("state");
        assert_eq!(current.drive.connected, reconnect);
        if reconnect {
            let (list_result, requests) = provider(
                "https://www.googleapis.com",
                vec![json(r#"{"files":[]}"#)],
                || list(&db),
            );
            assert!(list_result.expect("new session").is_empty());
            assert_eq!(requests[0].headers["authorization"], "Bearer newer");
        } else {
            assert_eq!(list(&db).expect_err("disconnected"), "drive.authorization");
        }
    }
}

#[test]
fn transient_refresh_failure_keeps_the_session_and_can_be_retried() {
    let (_root, db, rev) = library();
    let setup = configure(&db, "client.apps.googleusercontent.com", "", rev).expect("configure");
    let revision = authorize(&db, setup.revision).revision;
    let (failure, _) = provider(
        "https://oauth2.googleapis.com",
        vec![Reply(503, b"private detail".to_vec(), None)],
        || refresh(&db, None, revision),
    );
    assert_eq!(failure.expect_err("offline"), "drive.response");
    let (retry, requests) = provider(
        "https://oauth2.googleapis.com",
        vec![json(r#"{"access_token":"recovered"}"#)],
        || refresh(&db, None, revision),
    );
    let session = retry.expect("retry");
    assert!(session.drive.connected && session.drive.has_refresh_token);
    let form: HashMap<_, _> = url::form_urlencoded::parse(&requests[0].bytes)
        .into_owned()
        .collect();
    assert_eq!(form["refresh_token"], "refresh");
    let (listed, req) = provider(
        "https://www.googleapis.com",
        vec![json(r#"{"files":[]}"#)],
        || list(&db),
    );
    assert!(listed.expect("list after refresh").is_empty());
    assert_eq!(req[0].headers["authorization"], "Bearer recovered");
}

#[test]
fn large_upload_streams_only_to_the_verified_provider_session() {
    let (_root, db, rev) = library();
    authorize(&db, rev);
    let attempt = || {
        let file = tempfile::tempfile().expect("upload");
        file.set_len(5_000_001).expect("media");
        super::files::send_upload(
            &db,
            &super::transfer::Transfer::start(&db, "large").expect("start"),
            &super::account::Session::load(&db).expect("login"),
            file,
            "Test.nrb".to_owned(),
        )
    };
    let endpoint = "https://www.googleapis.com/upload/drive/v3/files";
    for invalid in [
        "https://www.googleapis.com.example.invalid/upload/drive/v3/files?upload_id=test"
            .to_owned(),
        "https://www.googleapis.com@invalid.example/upload/drive/v3/files?upload_id=test"
            .to_owned(),
        "http://www.googleapis.com/upload/drive/v3/files?upload_id=test".to_owned(),
        format!("{endpoint}?uploadType=resumable"),
        format!("{endpoint}?upload_id=one&upload_id=two"),
        format!("{endpoint}?upload_id=one#fragment"),
        format!("{endpoint}/../other?upload_id=one"),
    ] {
        let (result, requests) = provider(
            "https://www.googleapis.com",
            vec![Reply(200, Vec::new(), Some(invalid))],
            attempt,
        );
        assert_eq!(result.expect_err("reject unsafe session"), "drive.response");
        assert_eq!(requests.len(), 1);
    }
    let valid = format!("{endpoint}?uploadType=resumable&upload_id=one");
    let (created, requests) = provider(
        "https://www.googleapis.com",
        vec![
            Reply(200, Vec::new(), Some(valid)),
            json(r#"{"id":"streamed"}"#),
        ],
        attempt,
    );
    assert_eq!(created.expect("upload").id, "streamed");
    assert_eq!(requests[0].headers["x-upload-content-length"], "5000001");
    assert!(requests[1].line.starts_with("PUT /upload/drive/v3/files?"));
    assert_eq!(requests[1].bytes.len(), 5_000_001);
}

#[test]
fn reject_untrusted_files_unknown_response_sizes_and_repeated_pages() {
    let (_root, db, rev) = library();
    authorize(&db, rev);
    for metadata in [
        r#"{"id":"one","name":"Book.nrb","spaces":["appDataFolder"],"trashed":false,"size":"134217729"}"#,
        r#"{"id":"one","name":"Book.nrb","spaces":["appDataFolder"],"trashed":true}"#,
        r#"{"id":"other","name":"Book.nrb","spaces":["appDataFolder"],"trashed":false}"#,
        r#"{"id":"one","name":"../escape.nrb","spaces":["appDataFolder"],"trashed":false}"#,
    ] {
        let (result, req) = provider("https://www.googleapis.com", vec![json(metadata)], || {
            preview(&db, "one", "bad")
        });
        assert!(result.is_err());
        assert_eq!(req.len(), 1);
    }
    let metadata = json(
        r#"{"id":"one","name":"Book.nrb","spaces":["appDataFolder"],"trashed":false,"size":"30"}"#,
    );
    let (mismatch, _) = provider(
        "https://www.googleapis.com",
        vec![metadata, Reply(200, b"short".to_vec(), None)],
        || preview(&db, "one", "short"),
    );
    assert_eq!(mismatch.expect_err("size mismatch"), "drive.response");
    let page = r#"{"nextPageToken":"cycle","files":[]}"#;
    let (cycled, req) = provider(
        "https://www.googleapis.com",
        vec![json(page), json(page)],
        || list(&db),
    );
    assert_eq!(cycled.expect_err("pagination cycle"), "drive.response");
    assert_eq!(req.len(), 2);
}
