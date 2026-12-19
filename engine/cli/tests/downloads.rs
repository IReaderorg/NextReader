mod source_fixture;
use nextreader_engine::{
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
            source_id: ID.into(),
            book_url: format!("{ORIGIN}/book/1"),
            title: "sensitive-example".into(),
            author: "sensitive-example".into(),
            synopsis: String::new(),
            chapters: keys
                .iter()
                .map(|key| LinkedChapter {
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
                r#"<article id="chapter-body"><img src="/only.png"/></article>"#,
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
