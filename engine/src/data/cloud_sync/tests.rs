mod library_sync;

use super::*;
use crate::{
    api,
    data::service_http,
    domain::{
        Chapter,
        cloud_sync::{CloudDrive, CloudFailure},
    },
};
use serde_json::{Value, json};
use std::{
    io::{BufRead, BufReader, Read, Write},
    net::TcpListener,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    thread,
    time::Duration,
};

const ORIGIN: &str = "https://project.supabase.co";
const PLATFORM: &str = "windows";

pub(super) fn library() -> (tempfile::TempDir, String, u32) {
    let dir = tempfile::tempdir().expect("library");
    let db = dir.path().join("cloud.db").display().to_string();
    let id = api::save_book(
        db.clone(),
        "Story".into(),
        "Author".into(),
        vec![
            Chapter {
                title: "One".into(),
                text: "Private text".into(),
            },
            Chapter {
                title: "Two".into(),
                text: "More text".into(),
            },
        ],
    )
    .expect("book")
    .id;
    Connection::open(&db)
        .expect("open")
        .execute("UPDATE books SET chapter=0,progress=0.25,last_read=42", [])
        .expect("read");
    (dir, db, id)
}

struct Request {
    method: String,
    url: url::Url,
    body: Value,
}

fn serve<T>(mut handle: impl FnMut(Request) -> (u16, Value) + Send, run: impl FnOnce() -> T) -> T {
    // Several fixtures intentionally exercise the bounded production pool.
    static EXCLUSIVE: std::sync::Mutex<()> = std::sync::Mutex::new(());
    let _guard = EXCLUSIVE.lock().unwrap_or_else(|e| e.into_inner());
    let socket = TcpListener::bind("127.0.0.1:0").expect("loopback");
    socket.set_nonblocking(true).expect("nonblocking");
    let local = format!("http://{}", socket.local_addr().expect("address"));
    thread::scope(|scope| {
        let stopped = Arc::new(AtomicBool::new(false));
        let stop = stopped.clone();
        let server=scope.spawn(move||{
            while !stop.load(Ordering::Relaxed){
                let mut stream=match socket.accept(){
                    Ok((stream,_))=>stream,
                    Err(error) if error.kind()==std::io::ErrorKind::WouldBlock=>{
                        thread::sleep(Duration::from_millis(5));continue;
                    }
                    Err(error)=>panic!("loopback: {error}"),
                };
                stream.set_nonblocking(false).expect("blocking");
                stream.set_read_timeout(Some(Duration::from_secs(5))).expect("timeout");
                let mut reader=BufReader::new(&stream);
                let mut head=String::new();
                reader.read_line(&mut head).expect("request");
                let mut request=head.split_ascii_whitespace();
                let method=request.next().expect("method").to_owned();
                let url=url::Url::parse(ORIGIN).expect("origin").join(request.next().expect("target")).expect("url");
                let mut size=0;
                for header in reader.by_ref().lines().take(64){
                    let header=header.expect("header");
                    if header.is_empty(){break;}
                    if let Some((k,v))=header.split_once(':') && k.eq_ignore_ascii_case("content-length"){
                        size=v.trim().parse().expect("length");
                    }
                }
                assert!(size<=MAX_DATA);
                let mut bytes=vec![0;size];
                reader.read_exact(&mut bytes).expect("body");
                let body=if bytes.is_empty(){Value::Null}else{serde_json::from_slice(&bytes).expect("JSON")};
                let (status,value)=handle(Request{method,url,body});
                let response=value.to_string();
                write!(stream,"HTTP/1.1 {status} Test\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{response}",response.len()).expect("response");
            }
        });
        struct Stop(Arc<AtomicBool>);
        impl Drop for Stop {
            fn drop(&mut self) {
                self.0.store(true, Ordering::Relaxed);
            }
        }
        let done = Stop(stopped);
        let result = service_http::with_test_origin(ORIGIN, &local, run);
        drop(done);
        server.join().expect("fixture");
        result
    })
}

fn owner(request: &Request) -> String {
    request
        .url
        .query_pairs()
        .find(|(key, _)| key == "user_id")
        .expect("current actor")
        .1
        .strip_prefix("eq.")
        .expect("actor filter")
        .to_owned()
}

fn snapshot(db: &str) -> CloudSyncState {
    let state = load(db, PLATFORM.into()).expect("initial");
    enqueue_snapshot(db, state.revision).expect("queue")
}

fn run(db: &str, rev: i64) -> Result<CloudSyncState, String> {
    sync_queue(db, ORIGIN.into(), "test-key".into(), rev)
}

#[test]
fn real_supabase_adapter_preserves_failed_work_and_retries_without_leaking_book_text() {
    let (_tmp, db, _) = library();
    let queued = snapshot(&db);
    assert_eq!(queued.queue.len(), 1);
    let mut writes = 0;
    let result = serve(
        |request| {
            assert_eq!(request.url.path(), "/rest/v1/reading_progress");
            if request.method == "GET" {
                assert_ne!(owner(&request), "device-current");
                return (200, json!([]));
            }
            assert_eq!(request.method, "POST");
            assert_eq!(request.body["book_id"], queued.queue[0].entity_id);
            assert_eq!(request.body["updated_at"], 42000);
            assert_eq!(request.body["last_scroll_position"], 0.25);
            let encoded = request.body.to_string();
            assert!(
                !encoded.contains("Private text")
                    && !encoded.contains("Story")
                    && !encoded.contains("Author")
            );
            writes += 1;
            if writes == 1 {
                (503, json!({"message":"private failure"}))
            } else {
                (201, json!([]))
            }
        },
        || {
            let failed = run(&db, queued.revision).expect("retryable");
            assert_eq!(failed.queue[0].attempts, 1);
            assert_eq!(failed.queue[0].failure, Some(CloudFailure::Rejected));
            assert_eq!(failed.report.expect("failure").failed, 1);
            run(&db, failed.revision)
        },
    )
    .expect("retry");
    assert!(result.queue.is_empty());
    assert_eq!(writes, 2);
    assert_eq!(result.report.expect("report").pushed, 1);
}

#[test]
fn remote_requires_a_matching_offline_chapter_before_acceptance_and_local_resolution_requeues() {
    for choice in [CloudChoice::Local, CloudChoice::Remote] {
        let (_tmp, db, _) = library();
        configure(&db, ORIGIN);
        let original = snapshot(&db);
        let key = original.queue[0].entity_id.clone();
        let slug = Connection::open(&db)
            .expect("db")
            .query_row("SELECT local_summary FROM cloud_changes", [], |r| {
                r.get::<_, String>(0)
            })
            .expect("slug");
        let mut patches = 0;
        let outcome = serve(
            |request| {
                if request.method == "GET" {
                    return (
                        200,
                        json!([{"user_id":owner(&request),"book_id":key,"last_chapter_slug":slug,
                    "last_scroll_position":0.8,"updated_at":"1970-01-01T00:01:00Z"}]),
                    );
                }
                assert_eq!(request.method, "PATCH");
                assert!(
                    request
                        .url
                        .query_pairs()
                        .any(|(k, v)| k == "updated_at" && v == "eq.1970-01-01T00:01:00Z")
                );
                assert_eq!(request.body["last_scroll_position"], 0.25);
                assert_eq!(request.body["updated_at"], "1970-01-01T00:01:00.001Z");
                patches += 1;
                (200, json!([{"book_id":key}]))
            },
            || {
                let state = run(&db, original.revision).expect("detect");
                assert_eq!(state.conflicts.len(), 1);
                assert!(state.queue.is_empty());
                assert_eq!(state.conflicts[0].remote_progress, Some(0.8));
                let state = resolve(&db, state.conflicts[0].id.clone(), choice, state.revision)
                    .expect("resolve");
                if choice == CloudChoice::Local {
                    assert_eq!(state.queue.len(), 1);
                    run(&db, state.revision).expect("push chosen position")
                } else {
                    state
                }
            },
        );
        assert!(outcome.queue.is_empty() && outcome.conflicts.is_empty());
        assert_eq!(patches, usize::from(choice == CloudChoice::Local));
        let stored: f64 = Connection::open(&db)
            .expect("db")
            .query_row("SELECT progress FROM books", [], |r| r.get(0))
            .expect("position");
        assert_eq!(
            stored,
            if choice == CloudChoice::Remote {
                0.8
            } else {
                0.25
            }
        );
    }
}

#[test]
fn library_manifest_upload_uses_stable_ids_and_no_chapter_content() {
    let (_tmp, db, id) = library();
    let state = snapshot(&db);
    let key = &state.queue[0].entity_id;
    let link = format!("omnira://book/{id}");
    let mut paths = Vec::new();
    let mut actor = String::new();
    let result = serve(
        |request| {
            paths.push((request.method.clone(), request.url.path().to_owned()));
            match (request.method.as_str(), request.url.path()) {
                ("GET", "/rest/v1/sync_manifest") => {
                    actor = owner(&request);
                    assert!(!actor.is_empty());
                    assert!(request.body.is_null());
                    (200, json!([]))
                }
                ("POST", "/rest/v1/synced_books") => {
                    assert_eq!(request.body["user_id"], actor);
                    assert_eq!(request.body["book_id"], *key);
                    assert_eq!(request.body["book_url"], link);
                    assert_eq!(request.body["last_read"], 42000);
                    assert_eq!(request.body["title"], "Story");
                    assert!(!request.body.to_string().contains("Private text"));
                    (201, json!([]))
                }
                ("POST", "/rest/v1/sync_manifest") => {
                    assert_eq!(request.body["user_id"], actor);
                    assert_eq!(
                        request.body["manifest"],
                        json!({"version":1,"books":[{
                            "globalId": format!("0|{link}"), "sourceId": 0, "key": link,
                            "title": "Story", "author": "Author", "favorite": false,
                            "lastModified": 42000,
                        }]})
                    );
                    assert!(!request.body.to_string().contains("Private text"));
                    (201, json!([]))
                }
                ("GET", "/rest/v1/synced_books") => {
                    assert_eq!(owner(&request), actor);
                    (200, json!([{"user_id":actor,"book_id":key}]))
                }
                _ => panic!("unexpected endpoint"),
            }
        },
        || sync_library(&db, ORIGIN.into(), "test-key".into(), true, state.revision),
    )
    .expect("sync");
    assert_eq!(
        paths
            .iter()
            .map(|(method, path)| (method.as_str(), path.as_str()))
            .collect::<Vec<_>>(),
        [
            ("GET", "/rest/v1/sync_manifest"),
            ("POST", "/rest/v1/synced_books"),
            ("GET", "/rest/v1/synced_books"),
            ("POST", "/rest/v1/sync_manifest"),
        ]
    );
    assert_eq!(result.queue, state.queue);
    let report = result.report.expect("report");
    assert_eq!((report.pushed, report.pulled), (1, 1));
}

#[test]
fn a_modified_reading_position_invalidates_an_in_flight_upload() {
    let (_tmp, db, _) = library();
    let queued = snapshot(&db);
    let result = serve(
        |request| {
            if request.method == "GET" {
                return (200, json!([]));
            }
            Connection::open(&db)
                .expect("db")
                .execute("UPDATE books SET progress=0.9,last_read=55", [])
                .expect("concurrent edit");
            (201, json!([]))
        },
        || run(&db, queued.revision),
    );
    assert_eq!(result.expect_err("stale"), STALE);
    let refreshed = snapshot(&db);
    assert_eq!(refreshed.queue[0].progress, Some(0.9));
    assert_ne!(refreshed.queue[0].id, queued.queue[0].id);
}

#[test]
fn cross_account_duplicate_and_unrecognized_remote_data_never_trigger_a_write() {
    let (_tmp, db, _) = library();
    let queued = snapshot(&db);
    for mode in 0..3 {
        let result = serve(
            |request| {
                assert_eq!(request.method, "GET");
                let mut row = json!({"user_id":owner(&request),"book_id":queued.queue[0].entity_id,"last_chapter_slug":"unknown","updated_at":1000});
                if mode == 0 {
                    row["user_id"] = json!("other");
                }
                (
                    200,
                    if mode == 1 {
                        json!([row, row])
                    } else {
                        json!([row])
                    },
                )
            },
            || run(&db, queued.revision),
        );
        assert_eq!(result.expect_err("rejected"), REMOTE);
        assert_eq!(load(&db, PLATFORM.into()).expect("state"), queued);
    }
}

#[test]
fn drive_metadata_and_digest_share_one_local_revision() {
    let (_tmp, db, _) = library();
    let initial = load(&db, PLATFORM.into()).expect("initial");
    let digest = "1".repeat(64);
    let stamp = now().expect("clock");
    let metadata = CloudDrive {
        client_id: "client-id".into(),
        ..CloudDrive::default()
    };
    transaction(&db, TransactionBehavior::Immediate, |conn| {
        update_drive_in(conn, &metadata)?;
        set_pending_drive_in(conn, Some((&digest, stamp)))?;
        assert_eq!(pending_drive_in(conn)?, Some((digest.clone(), stamp)));
        assert!(drive_in(conn)?.pending);
        Ok(())
    })
    .expect("start");
    let pending = load(&db, PLATFORM.into()).expect("pending");
    assert_eq!(pending.revision, initial.revision + 1);
    assert!(
        !serde_json::to_string(&pending)
            .expect("wire")
            .contains(&digest)
    );
    transaction(&db, TransactionBehavior::Immediate, |conn| {
        set_pending_drive_in(conn, Some((&digest, stamp - 300_000)))?;
        assert!(!drive_in(conn)?.pending);
        update_drive_in(conn, &metadata)?;
        assert!(pending_drive_in(conn)?.is_none());
        Ok(())
    })
    .expect("expire");
}

#[test]
fn legacy_text_never_crosses_the_wire_and_an_explicit_snapshot_replaces_it() {
    let (_dir, db, _) = library();
    let initial = load(&db, PLATFORM.into()).expect("load");
    let conn = Connection::open(&db).expect("library");
    conn.execute(
        "INSERT INTO cloud_changes(kind,entity_id,local_summary,local_updated)
        VALUES('library_snapshot','library','legacy private summary',1200)",
        [],
    )
    .expect("old work");
    let mut requests = 0;
    let result = serve(
        |_| {
            requests += 1;
            (200, json!([]))
        },
        || run(&db, initial.revision),
    );
    assert_eq!(result.expect_err("unbound"), "cloud.requeue");
    assert_eq!(requests, 0);
    let refreshed = snapshot(&db);
    assert_eq!(refreshed.queue.len(), 1);
    assert_eq!(refreshed.queue[0].chapter, Some(0));
    assert!(
        !serde_json::to_string(&refreshed)
            .expect("snapshot")
            .contains("legacy private summary")
    );
}

fn configure(db: &str, url: &str) {
    use crate::data::sync_config;
    let config = sync_config::load(db, None).expect("settings");
    sync_config::project(db, config.revision, url.into(), Some("test-key".into()))
        .expect("configure");
}

fn pending_conflict(db: &str) -> (String, i64) {
    let queued = snapshot(db);
    let id = queued.queue[0].id.clone();
    let conn = Connection::open(db).expect("open");
    // Keep the real capture's book, chapter and subject binding.
    conn.execute(
        "UPDATE cloud_changes SET remote_summary=local_summary,remote_chapter=local_chapter,
         remote_updated=local_updated+1000,remote_progress=0.75 WHERE id=?1",
        [&id],
    )
    .expect("record conflict");
    let review = load(db, PLATFORM.into()).expect("review");
    assert_eq!(review.conflicts[0].id, id);
    (id, review.revision)
}

fn assert_conflict_held(db: &str, id: &str, revision: i64) {
    for choice in [CloudChoice::Local, CloudChoice::Remote] {
        assert_eq!(
            resolve(db, id.into(), choice, revision).expect_err("wrong subject"),
            ACCOUNT
        );
    }
    let state = load(db, PLATFORM.into()).expect("other subject");
    assert!(state.conflicts.is_empty() && state.queue.is_empty());
    let (progress, pending): (f64, bool) = Connection::open(db)
        .expect("open")
        .query_row(
            "SELECT progress,keep_local=0 AND remote_progress=0.75
             FROM books b JOIN cloud_changes c ON b.id=c.book_id WHERE c.id=?1",
            [id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .expect("retained conflict");
    assert_eq!(progress, 0.25);
    assert!(pending);
}

#[test]
fn recapturing_a_changed_book_refreshes_only_its_owners_side_of_the_conflict() {
    let (_dir, db, book) = library();
    configure(&db, ORIGIN);
    let (id, original) = pending_conflict(&db);
    let conn = Connection::open(&db).expect("open");
    conn.execute(
        "UPDATE books SET chapter=1,progress=0.6,last_read=55 WHERE id=?1",
        [book],
    )
    .expect("keep reading after the conflict");
    let changed = status(&db).expect("reload");
    assert_ne!(changed.revision, original);
    assert_eq!(
        resolve(&db, id.clone(), CloudChoice::Remote, changed.revision)
            .expect_err("old selection cannot overwrite a new position"),
        STALE
    );

    configure(&db, "https://other.supabase.co");
    let other = snapshot(&db);
    assert!(other.conflicts.is_empty() && other.queue.is_empty());
    configure(&db, ORIGIN);
    let before = status(&db).expect("original account");
    assert_eq!(before.conflicts[0].local_progress, Some(0.25));

    let fresh = enqueue_snapshot(&db, before.revision).expect("review both positions again");
    assert!(fresh.queue.is_empty());
    assert_eq!(fresh.conflicts.len(), 1);
    let conflict = &fresh.conflicts[0];
    assert_eq!(conflict.id, id);
    assert_eq!(conflict.local_chapter, Some(1));
    assert_eq!(conflict.local_progress, Some(0.6));
    assert_eq!(conflict.remote_chapter, Some(0));
    assert_eq!(conflict.remote_progress, Some(0.75));
    assert_eq!(
        resolve(&db, id.clone(), CloudChoice::Remote, before.revision).expect_err("stale review"),
        STALE
    );
    let position = || {
        conn.query_row(
            "SELECT chapter,progress FROM books WHERE id=?1",
            [book],
            |r| Ok((r.get::<_, u32>(0)?, r.get::<_, f64>(1)?)),
        )
        .expect("read position")
    };
    assert_eq!(position(), (1, 0.6));
    let done = resolve(&db, id, CloudChoice::Remote, fresh.revision).expect("fresh decision");
    assert!(done.conflicts.is_empty() && done.queue.is_empty());
    assert_eq!(position(), (0, 0.75));
}

#[test]
fn conflict_resolution_requires_the_original_reading_project() {
    let (_dir, db, _) = library();
    configure(&db, ORIGIN);
    let (id, revision) = pending_conflict(&db);
    configure(&db, "https://other.supabase.co");
    assert_conflict_held(&db, &id, revision);
    let profile = crate::data::sync_config::load(&db, None).expect("settings");
    crate::data::sync_config::clear(&db, profile.revision).expect("clear project");
    assert_conflict_held(&db, &id, revision);
    configure(&db, ORIGIN);
    let current = load(&db, PLATFORM.into()).expect("original project");
    assert_eq!(current.conflicts[0].id, id);
    let resolved = resolve(&db, id, CloudChoice::Remote, current.revision).expect("same guest");
    assert!(resolved.conflicts.is_empty());
}

#[test]
fn unbound_progress_never_becomes_a_decision_for_the_current_guest() {
    let (_dir, db, _) = library();
    configure(&db, ORIGIN);
    let (id, revision) = pending_conflict(&db);
    let conn = Connection::open(&db).expect("open");
    for binding in [None, Some(vec![0_u8; 32])] {
        conn.execute("UPDATE cloud_changes SET scope=?1", [binding])
            .expect("unbound selection");
        assert_conflict_held(&db, &id, revision);
    }
}

#[cfg(target_os = "windows")]
#[test]
fn conflict_resolution_rechecks_the_signed_subject_even_after_review() {
    use crate::data::credentials;
    let (_dir, db, _) = library();
    configure(&db, ORIGIN);
    let sign_in = |user: &str| {
        let session = json!({"accessToken":"test-token","userId":user,"projectUrl":ORIGIN});
        credentials::replace(&db, credentials::KEYS[1], Some(session.to_string())).expect("vault");
    };
    sign_in("a");
    let (id, revision) = pending_conflict(&db);
    sign_in("b");
    assert_conflict_held(&db, &id, revision);
    credentials::replace(&db, credentials::KEYS[1], None).expect("sign out");
    assert_conflict_held(&db, &id, revision);
    sign_in("a");
    configure(&db, "https://other.supabase.co");
    assert_conflict_held(&db, &id, revision);
    configure(&db, ORIGIN);
    let current = load(&db, PLATFORM.into()).expect("original account");
    assert_eq!(current.conflicts[0].id, id);
    let resolved = resolve(&db, id.clone(), CloudChoice::Local, current.revision).expect("local");
    assert_eq!(resolved.queue[0].id, id);
}

#[test]
fn replacing_or_clearing_a_public_key_invalidates_a_pending_transfer() {
    use crate::data::sync_config;
    let (_dir, db, _) = library();
    configure(&db, ORIGIN);
    let queued = snapshot(&db);
    let config = sync_config::load(&db, None).expect("settings");
    let changed = sync_config::project(
        &db,
        config.revision,
        ORIGIN.into(),
        Some("rotated-key".into()),
    )
    .expect("rotate");
    serve(
        |_| panic!("A stale approval must not send a request"),
        || {
            assert_eq!(run(&db, queued.revision).expect_err("rotated"), ACCOUNT);
            sync_config::clear(&db, changed.revision).expect("clear");
            assert_eq!(run(&db, queued.revision).expect_err("cleared"), ACCOUNT);
        },
    );
}

#[test]
fn changing_anonymous_projects_requires_a_fresh_explicit_selection() {
    let (_dir, db, _) = library();
    configure(&db, "https://other.supabase.co");
    let queued = snapshot(&db);
    configure(&db, ORIGIN);
    let mut requests = 0;
    let result = serve(
        |_| {
            requests += 1;
            (200, json!([]))
        },
        || run(&db, queued.revision),
    );
    assert_eq!(result.expect_err("changed guest"), "cloud.requeue");
    assert_eq!(requests, 0);
    let refreshed = snapshot(&db);
    assert_ne!(refreshed.queue[0].id, queued.queue[0].id);
    let complete = serve(|_| (200, json!([])), || run(&db, refreshed.revision)).expect("confirmed");
    assert!(complete.queue.is_empty());
}

#[cfg(target_os = "windows")]
#[test]
fn encrypted_supabase_session_cannot_be_reused_for_a_different_endpoint_or_account() {
    use crate::data::credentials;
    let (_dir, db, _) = library();
    configure(&db, ORIGIN);
    let queued = snapshot(&db);
    let save = |project: Option<&str>, user: &str| {
        let mut session = json!({"accessToken":"synthetic-secret","userId":user});
        if let Some(url) = project {
            session["projectUrl"] = json!(url);
        }
        credentials::replace(&db, credentials::KEYS[1], Some(session.to_string()))
            .expect("test vault");
    };
    let mut requests = 0;
    serve(
        |_| {
            requests += 1;
            (200, json!([]))
        },
        || {
            save(None, "a");
            assert_eq!(run(&db, queued.revision).expect_err("unbound"), ACCOUNT);
            save(Some("https://other.supabase.co"), "a");
            assert_eq!(
                run(&db, queued.revision).expect_err("wrong endpoint"),
                ACCOUNT
            );
            save(Some(ORIGIN), "a");
            assert_eq!(
                run(&db, queued.revision).expect_err("guest changed"),
                "cloud.requeue"
            );
            let signed = snapshot(&db);
            save(Some(ORIGIN), "b");
            assert_eq!(
                run(&db, signed.revision).expect_err("different user"),
                "cloud.requeue"
            );
            save(Some(ORIGIN), "a");
            configure(&db, "https://new.supabase.co");
            assert_eq!(
                run(&db, signed.revision).expect_err("configured endpoint changed"),
                ACCOUNT
            );
        },
    );
    assert_eq!(requests, 0);
}

#[cfg(target_os = "windows")]
#[test]
fn an_old_session_cannot_prevent_offline_capture_or_later_authorize_the_wrong_account() {
    use crate::data::credentials;
    let (_tmp, db, _) = library();
    credentials::replace(
        &db,
        credentials::KEYS[1],
        Some(json!({"userId":"reader","accessToken":"old"}).to_string()),
    )
    .expect("legacy vault");
    let waiting = snapshot(&db);
    assert_eq!(waiting.queue.len(), 1);
    credentials::replace(
        &db,
        credentials::KEYS[1],
        Some(json!({"userId":"reader","projectUrl":ORIGIN,"accessToken":"fresh"}).to_string()),
    )
    .expect("bound vault");
    let mut requests = 0;
    let outcome = serve(
        |_| {
            requests += 1;
            (200, json!([]))
        },
        || run(&db, waiting.revision),
    );
    assert_eq!(
        outcome.expect_err("fresh capture required"),
        "cloud.requeue"
    );
    assert_eq!(requests, 0);
}

#[test]
fn a_changed_remote_version_cannot_be_acknowledged_by_an_empty_successful_patch() {
    let (_tmp, db, _) = library();
    let pending = snapshot(&db);
    let key = &pending.queue[0].entity_id;
    let slug = Connection::open(&db)
        .expect("db")
        .query_row("SELECT local_summary FROM cloud_changes", [], |r| {
            r.get::<_, String>(0)
        })
        .expect("slug");
    let result = serve(
        |request| {
            if request.method == "GET" {
                return (
                    200,
                    json!([{"user_id":owner(&request),"book_id":key,"last_chapter_slug":slug,
                "last_scroll_position":0.01,"updated_at":41000}]),
                );
            }
            assert_eq!(request.method, "PATCH");
            assert!(
                request
                    .url
                    .query_pairs()
                    .any(|(key, value)| key == "updated_at" && value == "eq.41000")
            );
            (200, json!([]))
        },
        || run(&db, pending.revision),
    )
    .expect("preserve work");
    assert_eq!(result.queue[0].failure, Some(CloudFailure::Rejected));
    let report = result.report.expect("report");
    assert_eq!((report.pushed, report.failed), (0, 1));
}

#[test]
fn empty_split_timestamp_project_retries_only_a_rejected_timestamp_encoding() {
    let (_tmp, db, _) = library();
    let pending = snapshot(&db);
    let mut writes = 0;
    let result = serve(
        |request| {
            if request.method == "GET" {
                return (200, json!([]));
            }
            writes += 1;
            if writes == 1 {
                assert_eq!(request.body["updated_at"], 42000);
                return (400, json!({"code":"22007"}));
            }
            assert_eq!(request.body["updated_at"], "1970-01-01T00:00:42.000Z");
            (201, json!([]))
        },
        || run(&db, pending.revision),
    )
    .expect("split");
    assert_eq!(writes, 2);
    assert!(result.queue.is_empty());
}

#[test]
fn entered_reading_after_snapshot_requires_an_explicit_new_capture_before_any_pull() {
    let (_tmp, db, _) = library();
    let initial = snapshot(&db);
    Connection::open(&db)
        .expect("db")
        .execute("UPDATE books SET progress=0.87,last_read=66", [])
        .expect("read");
    let queue = load(&db, PLATFORM.into()).expect("reload");
    assert_ne!(queue.revision, initial.revision);
    let mut requests = 0;
    let result = serve(
        |_| {
            requests += 1;
            (200, json!([]))
        },
        || run(&db, queue.revision),
    );
    assert_eq!(result.expect_err("stale snapshot"), "cloud.requeue");
    assert_eq!(requests, 0);
}

#[test]
fn http_development_projects_must_be_explicitly_configured() {
    let (_dir, db, _) = library();
    let url = "http://localhost:54321";
    let key = "test-key";
    let revision = load(&db, PLATFORM.into()).expect("initial").revision;
    let check = || {
        let project = account::Account::open(&db, url, key.into(), false)?;
        project.check(&Connection::open(&db).expect("db"), revision)
    };
    assert!(
        check().is_err(),
        "fresh headless API cannot target a local service"
    );
    configure(&db, url);
    assert_eq!(check(), Ok(()));
    configure(&db, "http://127.0.0.1:54321");
    assert!(
        check().is_err(),
        "an approved hostname cannot silently change"
    );
}
