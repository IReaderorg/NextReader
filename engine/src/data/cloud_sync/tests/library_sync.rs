//! Edits are made by a second local client while the first waits for the
//! loopback server. A library-only sync has no queued-progress trigger.
use super::*;

fn approved(db: &str) -> (CloudSyncState, i64) {
    configure(db, ORIGIN);
    let config = crate::data::sync_config::load(db, None).expect("configuration");
    let state = load(db, PLATFORM.into()).expect("device");
    assert!(state.queue.is_empty());
    (state, config.revision)
}

fn send(
    db: &str,
    state: &CloudSyncState,
    config: i64,
    manifest: bool,
) -> Result<CloudSyncState, String> {
    sync_configured(db, state.revision, config, ORIGIN, Some(manifest))
}

// Trigger local edits only after the actual upload. Any extra network step
// after its acknowledgement must fail these interrupted-transfer cases.
fn upload_after_preflight(request: &Request, requests: &mut usize) -> bool {
    *requests += 1;
    match (*requests, request.method.as_str(), request.url.path()) {
        (1, "GET", "/rest/v1/sync_manifest") => false,
        (2, "POST", "/rest/v1/synced_books") => true,
        _ => panic!("unexpected library request"),
    }
}

#[test]
fn deleting_an_unsent_book_stops_the_next_batch_and_manifest_until_retry() {
    let (_tmp, db, _) = library();
    let mut last = 0;
    for number in 1..=100 {
        last = api::save_book(
            db.clone(),
            format!("Unsent {number}"),
            "Test".into(),
            vec![Chapter {
                title: "Chapter".into(),
                text: "Synthetic body".into(),
            }],
        )
        .expect("book")
        .id;
    }
    let (state, config) = approved(&db);
    let mut requests = 0;
    let result = serve(
        |request| {
            if upload_after_preflight(&request, &mut requests) {
                let sent = request.body.as_array().expect("first batch");
                assert_eq!(sent.len(), 100);
                assert!(sent.iter().all(|row| row["title"] != "Unsent 100"));
                api::remove_book(db.clone(), last).expect("delete during transfer");
            }
            (200, json!([]))
        },
        || send(&db, &state, config, true),
    );
    assert_eq!(requests, 2);
    assert_eq!(result.expect_err("changed selection"), STALE);
    assert_eq!(status(&db).expect("unchanged status"), state);

    api::release_idle_library(db.clone());
    let mut count = 0;
    let mut uploaded = Vec::new();
    let retried = serve(
        |request| {
            count += 1;
            match (count, request.method.as_str(), request.url.path()) {
                (1, "GET", "/rest/v1/sync_manifest") => (),
                (2, "POST", "/rest/v1/synced_books") => {
                    let sent = request.body.as_array().expect("remaining books");
                    assert_eq!(sent.len(), 100);
                    assert!(sent.iter().all(|row| row["title"] != "Unsent 100"));
                    uploaded
                        .extend(sent.iter().map(
                            |row| json!({"user_id":row["user_id"], "book_id":row["book_id"]}),
                        ));
                }
                (3, "GET", "/rest/v1/synced_books") => return (200, json!(uploaded)),
                (4, "POST", "/rest/v1/sync_manifest") => {
                    let books = request.body["manifest"]["books"].as_array().expect("books");
                    assert_eq!(books.len(), 100);
                    assert!(books.iter().all(|row| row["title"] != "Unsent 100"));
                }
                _ => panic!("unexpected retry request"),
            }
            (200, json!([]))
        },
        || send(&db, &state, config, true),
    )
    .expect("explicit fresh sync");
    assert_eq!(count, 4);
    assert_eq!(retried.report.expect("sync report").pushed, 100);
}

#[test]
fn a_reader_edit_after_the_last_upload_suppresses_the_manifest() {
    let (_tmp, db, book) = library();
    let (state, config) = approved(&db);
    let mut requests = 0;
    let result = serve(
        |request| {
            if upload_after_preflight(&request, &mut requests) {
                api::set_position(db.clone(), book, 1, 0.875).expect("concurrent read");
            }
            (200, json!([]))
        },
        || send(&db, &state, config, true),
    );
    assert_eq!(requests, 2);
    assert_eq!(result.expect_err("stale manifest"), STALE);
    api::release_idle_library(db.clone());
    let row = api::list_books(db.clone()).expect("reopen").remove(0);
    assert_eq!((row.chapter, row.progress), (1, 0.875));
    assert_eq!(status(&db).expect("no false completion"), state);
}

#[test]
fn a_change_during_the_final_pull_cannot_record_a_successful_sync() {
    let (_tmp, db, book) = library();
    let (state, config) = approved(&db);
    let result = serve(
        |request| {
            if request.method == "GET" {
                api::set_favorite(db.clone(), book, true).expect("concurrent favorite");
            }
            (200, json!([]))
        },
        || send(&db, &state, config, false),
    );
    assert_eq!(result.expect_err("stale completion"), STALE);
    assert_eq!(status(&db).expect("no success report"), state);
    assert!(api::list_books(db).expect("local edit")[0].favorite);
}

#[test]
fn an_unrelated_bookmark_does_not_invalidate_a_library_upload() {
    let (_tmp, db, book) = library();
    let (state, config) = approved(&db);
    let mut uploaded = None;
    let mut published = false;
    let result = serve(
        |request| {
            match (request.method.as_str(), request.url.path()) {
                ("GET", "/rest/v1/sync_manifest") => (),
                ("POST", "/rest/v1/synced_books") => {
                    uploaded = Some(request.body["book_id"].clone());
                    api::bookmark(db.clone(), book, 0, true).expect("unrelated edit");
                }
                ("GET", "/rest/v1/synced_books") => {
                    let id = uploaded.as_ref().expect("prior upload");
                    return (200, json!([{"user_id":owner(&request),"book_id":id}]));
                }
                ("POST", "/rest/v1/sync_manifest") => published = true,
                _ => panic!("unexpected library request"),
            }
            (200, json!([]))
        },
        || send(&db, &state, config, true),
    )
    .expect("sync");
    assert!(published);
    assert_eq!(result.report.expect("success").pushed, 1);
    assert!(api::contents(db, book).expect("chapters")[0].bookmarked);
}
