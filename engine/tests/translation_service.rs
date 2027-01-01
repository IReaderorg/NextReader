use omnira_engine::{
    api,
    data::{reading_rules, sqlite::evict_path, translation_service as service, translations},
    domain::{
        Chapter,
        reading_preferences::ReadingServer,
        reading_rules::{RuleKind, TermType, TextRule},
        translation_service::{
            TranslationAction as Action, TranslationIssue as Issue, TranslationRequest,
            TranslationTaskRecord, TranslationTaskStatus as Status, bilingual,
        },
        translations::TranslationRecord,
    },
};
use rusqlite::Connection;
use serde_json::{Value, json};
use std::{
    io::{BufRead, BufReader, Read, Write},
    net::{TcpListener, TcpStream},
    sync::mpsc,
    thread,
    time::{Duration, Instant},
};

const WAIT: Duration = Duration::from_secs(10);

#[path = "translation_service/following.rs"]
mod following;

struct Fixture {
    _root: tempfile::TempDir,
    db: String,
    book: u32,
    listener: TcpListener,
    revision: i64,
}

impl Drop for Fixture {
    fn drop(&mut self) {
        evict_path(&self.db);
    }
}

impl Fixture {
    fn new(provider: &str, body: &str) -> Self {
        let root = tempfile::tempdir().expect("library");
        let db = root
            .path()
            .join("translations.sqlite")
            .display()
            .to_string();
        let book = api::save_book(
            db.clone(),
            "Harbor".into(),
            "Author".into(),
            vec![
                Chapter {
                    title: "One".into(),
                    text: body.into(),
                },
                Chapter {
                    title: "Two".into(),
                    text: "Two".into(),
                },
            ],
        )
        .expect("book")
        .id;
        let listener = TcpListener::bind("127.0.0.1:0").expect("listen");
        listener.set_nonblocking(true).expect("nonblocking");
        let server = ReadingServer {
            endpoint: format!("http://{}", listener.local_addr().expect("address")),
            source: "auto".into(),
            target: "fr".into(),
            provider: provider.into(),
            model: "fixture".into(),
            prompt: "Keep honorifics.".into(),
            tuning: None,
        };
        let revision = reading_rules::set_server(&db, Some(server), 0)
            .expect("server")
            .revision;
        Self {
            _root: root,
            db,
            book,
            listener,
            revision,
        }
    }

    fn request(&self) -> TranslationRequest {
        TranslationRequest {
            book_id: self.book,
            chapter_indices: vec![0],
            text: None,
            use_glossary: true,
            revision: self.revision,
            approved: true,
            api_key: "test-key".into(),
        }
    }

    fn wait(&self, id: &str, status: Status) -> TranslationTaskRecord {
        let until = Instant::now() + WAIT;
        loop {
            let mut state = service::state(&self.db).expect("queue state");
            let row = state
                .tasks
                .iter_mut()
                .find(|row| row.id == id)
                .expect("task");
            if row.status == status {
                return row.clone();
            }
            assert!(
                Instant::now() < until,
                "Expected {status:?}, observed {:?} {:?}",
                row.status,
                row.issue
            );
            thread::sleep(Duration::from_millis(5));
        }
    }

    fn serve(
        &self,
        count: usize,
        mut respond: impl FnMut(usize, String, Value) -> (u16, String) + Send + 'static,
    ) -> thread::JoinHandle<()> {
        self.serve_with_headers(count, move |index, header, body| {
            let (status, data) = respond(index, header, body);
            (status, Vec::new(), data)
        })
    }

    fn serve_with_headers(
        &self,
        count: usize,
        mut respond: impl FnMut(usize, String, Value) -> (u16, Vec<(String, String)>, String)
        + Send
        + 'static,
    ) -> thread::JoinHandle<()> {
        let listener = self.listener.try_clone().expect("listener");
        thread::spawn(move || {
            for index in 0..count {
                let mut socket = accept(&listener);
                let (header, body) = read_request(&socket);
                let (status, extra_headers, data) = respond(index, header, body);
                let mut head = format!(
                    "HTTP/1.1 {status} Result\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: {}\r\n",
                    data.len()
                );
                for (name, value) in extra_headers {
                    head.push_str(&format!("{name}: {value}\r\n"));
                }
                head.push_str("\r\n");
                let _ = socket.write_all(head.as_bytes());
                let _ = socket.write_all(data.as_bytes());
            }
        })
    }
}

fn accept(listener: &TcpListener) -> TcpStream {
    let until = Instant::now() + WAIT;
    loop {
        match listener.accept() {
            Ok((socket, _)) => {
                socket.set_nonblocking(false).expect("blocking client");
                socket.set_read_timeout(Some(WAIT)).expect("read timeout");
                return socket;
            }
            Err(error)
                if error.kind() == std::io::ErrorKind::WouldBlock && Instant::now() < until =>
            {
                thread::sleep(Duration::from_millis(5));
            }
            Err(error) => panic!("missing local request: {error}"),
        }
    }
}

fn read_request(socket: &TcpStream) -> (String, Value) {
    let mut reader = BufReader::new(socket);
    let mut header = String::new();
    while !header.ends_with("\r\n\r\n") {
        assert!(reader.read_line(&mut header).expect("header") > 0);
    }
    let size = header
        .lines()
        .filter_map(|line| line.split_once(':'))
        .find(|(name, _)| name.eq_ignore_ascii_case("content-length"))
        .expect("size")
        .1
        .trim()
        .parse::<usize>()
        .expect("length");
    assert!(size <= 64 * 1024);
    let mut bytes = vec![0; size];
    reader.read_exact(&mut bytes).expect("body");
    (header, serde_json::from_slice(&bytes).expect("json"))
}

#[test]
fn queued_translation_correlates_with_the_provider_without_logging_private_data() {
    use omnira_engine::data::{
        telemetry::{self, Layer, Level, Trace},
        trace_scope,
    };

    let content = "private passage";
    let fixture = Fixture::new("libreTranslate", content);
    let root = fixture._root.path();
    telemetry::configure(root, Level::Detailed).expect("enable");
    let parent = Trace::start(root, None, Layer::Bridge, "translation_start").expect("trace");
    service::control(&fixture.db, Action::Pause, None, None).expect("pause");
    let id = trace_scope::during(Some(&parent), || {
        service::start(&fixture.db, fixture.request())
    })
    .expect("submit")
    .submitted
    .remove(0);
    let server = fixture.serve(1, |_, _, _| (429, "private provider detail".into()));
    service::control(&fixture.db, Action::Resume, None, None).expect("resume");
    assert_eq!(fixture.wait(&id, Status::Failed).issue, Some(Issue::Busy));
    server.join().expect("server");
    let events = telemetry::events(root, Some(parent.id())).expect("profile events");
    let worker = events
        .iter()
        .find(|row| row.layer == Layer::Worker)
        .expect("worker");
    let http = events
        .iter()
        .find(|row| row.layer == Layer::Http)
        .expect("provider");
    for event in [worker, http] {
        assert_eq!(event.operation, "translation");
        assert_eq!(event.error.as_deref(), Some("busy"));
    }
    assert!(worker.queue_us.is_some());
    assert_eq!(http.request_bytes, Some(content.len() as u64));
    let report = serde_json::to_string(&events).expect("report");
    for private in [
        id.as_str(),
        content,
        "test-key",
        "private provider detail",
        "127.0.0.1",
    ] {
        assert!(!report.contains(private));
    }
}

#[test]
fn retry_keeps_validated_batches_and_only_publishes_the_complete_chapter() {
    let fixture = Fixture::new(
        "libreTranslate",
        &format!("{}\n\n  final", "a".repeat(2000)),
    );
    let server = fixture.serve(3, |index, header, body| {
        assert!(header.starts_with("POST /translate "));
        assert!(!header.contains("test-key"));
        assert_eq!(body["format"], "text");
        assert_eq!(body["target"], "fr");
        assert_eq!(
            body["api_key"],
            if index == 2 {
                "replacement"
            } else {
                "test-key"
            }
        );
        if index == 0 {
            assert_eq!(body["q"], json!(["a".repeat(2000)]));
            return (200, json!({"translatedText": "premier"}).to_string());
        }
        assert_eq!(body["q"], json!(["final"]));
        if index == 1 {
            return (429, "private provider detail".into());
        }
        (200, json!({"translatedText": ["dernier"]}).to_string())
    });
    let id = service::start(&fixture.db, fixture.request())
        .expect("queue")
        .submitted
        .remove(0);
    let failed = fixture.wait(&id, Status::Failed);
    assert_eq!(
        (failed.done, failed.total, failed.issue),
        (1, 2, Some(Issue::Busy))
    );
    assert!(
        translations::get(&fixture.db, fixture.book, 0, true)
            .expect("no partials")
            .is_none()
    );
    // A copy opened under another path has none of the original session's
    // process-local keys. Simulate an interrupted worker at checkpoint 1.
    let recovered = fixture
        ._root
        .path()
        .join("recovered.sqlite")
        .display()
        .to_string();
    let sql = Connection::open(&fixture.db).expect("sql");
    sql.execute("VACUUM INTO ?1", [&recovered])
        .expect("snapshot");
    let copied = Connection::open(&recovered).expect("reopen");
    copied
        .execute(
            "UPDATE translation_jobs SET status='running',issue=NULL",
            [],
        )
        .expect("interrupted");
    let contents = std::fs::read(&recovered).expect("database");
    for denied in ["test-key", "private provider detail"] {
        assert!(
            !contents
                .windows(denied.len())
                .any(|w| w == denied.as_bytes())
        );
    }
    let restored = service::state(&recovered).expect("recover");
    assert_eq!(restored.tasks[0].issue, Some(Issue::Interrupted));
    assert_eq!(restored.tasks[0].done, 1);
    service::control(
        &recovered,
        Action::Retry,
        Some(id.clone()),
        Some("replacement".into()),
    )
    .expect("resume");
    let mut resumed = fixture;
    evict_path(&resumed.db);
    resumed.db = recovered;
    let completed = resumed.wait(&id, Status::Completed);
    assert!(completed.saved);
    assert_eq!(completed.done, 2);
    assert_eq!(
        translations::get(&resumed.db, resumed.book, 0, true)
            .expect("saved")
            .expect("chapter")
            .text,
        "premier\n\n  dernier"
    );
    server.join().expect("local provider");
    assert!(resumed.listener.accept().is_err());
}

#[test]
fn consent_snapshot_is_mandatory_and_a_paused_job_will_not_switch_providers() {
    let fixture = Fixture::new("libreTranslate", "private chapter");
    let mut request = fixture.request();
    request.approved = false;
    assert_eq!(
        service::start(&fixture.db, request).expect_err("no consent"),
        "translation.rejected"
    );
    let mut request = fixture.request();
    request.text = Some("different original".into());
    assert_eq!(
        service::start(&fixture.db, request).expect_err("stale original"),
        "translation.stale"
    );
    service::control(&fixture.db, Action::Pause, None, None).expect("pause");
    let mut request = fixture.request();
    request.chapter_indices = vec![0, 0, 1];
    let queued = service::start(&fixture.db, request).expect("enqueue");
    assert_eq!(queued.tasks.len(), 2);
    let dup = service::start(&fixture.db, fixture.request()).expect("deduplicate");
    assert_eq!(dup.submitted[0], queued.submitted[0]);
    reading_rules::reset(&fixture.db, fixture.revision).expect("change settings");
    service::control(&fixture.db, Action::Resume, None, None).expect("resume");
    for id in queued.submitted {
        assert_eq!(fixture.wait(&id, Status::Failed).issue, Some(Issue::Stale));
        assert_eq!(
            service::control(&fixture.db, Action::Retry, Some(id.clone()), None)
                .expect_err("stale"),
            "translation.stale"
        );
        service::control(&fixture.db, Action::Dismiss, Some(id), None).expect("dismiss");
    }
    assert!(fixture.listener.accept().is_err());
}

#[test]
fn speech_is_transient_and_uses_approved_glossary_while_background_work_is_paused() {
    let fixture = Fixture::new("openAiCompatible", "Sea");
    let rule = TextRule {
        id: String::new(),
        kind: RuleKind::Glossary,
        book_id: Some(fixture.book),
        term_type: TermType::Custom,
        source: "Sea".into(),
        target: "Ocean".into(),
        enabled: true,
        match_case: false,
        is_regex: false,
        note: String::new(),
    };
    let revision = reading_rules::put(&fixture.db, rule, fixture.revision)
        .expect("glossary")
        .revision;
    let server = fixture.serve(1, |_, header, body| {
        assert!(header.starts_with("POST /v1/chat/completions "));
        assert!(
            header
                .to_ascii_lowercase()
                .contains("authorization: bearer test-key")
        );
        assert_eq!(body["model"], "fixture");
        assert!(
            body["messages"][0]["content"]
                .as_str()
                .expect("prompt")
                .ends_with("Keep honorifics.")
        );
        assert_eq!(body["messages"][1]["content"], "[\"Ocean\"]");
        (
            200,
            json!({"choices":[{"message":{"content":"```json\n[\"Mer\"]\n```"}}]}).to_string(),
        )
    });
    service::control(&fixture.db, Action::Pause, None, None).expect("pause background");
    let mut request = fixture.request();
    request.revision = revision;
    request.chapter_indices.clear();
    request.text = Some("Sea".into());
    let id = service::start(&fixture.db, request)
        .expect("speech")
        .submitted
        .remove(0);
    let row = fixture.wait(&id, Status::Completed);
    assert!(row.foreground && !row.saved);
    assert_eq!(
        service::result(&fixture.db, &id).expect("speech result"),
        "Mer"
    );
    assert!(
        translations::list(&fixture.db, None)
            .expect("saved")
            .is_empty()
    );
    service::control(&fixture.db, Action::Dismiss, Some(id.clone()), None).expect("discard speech");
    assert!(service::result(&fixture.db, &id).is_err());
    server.join().expect("provider");
}

#[test]
fn cancelling_an_inflight_deepl_call_drops_its_late_reply_and_prevents_the_next_request() {
    let fixture = Fixture::new("deepL", &"z".repeat(2100));
    let (sent, received) = mpsc::channel();
    let (ready, hold) = mpsc::channel();
    let server = fixture.serve(2, move |index, header, body| {
        assert!(header.starts_with("POST /v2/translate "));
        assert!(
            header
                .to_ascii_lowercase()
                .contains("authorization: deepl-auth-key test-key")
        );
        assert!(body.get("source_lang").is_none());
        assert_eq!(body["target_lang"], "FR");
        if index == 0 {
            sent.send(()).expect("signal");
            hold.recv_timeout(WAIT).expect("release");
        } else {
            assert_eq!(body["text"], json!(["Two"]));
        }
        (200, json!({"translations":[{"text":"Deux"}]}).to_string())
    });
    let mut request = fixture.request();
    request.chapter_indices = vec![0, 1];
    let queued = service::start(&fixture.db, request).expect("queue");
    received.recv_timeout(WAIT).expect("inflight");
    service::control(
        &fixture.db,
        Action::Cancel,
        Some(queued.submitted[0].clone()),
        None,
    )
    .expect("cancel");
    ready.send(()).expect("finish request");
    fixture.wait(&queued.submitted[1], Status::Completed);
    let cancelled = fixture.wait(&queued.submitted[0], Status::Cancelled);
    assert!(!cancelled.saved);
    assert!(
        translations::get(&fixture.db, fixture.book, 0, true)
            .expect("lookup")
            .is_none()
    );
    server.join().expect("provider");
}

#[test]
fn bilingual_paragraphs_preserve_single_line_breaks_and_unmatched_tails() {
    assert_eq!(
        bilingual(
            "One\r\nLine\r\n  \r\nTwo\n\nThree".into(),
            "Un\n\nDeux".into()
        )
        .expect("interleave"),
        "One\r\nLine\n\nUn\n\nTwo\n\nDeux\n\nThree"
    );
    assert_eq!(
        bilingual(" \n\n".into(), " One \n".into()).expect("empty"),
        " One \n"
    );
}

#[test]
fn dismiss_aborts_a_blocked_foreground_connection() {
    let fixture = Fixture::new("libreTranslate", "Sea");
    let mut request = fixture.request();
    request.text = Some("Sea".into());
    let id = service::start(&fixture.db, request)
        .expect("start")
        .submitted
        .remove(0);
    let mut socket = accept(&fixture.listener);
    let (_, payload) = read_request(&socket);
    assert_eq!(payload["q"], json!(["Sea"]));
    let cancelled =
        service::control(&fixture.db, Action::Dismiss, Some(id.clone()), None).expect("dismiss");
    assert!(cancelled.tasks.is_empty());
    assert!(service::result(&fixture.db, &id).is_err());
    socket
        .set_read_timeout(Some(Duration::from_secs(3)))
        .expect("timeout");
    let result = socket.read(&mut [0; 1]);
    assert!(
        matches!(result, Ok(0))
            || result.is_err_and(|e| matches!(
                e.kind(),
                std::io::ErrorKind::ConnectionReset | std::io::ErrorKind::ConnectionAborted
            ))
    );
}

#[test]
fn chunked_overflow_and_private_remote_errors_never_publish() {
    let fixture = Fixture::new("libreTranslate", "Sea");
    let id = service::start(&fixture.db, fixture.request())
        .expect("queue")
        .submitted
        .remove(0);
    let mut socket = accept(&fixture.listener);
    read_request(&socket);
    let body = " ".repeat(256 * 1024 + 1);
    let _ = write!(
        socket,
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n{:x}\r\n{body}\r\n0\r\n\r\n",
        body.len()
    );
    drop(socket);
    assert_eq!(
        fixture.wait(&id, Status::Failed).issue,
        Some(Issue::TooLarge)
    );
    let errors = [
        (401, Issue::Credentials),
        (422, Issue::Rejected),
        (413, Issue::TooLarge),
        (302, Issue::Unavailable),
        (500, Issue::Unavailable),
        (200, Issue::BadResponse),
    ];
    let server = fixture.serve(errors.len(), move |i, _, payload| {
        assert!(payload.get("api_key").is_none());
        (errors[i].0, "private upstream detail".into())
    });
    for (_, issue) in errors {
        service::control(&fixture.db, Action::Retry, Some(id.clone()), None).expect("manual retry");
        let task = fixture.wait(&id, Status::Failed);
        assert_eq!(task.issue, Some(issue));
        assert_eq!(task.done, 0);
        assert!(
            !serde_json::to_string(&task)
                .expect("state")
                .contains("private upstream")
        );
    }
    server.join().expect("local provider");
    assert!(
        translations::list(&fixture.db, None)
            .expect("saved")
            .is_empty()
    );
}

#[test]
fn a_stale_chapter_cannot_be_published_after_the_provider_returns() {
    let fixture = Fixture::new("libreTranslate", "Sea");
    let id = service::start(&fixture.db, fixture.request())
        .expect("queue")
        .submitted
        .remove(0);
    let mut socket = accept(&fixture.listener);
    read_request(&socket);
    let sql = Connection::open(&fixture.db).expect("sql");
    sql.execute("UPDATE chapters SET body='Changed' WHERE ordinal=0", [])
        .expect("replace");
    let data = json!({"translatedText":"Mer"}).to_string();
    write!(
        socket,
        "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: {}\r\n\r\n{data}",
        data.len()
    )
    .expect("reply");
    let task = fixture.wait(&id, Status::Failed);
    assert_eq!(task.issue, Some(Issue::Stale));
    assert!(
        translations::list(&fixture.db, None)
            .expect("saved")
            .is_empty()
    );
    assert_eq!(
        service::control(&fixture.db, Action::Retry, Some(id), None).expect_err("reapproval"),
        "translation.stale"
    );
    assert!(fixture.listener.accept().is_err());
}

#[test]
fn failed_publish_retries_only_the_write_and_preserves_a_foreground_result() {
    let fixture = Fixture::new("libreTranslate", "Sea");
    let sql = Connection::open(&fixture.db).expect("sql");
    sql.execute_batch(
        "CREATE TRIGGER blocked BEFORE INSERT ON saved_translations
        BEGIN SELECT RAISE(ABORT,'interrupted'); END;",
    )
    .expect("fault");
    let server = fixture.serve(2, |_, _, _| {
        (200, json!({"translatedText":"Mer"}).to_string())
    });
    let id = service::start(&fixture.db, fixture.request())
        .expect("queue")
        .submitted
        .remove(0);
    let failed = fixture.wait(&id, Status::Failed);
    assert_eq!(
        (failed.done, failed.total, failed.issue),
        (1, 1, Some(Issue::Storage))
    );
    let mut foreground = fixture.request();
    foreground.chapter_indices = vec![1];
    foreground.text = Some("Two".into());
    let view = service::start(&fixture.db, foreground)
        .expect("foreground")
        .submitted
        .remove(0);
    let unsaved = fixture.wait(&view, Status::Completed);
    assert_eq!(
        (unsaved.saved, unsaved.issue),
        (false, Some(Issue::Storage))
    );
    assert_eq!(
        service::result(&fixture.db, &view).expect("local result"),
        "Mer"
    );
    service::control(&fixture.db, Action::Dismiss, Some(view), None).expect("dismiss");
    server.join().expect("provider");
    sql.execute_batch("DROP TRIGGER blocked").expect("retry");
    service::control(&fixture.db, Action::Retry, Some(id.clone()), None).expect("retry");
    assert!(fixture.wait(&id, Status::Completed).saved);
    assert_eq!(
        translations::list(&fixture.db, None).expect("saved").len(),
        1
    );
    assert!(fixture.listener.accept().is_err());
    assert_eq!(
        sql.query_row("SELECT count(*) FROM translation_fragments", [], |r| r
            .get::<_, u32>(0))
            .expect("fragments"),
        0
    );
}

#[test]
fn invalid_batch_is_atomic_and_never_touches_a_provider() {
    let fixture = Fixture::new("libreTranslate", "Sea");
    for (indices, error) in [
        (vec![0, 42], "translation.stale"),
        (vec![1; 257], "translation.tooLarge"),
        (vec![], "translation.rejected"),
    ] {
        let mut request = fixture.request();
        request.chapter_indices = indices;
        assert_eq!(
            service::start(&fixture.db, request).expect_err("invalid batch"),
            error
        );
    }
    let mut request = fixture.request();
    request.api_key = "private\nheader".into();
    assert_eq!(
        service::start(&fixture.db, request).expect_err("credentials"),
        "translation.credentials"
    );
    assert!(service::state(&fixture.db).expect("state").tasks.is_empty());
    assert!(fixture.listener.accept().is_err());
}

#[test]
fn pause_waits_for_the_current_checkpoint_and_resume_never_rebills_it() {
    let fixture = Fixture::new("libreTranslate", &format!("{}\nend", "x".repeat(2000)));
    let (sent, received) = mpsc::channel();
    let (ready, hold) = mpsc::channel();
    let server = fixture.serve(2, move |index, _, body| {
        if index == 0 {
            assert_eq!(body["q"], json!(["x".repeat(2000)]));
            sent.send(()).expect("signal");
            hold.recv_timeout(WAIT).expect("release");
        } else {
            assert_eq!(body["q"], json!(["end"]));
        }
        (200, json!({"translatedText": ["ok"]}).to_string())
    });
    let id = service::start(&fixture.db, fixture.request())
        .expect("queue")
        .submitted
        .remove(0);
    received.recv_timeout(WAIT).expect("first dispatched");
    service::control(&fixture.db, Action::Pause, None, None).expect("pause");
    ready.send(()).expect("checkpoint");
    let paused = fixture.wait(&id, Status::Queued);
    assert_eq!((paused.done, paused.total), (1, 2));
    service::control(&fixture.db, Action::Resume, None, None).expect("resume");
    assert!(fixture.wait(&id, Status::Completed).saved);
    server.join().expect("server");
    let cleared = service::control(&fixture.db, Action::Clear, None, None).expect("clear finished");
    assert!(cleared.tasks.is_empty());
    assert_eq!(
        translations::list(&fixture.db, None)
            .expect("chapter retained")
            .len(),
        1
    );
}

#[test]
fn worker_claim_failure_can_be_retried_without_orphaning_the_active_queue() {
    let fixture = Fixture::new("libreTranslate", "Sea");
    let sql = Connection::open(&fixture.db).expect("sql");
    sql.execute_batch("CREATE TRIGGER blocked BEFORE UPDATE OF status ON translation_jobs WHEN NEW.status='running'
        BEGIN SELECT RAISE(ABORT,'interrupted'); END;").expect("fault");
    let id = service::start(&fixture.db, fixture.request())
        .expect("queue")
        .submitted
        .remove(0);
    let failed = fixture.wait(&id, Status::Failed);
    assert_eq!(failed.issue, Some(Issue::Storage));
    assert!(fixture.listener.accept().is_err());
    sql.execute_batch("DROP TRIGGER blocked")
        .expect("clear fault");
    let server = fixture.serve(1, |_, _, _| {
        (200, json!({"translatedText":"Mer"}).to_string())
    });
    service::control(&fixture.db, Action::Retry, Some(id.clone()), None).expect("retry");
    assert!(fixture.wait(&id, Status::Completed).saved);
    server.join().expect("server");
}

#[test]
fn malformed_saved_provider_is_never_displayed_or_used_and_can_be_replaced_or_reset() {
    let fixture = Fixture::new("libreTranslate", "Sea");
    let current = reading_rules::load(&fixture.db).expect("settings");
    let sql = Connection::open(&fixture.db).expect("sql");
    let corrupt = || {
        sql.execute(
            "UPDATE reading_server SET endpoint='http://user:private@127.0.0.1/translate'",
            [],
        )
        .expect("damage");
        assert_eq!(
            reading_rules::load(&fixture.db).expect_err("unsafe provider"),
            "rules.server"
        );
    };
    corrupt();
    assert_eq!(
        service::start(&fixture.db, fixture.request()).expect_err("no transmission"),
        "translation.rejected"
    );
    let revision = reading_rules::revision(&fixture.db).expect("revision available");
    let fixed =
        reading_rules::set_server(&fixture.db, current.server.clone(), revision).expect("replace");
    assert_eq!(fixed.server, current.server);
    assert_eq!(fixed.rules, current.rules);
    corrupt();
    let reset = reading_rules::reset(&fixture.db, fixed.revision).expect("reset");
    assert!(reset.server.is_none());
    assert!(fixture.listener.accept().is_err());
}

#[test]
fn another_process_can_observe_work_without_stealing_it_and_late_results_do_not_overwrite_a_retry()
{
    let fixture = Fixture::new("libreTranslate", "Sea");
    let id = service::start(&fixture.db, fixture.request())
        .expect("queue")
        .submitted
        .remove(0);
    let mut socket = accept(&fixture.listener);
    read_request(&socket);
    let sql = Connection::open(&fixture.db).expect("sql");
    sql.execute(
        "UPDATE translation_jobs SET owner=lower(hex(randomblob(16))) WHERE id=?1",
        [&id],
    )
    .expect("another process");
    let foreign = service::state(&fixture.db).expect("observe");
    assert_eq!(foreign.tasks[0].issue, Some(Issue::Interrupted));
    let remaining =
        service::control(&fixture.db, Action::Clear, None, None).expect("clear finished");
    assert_eq!(remaining.tasks[0].id, id);
    assert_eq!(
        sql.query_row(
            "SELECT status FROM translation_jobs WHERE id=?1",
            [&id],
            |r| r.get::<_, String>(0)
        )
        .expect("state"),
        "running"
    );
    let late = json!({"translatedText":"stale output"}).to_string();
    let _ = write!(
        socket,
        "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: {}\r\n\r\n{late}",
        late.len()
    );
    let server = fixture.serve(1, |_, _, _| {
        (200, json!({"translatedText":"Mer"}).to_string())
    });
    service::control(&fixture.db, Action::Retry, Some(id.clone()), None).expect("explicit retry");
    assert!(fixture.wait(&id, Status::Completed).saved);
    assert_eq!(
        translations::get(&fixture.db, fixture.book, 0, true)
            .expect("saved")
            .expect("translation")
            .text,
        "Mer"
    );
    server.join().expect("server");
}

fn manual_translation(db: &str, book: u32, text: &str) -> TranslationRecord {
    translations::save(
        db,
        TranslationRecord {
            book_id: book,
            chapter_index: 0,
            title: "One".into(),
            source_lang: "auto".into(),
            target_lang: "fr".into(),
            source_hash: String::new(),
            text: text.into(),
            updated_at_ms: 123,
        },
        Some("Sea".into()),
    )
    .expect("manual save");
    translations::get(db, book, 0, true)
        .expect("lookup")
        .expect("saved translation")
}

#[test]
fn same_stamp_translation_edit_survives_a_late_result_and_retry() {
    for foreground in [false, true] {
        let fixture = Fixture::new("libreTranslate", "Sea");
        let prior = manual_translation(&fixture.db, fixture.book, "Bleu");
        let mut request = fixture.request();
        if foreground {
            request.text = Some("Sea".into());
        }
        let id = service::start(&fixture.db, request)
            .expect("replace")
            .submitted
            .remove(0);
        let mut socket = accept(&fixture.listener);
        read_request(&socket);
        let edit = manual_translation(&fixture.db, fixture.book, "Vert");
        assert_eq!(prior.updated_at_ms, edit.updated_at_ms);
        assert_eq!(prior.text.len(), edit.text.len());
        let reply = json!({"translatedText":"Gris"}).to_string();
        write!(
            socket,
            "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: {}\r\n\r\n{reply}",
            reply.len()
        )
        .expect("late result");
        assert_eq!(fixture.wait(&id, Status::Failed).issue, Some(Issue::Stale));
        assert_eq!(
            service::control(&fixture.db, Action::Retry, Some(id), None).expect_err("stale"),
            "translation.stale"
        );
        assert_eq!(
            translations::get(&fixture.db, fixture.book, 0, true).expect("retained"),
            Some(edit)
        );
        assert!(fixture.listener.accept().is_err());
    }
}

#[test]
fn same_stamp_translation_edit_blocks_a_cancelled_or_interrupted_replacement() {
    let fixture = Fixture::new("libreTranslate", "Sea");
    manual_translation(&fixture.db, fixture.book, "Bleu");
    let id = service::start(&fixture.db, fixture.request())
        .expect("replace")
        .submitted
        .remove(0);
    let socket = accept(&fixture.listener);
    read_request(&socket);
    let copy = fixture._root.path().join("interrupted.sqlite");
    let copy = copy.display().to_string();
    Connection::open(&fixture.db)
        .expect("database")
        .execute("VACUUM INTO ?1", [&copy])
        .expect("capture the running request");
    service::control(&fixture.db, Action::Cancel, Some(id.clone()), None).expect("cancel");
    drop(socket);
    assert_eq!(fixture.wait(&id, Status::Cancelled).done, 0);
    assert_eq!(
        service::state(&copy).expect("reopen").tasks[0].issue,
        Some(Issue::Interrupted)
    );
    for db in [&fixture.db, &copy] {
        let edit = manual_translation(db, fixture.book, "Vert");
        assert_eq!(
            service::control(db, Action::Retry, Some(id.clone()), None).expect_err("stale"),
            "translation.stale"
        );
        assert_eq!(
            translations::get(db, fixture.book, 0, true).expect("retained"),
            Some(edit)
        );
    }
    assert!(fixture.listener.accept().is_err());
    evict_path(&copy);
}

#[test]
fn same_stamp_unchanged_translation_can_retry_after_a_provider_failure() {
    let fixture = Fixture::new("libreTranslate", "Sea");
    let prior = manual_translation(&fixture.db, fixture.book, "Bleu");
    let server = fixture.serve(2, |index, _, _| {
        if index == 0 {
            (503, String::new())
        } else {
            (200, json!({"translatedText":"Gris"}).to_string())
        }
    });
    let id = service::start(&fixture.db, fixture.request())
        .expect("replace")
        .submitted
        .remove(0);
    fixture.wait(&id, Status::Failed);
    assert_eq!(
        translations::get(&fixture.db, fixture.book, 0, true).expect("retained"),
        Some(prior)
    );
    manual_translation(&fixture.db, fixture.book, "Bleu");
    service::control(&fixture.db, Action::Retry, Some(id.clone()), None).expect("retry");
    assert!(fixture.wait(&id, Status::Completed).saved);
    assert_eq!(
        translations::get(&fixture.db, fixture.book, 0, true)
            .expect("lookup")
            .expect("matching source")
            .text,
        "Gris"
    );
    server.join().expect("provider");
}

#[test]
fn same_stamp_replacement_binds_prior_metadata_before_dispatch() {
    let fixture = Fixture::new("libreTranslate", "Sea");
    let server = fixture.serve(2, |index, _, _| {
        if index == 0 {
            (200, json!({"translatedText":"Bleu"}).to_string())
        } else {
            (503, String::new())
        }
    });
    let original = service::start(&fixture.db, fixture.request())
        .expect("first translation")
        .submitted
        .remove(0);
    fixture.wait(&original, Status::Completed);
    service::control(&fixture.db, Action::Pause, None, None).expect("pause");
    let id = service::start(&fixture.db, fixture.request())
        .expect("queue replacement")
        .submitted
        .remove(0);
    service::control(&fixture.db, Action::Resume, None, None).expect("resume");
    assert_eq!(
        fixture.wait(&id, Status::Failed).issue,
        Some(Issue::Unavailable)
    );
    server.join().expect("two requests");
    let mut edit = translations::get(&fixture.db, fixture.book, 0, true)
        .expect("lookup")
        .expect("prior translation");
    edit.target_lang = "de".into();
    translations::save(&fixture.db, edit.clone(), Some("Sea".into())).expect("metadata edit");
    assert_eq!(
        service::control(&fixture.db, Action::Retry, Some(id), None).expect_err("stale"),
        "translation.stale"
    );
    assert_eq!(
        translations::get(&fixture.db, fixture.book, 0, true).expect("retained"),
        Some(edit)
    );
    assert!(fixture.listener.accept().is_err());
}

#[test]
fn same_stamp_legacy_replacement_requires_a_fresh_decision() {
    let fixture = Fixture::new("libreTranslate", "Sea");
    service::control(&fixture.db, Action::Pause, None, None).expect("pause");
    let original = service::start(&fixture.db, fixture.request())
        .expect("queue original")
        .submitted
        .remove(0);
    service::control(&fixture.db, Action::Cancel, Some(original.clone()), None).expect("cancel");
    manual_translation(&fixture.db, fixture.book, "Bleu");
    let id = service::start(&fixture.db, fixture.request())
        .expect("queue replacement")
        .submitted
        .remove(0);
    // Older builds stored a provider-only fingerprint even on replacements.
    let sql = Connection::open(&fixture.db).expect("database");
    sql.execute(
        "UPDATE translation_jobs SET provider_hash=(
           SELECT provider_hash FROM translation_jobs WHERE id=?1
         ), owner=lower(hex(randomblob(16))) WHERE id=?2",
        [&original, &id],
    )
    .expect("pre-upgrade interrupted replacement");
    let edit = manual_translation(&fixture.db, fixture.book, "Vert");
    assert_eq!(
        service::control(&fixture.db, Action::Retry, Some(id.clone()), None)
            .expect_err("cannot prove approval from a timestamp alone"),
        "translation.stale"
    );
    service::control(&fixture.db, Action::Dismiss, Some(id), None).expect("dismiss interrupted");
    let next = service::start(&fixture.db, fixture.request())
        .expect("fresh approval")
        .submitted
        .remove(0);
    assert_eq!(
        translations::get(&fixture.db, fixture.book, 0, true).expect("retained"),
        Some(edit)
    );
    let server = fixture.serve(1, |_, _, _| {
        (200, json!({"translatedText":"Gris"}).to_string())
    });
    service::control(&fixture.db, Action::Resume, None, None).expect("resume fresh");
    assert!(fixture.wait(&next, Status::Completed).saved);
    server.join().expect("exactly one request");
    assert!(fixture.listener.accept().is_err());
}

#[test]
fn foreground_translation_saves_against_the_original_and_never_replaces_a_concurrent_edit() {
    let fixture = Fixture::new("libreTranslate", "Sea");
    let server = fixture.serve(1, |_, _, body| {
        assert_eq!(body["api_key"], "test-key");
        (200, json!({"translatedText":"Mer"}).to_string())
    });
    let mut request = fixture.request();
    request.text = Some("Sea".into());
    request.api_key = " test-key\r\n".into();
    let id = service::start(&fixture.db, request.clone())
        .expect("reader")
        .submitted
        .remove(0);
    let first = fixture.wait(&id, Status::Completed);
    assert!(first.saved && first.foreground);
    assert_eq!(service::result(&fixture.db, &id).expect("result"), "Mer");
    let mut entry = translations::get(&fixture.db, fixture.book, 0, true)
        .expect("lookup")
        .expect("saved");
    assert_eq!(entry.text, "Mer");
    assert_eq!(
        (entry.source_lang.as_str(), entry.target_lang.as_str()),
        ("auto", "fr")
    );
    service::control(&fixture.db, Action::Dismiss, Some(id), None).expect("close");
    server.join().expect("server");
    let second = service::start(&fixture.db, request)
        .expect("reader")
        .submitted
        .remove(0);
    let mut socket = accept(&fixture.listener);
    read_request(&socket);
    entry.updated_at_ms += 1;
    entry.text = "user-edited translation".into();
    translations::save(&fixture.db, entry.clone(), Some("Sea".into())).expect("concurrent edit");
    let data = json!({"translatedText":"outdated"}).to_string();
    write!(
        socket,
        "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: {}\r\n\r\n{data}",
        data.len()
    )
    .expect("reply");
    assert_eq!(
        fixture.wait(&second, Status::Failed).issue,
        Some(Issue::Stale)
    );
    assert_eq!(
        translations::get(&fixture.db, fixture.book, 0, true).expect("retained"),
        Some(entry)
    );
    service::control(&fixture.db, Action::Dismiss, Some(second), None).expect("close failed task");
}

#[test]
fn ai_models_adaptively_halve_mismatched_batches_and_retry_rate_limits() {
    let fixture = Fixture::new("openAiCompatible", "One\nTwo\nThree\nFour");
    let server = fixture.serve(4, |index, header, body| {
        assert!(header.starts_with("POST /v1/chat/completions "));
        assert!(header.contains("authorization: Bearer test-key"));
        let user = body["messages"][1]["content"].as_str().expect("user json");
        let items: Vec<String> = serde_json::from_str(user).expect("items array");
        match index {
            // First full 4-paragraph batch returns a wrong count (3 instead of 4)
            // -> triggers smart adaptive batch halving into 2 + 2.
            0 => {
                assert_eq!(items.len(), 4);
                (
                    200,
                    json!({"choices":[{"message":{"content":"[\"Un\",\"Deux\",\"Trois\"]"}}]})
                        .to_string(),
                )
            }
            // First half hits transient 429 rate limit -> automatic smart retry.
            1 => {
                assert_eq!(items, vec!["One", "Two"]);
                (429, "rate limited".into())
            }
            // Retry of first half succeeds.
            2 => {
                assert_eq!(items, vec!["One", "Two"]);
                (
                    200,
                    json!({"choices":[{"message":{"content":"[\"Un\",\"Deux\"]"}}]}).to_string(),
                )
            }
            // Second half succeeds.
            _ => {
                assert_eq!(items, vec!["Three", "Four"]);
                (
                    200,
                    json!({"choices":[{"message":{"content":"[\"Trois\",\"Quatre\"]"}}]})
                        .to_string(),
                )
            }
        }
    });
    let mut request = fixture.request();
    request.text = Some("One\nTwo\nThree\nFour".into());
    let id = service::start(&fixture.db, request)
        .expect("start smart ai")
        .submitted
        .remove(0);
    let done = fixture.wait(&id, Status::Completed);
    assert!(done.saved);
    assert_eq!(
        service::result(&fixture.db, &id).expect("translated text"),
        "Un\nDeux\nTrois\nQuatre"
    );
    server.join().expect("all 4 adaptive requests");
}

#[test]
fn ai_models_honor_retry_after_header_on_rate_limits() {
    let fixture = Fixture::new("openAiCompatible", "Hello");
    let (tx, rx) = mpsc::channel();
    let server = fixture.serve_with_headers(3, move |index, _, _| {
        let _ = tx.send(Instant::now());
        match index {
            0 => (
                429,
                vec![("Retry-After".into(), "0".into())],
                "burst limit".into(),
            ),
            1 => (
                429,
                vec![("Retry-After".into(), "0.4".into())],
                "slow down".into(),
            ),
            _ => (
                200,
                Vec::new(),
                json!({"choices":[{"message":{"content":"[\"Bonjour\"]"}}]}).to_string(),
            ),
        }
    });
    let mut request = fixture.request();
    request.text = Some("Hello".into());
    let id = service::start(&fixture.db, request)
        .expect("start retry-after")
        .submitted
        .remove(0);
    let done = fixture.wait(&id, Status::Completed);
    assert!(done.saved);
    assert_eq!(
        service::result(&fixture.db, &id).expect("translated text"),
        "Bonjour"
    );
    server.join().expect("all 3 retry-after requests");
    let t0 = rx.recv().expect("request 0");
    let t1 = rx.recv().expect("request 1");
    let t2 = rx.recv().expect("request 2");
    // Retry-After: 0 bypasses the 2s fixed backoff.
    assert!(
        t1.duration_since(t0) < Duration::from_millis(1_500),
        "expected Retry-After: 0 to retry immediately, took {:?}",
        t1.duration_since(t0)
    );
    // Retry-After: 0.4 waits ~400ms instead of the 5s fixed attempt-1 backoff.
    let second_gap = t2.duration_since(t1);
    assert!(
        second_gap >= Duration::from_millis(300) && second_gap < Duration::from_secs(3),
        "expected Retry-After: 0.4 to wait ~400ms, took {second_gap:?}"
    );
}

#[test]
fn failed_provider_response_exposes_in_memory_status_and_json_detail_without_persisting() {
    let fixture = Fixture::new("openAiCompatible", "Hello");
    let server = fixture.serve(1, |_, _, _| {
        (
            403,
            json!({"error":{"type":"forbidden","message":"Model requires paid tier"}}).to_string(),
        )
    });
    let mut request = fixture.request();
    request.text = Some("Hello".into());
    let id = service::start(&fixture.db, request)
        .expect("start failing ai")
        .submitted
        .remove(0);
    let failed = fixture.wait(&id, Status::Failed);
    assert_eq!(failed.issue, Some(Issue::Credentials));
    assert_eq!(failed.http_status, Some(403));
    assert_eq!(failed.detail.as_deref(), Some("Model requires paid tier"));
    server.join().expect("server");
    // Detail is kept strictly in memory and never persisted into SQLite.
    let db_bytes = std::fs::read(&fixture.db).expect("database bytes");
    assert!(
        !db_bytes
            .windows("Model requires paid tier".len())
            .any(|w| w == b"Model requires paid tier")
    );
}
