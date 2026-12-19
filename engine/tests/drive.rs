//! These tests never use an installed library or contact Google.
use nextreader_engine::data::{cloud_sync, drive};
#[cfg(target_os = "windows")]
use url::Url;

fn library() -> (tempfile::TempDir, String, i64) {
    let root = tempfile::tempdir().expect("temporary library");
    let db = root.path().join("test.sqlite3").display().to_string();
    let revision = cloud_sync::load(&db, "windows".into())
        .expect("cloud state")
        .revision;
    (root, db, revision)
}

#[test]
fn invalid_inputs_are_rejected_before_any_transfer_or_change() {
    let (_root, db, revision) = library();
    for malformed in [
        "",
        "../book",
        "a#fragment",
        "id%2Fpart",
        "id?alt=media",
        "abc\n",
    ] {
        assert!(drive::delete(&db, malformed).is_err());
        assert!(drive::preview(&db, malformed, "preview").is_err());
    }
    assert!(drive::save_token(&db, "bad\r\ntoken", None, revision).is_err());
    assert!(drive::apply(&db, "../ticket").is_err());
    assert!(drive::progress(&db, "read").expect("checked").is_none());
    assert_eq!(
        cloud_sync::load(&db, "windows".into())
            .expect("unchanged")
            .revision,
        revision
    );
}

#[cfg(target_os = "windows")]
#[test]
fn a_new_attempt_invalidates_previous_state_and_never_connects_on_a_redirect_alone() {
    let (_root, db, revision) = library();
    let setup = drive::configure(
        &db,
        "desktop.apps.googleusercontent.com",
        "Personal",
        revision,
    )
    .expect("configure");
    assert_eq!(
        drive::begin(&db, revision, "Return").expect_err("stale"),
        "cloud.stale"
    );
    let first = drive::begin(&db, setup.revision, "Return").expect("begin");
    let second = drive::begin(&db, first.state.revision, "Return").expect("replace");
    let params = |url: &str| {
        Url::parse(url)
            .expect("Google authorization URL")
            .query_pairs()
            .into_owned()
            .collect::<std::collections::HashMap<_, _>>()
    };
    let old = params(&first.url);
    let current = params(&second.url);
    assert_ne!(old["state"], current["state"]);
    assert_eq!(current["code_challenge_method"], "S256");
    assert!(current["redirect_uri"].starts_with("http://127.0.0.1:"));
    assert_eq!(
        current["scope"],
        "https://www.googleapis.com/auth/drive.appdata"
    );
    let encoded = serde_json::to_string(&second.state).expect("presentation state");
    assert!(!encoded.contains(&current["state"]));
    assert!(!second.state.drive.connected);
    let root = &current["redirect_uri"];
    let nonce = &current["state"];
    for bad in [
        format!(
            "{}?code=private&state={}",
            old["redirect_uri"], old["state"]
        ),
        format!("{root}?code=private"),
        format!("{root}?state={nonce}&code=private&code=duplicate"),
        format!("{root}?state={nonce}&code=private#fragment"),
        format!("{root}other?state={nonce}&code=private"),
        format!("https://example.invalid/?state={nonce}&code=private"),
    ] {
        let error =
            drive::exchange(&db, &bad, None, second.state.revision).expect_err("invalid callback");
        assert_eq!(error, "drive.callback");
    }
    assert_eq!(
        drive::exchange(&db, "", None, second.state.revision).expect_err("waiting"),
        "drive.pending"
    );
    let cancelled = drive::cancel_authorization(&db, second.state.revision).expect("cancel");
    assert!(!cancelled.drive.pending);
    assert!(!cancelled.drive.connected);
    assert!(drive::exchange(&db, "manual-code", None, cancelled.revision).is_err());
}

#[cfg(target_os = "windows")]
#[test]
fn tokens_are_local_and_sign_out_stops_new_requests_without_contacting_a_provider() {
    use nextreader_engine::data::credentials;
    let (_root, db, revision) = library();
    let saved =
        drive::save_token(&db, "private-access", Some("private-refresh"), revision).expect("save");
    assert!(saved.drive.connected);
    assert!(saved.drive.has_access_token && saved.drive.has_refresh_token);
    let encoded = serde_json::to_string(&saved).expect("state");
    assert!(!encoded.contains("private-"));
    assert_eq!(
        drive::disconnect(&db, revision).expect_err("stale sign-out"),
        "cloud.stale"
    );
    assert!(
        credentials::read(&db, credentials::KEYS[0])
            .expect("kept")
            .is_some()
    );
    let next = drive::disconnect(&db, saved.revision).expect("disconnect");
    assert!(!next.drive.connected);
    assert!(
        credentials::read(&db, credentials::KEYS[0])
            .expect("removed")
            .is_none()
    );
    assert_eq!(
        drive::list(&db).expect_err("offline"),
        "drive.authorization"
    );
}
