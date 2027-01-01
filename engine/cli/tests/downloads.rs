mod source_fixture;
use omnira_engine::{
    api,
    data::linked,
    domain::linked::{LinkedChapter, LinkedDetails, link_book},
};
use rusqlite::Connection;
use source_fixture::*;
use std::{fs, path::Path};

fn book(root: &Path, keys: &[&str]) -> String {
    let db = root.join("library.sqlite3").to_string_lossy().into_owned();
    let item = link_book(
        &mut linked::open(&db).expect("library"),
        LinkedDetails {
            genres: None,
            publication_status: None,
            source_id: ID.into(),
            book_url: format!("{ORIGIN}/book/1"),
            title: "sensitive-example".into(),
            author: "sensitive-example".into(),
            synopsis: String::new(),
            chapters: keys
                .iter()
                .map(|key| LinkedChapter {
                    uploaded_at_ms: None,
                    title: "sensitive-example".into(),
                    url: format!("{ORIGIN}/{key}"),
                })
                .collect(),
        },
    )
    .expect("book");
    api::release_idle_library(db);
    item.id.to_string()
}

#[test]
fn enqueue_is_durable_and_pause_cancel_and_dry_run_never_start_network_work() {
    let tmp = tempfile::tempdir().expect("temp");
    let root = tmp.path();
    install(root);
    let id = book(root, &["one", "two"]);
    Connection::open(root.join("library.sqlite3"))
        .expect("open")
        .execute("UPDATE chapters SET was_read=1 WHERE ordinal=0", [])
        .expect("read");
    let preview = run(
        root,
        &["download", "add", "--book", &id, "--unread", "--dry-run"],
        0,
    );
    assert_eq!(preview["dryRun"], true);
    assert_eq!(run(root, &["download", "status"], 0)["pending"], 0);
    run(root, &["download", "add", "--book", &id], 4);
    let selected = run(
        root,
        &[
            "download",
            "add",
            "--book",
            &id,
            "--unread",
            "--enqueue-only",
        ],
        0,
    );
    assert_eq!(selected["selected"], 1);
    let list = run(root, &["download", "list"], 0);
    assert_eq!(list["items"][0]["state"], "paused");
    assert_eq!(list["items"][0]["total"], 1);
    run(root, &["download", "pause", "--book", &id], 0);
    run(root, &["download", "resume"], 4);
    run(root, &["download", "retry"], 4);
    run(root, &["download", "cancel"], 4);
    assert_eq!(run(root, &["download", "status"], 0)["paused"], 1);
    assert_eq!(
        run(root, &["download", "cancel", "--book", &id, "--yes"], 0)["pending"],
        0
    );
}

#[test]
fn foreground_restarts_from_a_cached_webview_checkpoint_without_dns() {
    let tmp = tempfile::tempdir().expect("temp");
    let root = tmp.path();
    install(root);
    let id = book(root, &["one", "csr-challenge"]);
    let body = r#"<article id="chapter-body"><p>sensitive-example</p></article>"#;
    // The compiled fixture requests WebView for the second chapter. A cached
    // image-only page fails text validation. No DNS or browser is needed.
    cache(
        root,
        &[
            ("/one", body),
            (
                "/csr-challenge",
                r#"<article id="chapter-body"><img src="https://user@fixture.example.test/only.png"/></article>"#,
            ),
        ],
    );
    let result = run(
        root,
        &["download", "add", "--book", &id, "--wait", "--consent"],
        7,
    );
    assert_eq!(result["code"], "unavailable");
    let list = run(root, &["download", "list"], 0);
    assert_eq!(list["items"][0]["failure"], "content");
    assert_eq!(list["items"][0]["completed"], 1);
    assert_eq!(list["pending"], 1);
    cache(root, &[("/csr-challenge", body)]);
    assert_eq!(
        run(root, &["download", "retry", "--consent"], 0)["pending"],
        0
    );
    let db = Connection::open(root.join("library.sqlite3")).expect("open");
    let available: i32 = db
        .query_row("SELECT count(*) FROM chapters WHERE available=1", [], |r| {
            r.get(0)
        })
        .expect("chapters");
    assert_eq!(available, 2);
}

#[test]
fn second_worker_cannot_claim_or_cancel_existing_jobs_but_status_still_works() {
    let tmp = tempfile::tempdir().expect("temp");
    let root = tmp.path();
    install(root);
    let id = book(root, &["one"]);
    run(
        root,
        &["download", "add", "--book", &id, "--enqueue-only"],
        0,
    );
    let lease = fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(root.join("library.sqlite3.downloads.lock"))
        .expect("worker lock");
    lease.try_lock().expect("foreign worker");
    run(root, &["download", "resume", "--consent"], 5);
    run(root, &["download", "cancel", "--yes"], 5);
    assert_eq!(run(root, &["download", "status"], 0)["pending"], 1);
    drop(lease);
    cache(
        root,
        &[(
            "/one",
            r#"<article id="chapter-body"><p>sensitive-example</p></article>"#,
        )],
    );
    assert_eq!(
        run(root, &["download", "resume", "--consent"], 0)["pending"],
        0
    );
}

#[test]
fn revoked_and_hidden_sources_cannot_be_resumed_or_revealed() {
    let tmp = tempfile::tempdir().expect("temp");
    let root = tmp.path();
    install(root);
    let id = book(root, &["one"]);
    run(
        root,
        &["download", "add", "--book", &id, "--enqueue-only"],
        0,
    );
    run(root, &["source", "disable", ID, "--yes"], 0);
    run(root, &["download", "resume", "--consent"], 4);
    assert_eq!(run(root, &["download", "status"], 0)["paused"], 1);
    let path = root.join("wasm_sources/registry.json");
    let mut registry: serde_json::Value =
        serde_json::from_slice(&fs::read(&path).expect("registry")).expect("parse");
    registry["sources"][0]["nsfw"] = true.into();
    fs::write(path, serde_json::to_vec(&registry).expect("serialize")).expect("replace");
    assert_eq!(run(root, &["download", "list"], 0)["total"], 0);
    run(root, &["download", "resume", "--consent"], 4);
    run(root, &["download", "cancel", "--yes"], 4);
}

#[test]
fn repair_checks_the_preview_and_keeps_the_old_copy_until_explicit_resume() {
    use omnira_server::{ServerConfig, start};
    for remote in [false, true] {
        let tmp = tempfile::tempdir().expect("private profile");
        let root = tmp.path();
        install(root);
        let id = book(root, &["one", "two"]);
        let db = root.join("library.sqlite3");
        let sql = |statement: &str| {
            Connection::open(&db)
                .expect("fixture")
                .execute_batch(statement)
                .expect("edit")
        };
        sql(
            "UPDATE chapters SET available=1,body='Brief.',was_read=1,bookmarked=1 WHERE ordinal=0",
        );
        let chapter =
            || {
                Connection::open(&db).expect("fixture").query_row(
            "SELECT body,was_read,bookmarked FROM chapters WHERE ordinal=0 AND available=1",
            [],
            |row| Ok((row.get::<_, String>(0)?,row.get::<_, bool>(1)?,row.get::<_, bool>(2)?))
        ).expect("readable offline copy")
            };
        let replacement =
            "Corrected offline chapter with enough substantive text to pass the quality check.";
        let html = format!(r#"<article id="chapter-body"><p>{replacement}</p></article>"#);
        cache(root, &[("/one", &html)]);
        let server = remote.then(|| {
            let mut config = ServerConfig::new(root);
            config.bind = "127.0.0.1:0".into();
            start(config).expect("headless server")
        });
        let call = |cmd: &[&str], status| {
            let mut args = vec!["--mode", if remote { "server" } else { "local" }];
            args.extend_from_slice(cmd);
            run(root, &args, status)
        };
        let repair = |more: &[&str], status| {
            let mut args = vec!["health", "repair", "--book", &id, "--chapter", "1"];
            args.extend_from_slice(more);
            call(&args, status)
        };
        assert_eq!(
            call(
                &[
                    "health",
                    "repair",
                    "--book",
                    &id,
                    "--chapter",
                    "0",
                    "--dry-run"
                ],
                2
            )["code"],
            "invalid_input"
        );
        assert_eq!(
            call(
                &[
                    "health",
                    "repair",
                    "--book",
                    &id,
                    "--chapter",
                    "2",
                    "--dry-run"
                ],
                7
            )["code"],
            "unavailable"
        );
        let preview = repair(&["--dry-run"], 0);
        assert_eq!(preview["dryRun"], true);
        assert_eq!(preview["requiresConfirmation"], true);
        assert_eq!(preview["reason"], "tooShort");
        let old = preview["previewId"].as_str().expect("review");
        assert_eq!(old.len(), 64);
        assert!(!preview.to_string().contains("Brief."));
        assert_eq!(
            repair(&["--preview-id", old], 4)["code"],
            "confirmation_required"
        );
        assert_eq!(repair(&["--yes"], 2)["code"], "invalid_input");
        assert_eq!(call(&["download", "status"], 0)["pending"], 0);
        sql("UPDATE chapters SET body='Edited' WHERE ordinal=0");
        assert_eq!(
            repair(&["--preview-id", old, "--yes"], 5)["code"],
            "conflict"
        );
        assert_eq!(call(&["download", "status"], 0)["pending"], 0);
        let current = repair(&["--dry-run"], 0);
        let approved = current["previewId"].as_str().expect("new review");
        assert_ne!(old, approved);
        let confirm = ["--preview-id", approved, "--yes"];
        call(&["download", "add", "--book", &id, "--enqueue-only"], 0);
        assert_eq!(repair(&confirm, 5)["code"], "conflict");
        call(&["download", "cancel", "--book", &id, "--yes"], 0);
        let result = repair(&confirm, 0);
        assert_eq!(result["state"], "paused");
        assert_eq!(result["chapter"], 1);
        assert!(result.get("previewId").is_none());
        assert_eq!(call(&["download", "status"], 0)["paused"], 1);
        assert_eq!(repair(&confirm, 5)["code"], "conflict");
        call(&["download", "resume", "--book", &id], 4);
        assert_eq!(chapter(), ("Edited".into(), true, true));
        call(
            &["download", "resume", "--book", &id, "--wait", "--consent"],
            0,
        );
        assert_eq!(chapter(), (replacement.into(), true, true));
        assert_eq!(call(&["download", "status"], 0)["pending"], 0);
        if let Some(server) = server {
            server.stop();
        }
    }
}

#[test]
fn a_reviewed_repair_cannot_bypass_a_revoked_source() {
    let tmp = tempfile::tempdir().expect("private profile");
    let root = tmp.path();
    install(root);
    let id = book(root, &["one"]);
    let db = Connection::open(root.join("library.sqlite3")).expect("fixture");
    db.execute("UPDATE chapters SET available=1,body='Brief.'", [])
        .expect("initial copy");
    let repair = |more: &[&str], status| {
        let mut args = vec!["health", "repair", "--book", &id, "--chapter", "1"];
        args.extend_from_slice(more);
        run(root, &args, status)
    };
    let preview = repair(&["--dry-run"], 0);
    let approved = preview["previewId"].as_str().expect("review");
    run(root, &["source", "disable", ID, "--yes"], 0);
    assert_eq!(
        repair(&["--preview-id", approved, "--yes"], 4)["code"],
        "permission"
    );
    assert_eq!(run(root, &["download", "status"], 0)["pending"], 0);
    let body: String = db
        .query_row("SELECT body FROM chapters WHERE available=1", [], |row| {
            row.get(0)
        })
        .expect("unchanged");
    assert_eq!(body, "Brief.");
}
