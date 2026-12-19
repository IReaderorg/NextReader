//! The persistent task ID is shared by retries. Only one invocation owns
//! the right to poll and cancel its own attempt, even before a receipt.
use super::{Action, Case, TRANSLATE, api};
use nextreader_server::{ServerConfig, ServerState, instance, rpc, start};
use serde_json::{Value, json};
use std::{
    io::{Read, Write},
    net::{Shutdown, TcpStream},
    time::Duration,
};

const ORIGINAL: &str = "0123456789abcdef0123456789abcdef";
const REPLACEMENT: &str = "fedcba9876543210fedcba9876543210";

fn submit(revision: i64, chapter: u32) -> Value {
    json!({
        "requestId":ORIGINAL, "replaceExisting":false,
        "submission":{"approved":true,"apiKey":"","revision":revision,
            "bookId":1,"chapterIndices":[chapter],"useGlossary":false}
    })
}

fn cancel(state: &ServerState, request: &str) -> Value {
    rpc::terminal(
        state,
        "translation_control",
        &json!({
            "action":"cancel","requestId":request
        }),
    )
    .expect("cancel by invocation only")
}

#[test]
fn disconnected_client_waiting_on_sqlite_cannot_launch_translation() {
    let mut case = Case::new();
    case.seed();
    let address = case.start("timeout");
    let revision = case.translation(&address);
    let mut config = ServerConfig::new(case.root());
    config.bind = "127.0.0.1:0".into();
    let server = start(config).expect("reader server");
    let endpoint = instance::discover(&case.root())
        .expect("discovery")
        .expect("registered");
    let mut db = rusqlite::Connection::open(case.db()).expect("fixture");
    let guard = db
        .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
        .expect("block queue commits until the request is abandoned");
    let mut stream = TcpStream::connect(endpoint.address).expect("loopback");
    stream
        .set_read_timeout(Some(Duration::from_secs(8)))
        .expect("read budget");
    let body = json!({"terminal":endpoint.instance, "method":"translation_start_exclusive",
        "params":submit(revision,0)})
    .to_string();
    write!(stream, "POST /rpc HTTP/1.1\r\nHost: {}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", endpoint.address, body.len()).expect("request");
    stream
        .shutdown(Shutdown::Write)
        .expect("abandon submission");
    guard.rollback().expect("unblock");
    let mut response = String::new();
    stream
        .take(64 * 1024)
        .read_to_string(&mut response)
        .expect("terminal acknowledgement");
    let (_, reply) = response.split_once("\r\n\r\n").expect("HTTP response");
    let reply: Value = serde_json::from_str(reply).expect("RPC response");
    assert_eq!(reply["error"], "translation.cancelled");
    assert_eq!(
        db.query_row("SELECT count(*) FROM translation_jobs", [], |row| row
            .get::<_, u32>(0))
            .expect("no dispatchable row"),
        0
    );
    server.stop();
}

#[test]
fn cancellation_during_commit_retires_the_job_before_provider_dispatch() {
    let case = Case::new();
    case.seed();
    let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("local provider");
    listener.set_nonblocking(true).expect("no waiting");
    let revision = case.translation(&format!(
        "http://{}",
        listener.local_addr().expect("assigned address")
    ));
    let state = ServerState::new(ServerConfig::new(case.root())).expect("isolated server");
    let db = rusqlite::Connection::open_with_flags(
        case.db(),
        rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
    )
    .expect("observe the durable commit");
    let committed = || {
        db.query_row("SELECT EXISTS(SELECT 1 FROM translation_jobs)", [], |row| {
            row.get::<_, bool>(0)
        })
        .expect("committed state")
    };
    let reason = rpc::terminal_with_cancel(
        &state,
        "translation_start_exclusive",
        &submit(revision, 0),
        &committed,
    )
    .expect_err("disconnect at commit");
    assert_eq!(reason, "translation.cancelled");
    assert_eq!(
        db.query_row("SELECT status FROM translation_jobs", [], |row| row
            .get::<_, String>(0))
            .expect("durable cancellation"),
        "cancelled"
    );
    drop(db);
    case.release_owner();
    assert!(matches!(listener.accept(),Err(e) if e.kind()==std::io::ErrorKind::WouldBlock));
}

#[test]
fn lost_receipt_cleanup_cannot_cancel_a_replacement_or_other_operator() {
    let mut case = Case::new();
    case.seed();
    let address = case.start("timeout");
    let revision = case.translation(&address);
    let state = ServerState::new(ServerConfig::new(case.root())).expect("isolated server");
    // Discard the first response as if it could not be decoded by the client.
    rpc::terminal(&state, "translation_start_exclusive", &submit(revision, 0)).expect("accept");
    assert_eq!(
        rpc::terminal(&state, "translation_start_exclusive", &submit(revision, 1))
            .expect_err("one invocation cannot authorize a second job"),
        "translation.busy"
    );
    assert_eq!(cancel(&state, ORIGINAL), true);
    let jobs = api::translation_state(case.db()).expect("only this job");
    assert_eq!(jobs.tasks.len(), 1);
    let id = &jobs.tasks[0].id;
    let retry = json!({"action":"retry","consent":true,"replaceExisting":false,
        "jobId":id,"requestId":REPLACEMENT});
    api::translation_control(case.db(), Action::Pause, None, None).expect("pause before retry");
    assert_eq!(
        rpc::terminal(&state, "translation_control", &retry).expect_err("paused after preflight"),
        "translation.busy"
    );
    api::translation_control(case.db(), Action::Resume, None, None).expect("resume");
    rpc::terminal(&state, "translation_control", &retry).expect("explicit replacement");
    assert_eq!(cancel(&state, ORIGINAL), false);
    assert!(
        rpc::terminal(
            &state,
            "translation_control",
            &json!({"action":"cancel","id":id})
        )
        .is_err()
    );
    assert!(rpc::terminal(&state, "translation_state", &json!({"requestId":ORIGINAL})).is_err());
    let active = rpc::terminal(
        &state,
        "translation_state",
        &json!({"requestId":REPLACEMENT}),
    )
    .expect("owner");
    assert_eq!(active["tasks"][0]["id"], id.as_str());
    assert!(matches!(
        active["tasks"][0]["status"].as_str(),
        Some("running" | "queued")
    ));
    assert_eq!(cancel(&state, REPLACEMENT), true);
    // Flutter shares the same server and can retry the same durable row.
    api::translation_control(case.db(), Action::Retry, Some(id.clone()), None)
        .expect("reader retry");
    assert_eq!(cancel(&state, REPLACEMENT), false);
    let active = api::translation_state(case.db()).expect("reader operation");
    assert!(matches!(
        active.tasks[0].status,
        nextreader_engine::domain::translation_service::TranslationTaskStatus::Running
            | nextreader_engine::domain::translation_service::TranslationTaskStatus::Queued
    ));
    api::translation_control(case.db(), Action::Cancel, Some(id.clone()), None)
        .expect("reader cancel");
    case.release_owner();
}

#[test]
fn legacy_terminal_start_and_retry_cannot_silently_drop_attempt_ownership() {
    let mut case = Case::new();
    case.seed();
    let address = case.start("timeout");
    let revision = case.translation(&address);
    let state = ServerState::new(ServerConfig::new(case.root())).expect("isolated server");
    let old = json!({"request":submit(revision,0)["submission"], "replaceExisting":false});
    assert!(rpc::terminal(&state, "translation_start_exclusive", &old).is_err());
    assert!(
        api::translation_state(case.db())
            .expect("queue")
            .tasks
            .is_empty()
    );
    let receipt = rpc::terminal(&state, "translation_start_exclusive", &submit(revision, 0))
        .expect("accepted");
    assert_eq!(receipt["tasks"][0]["title"], "");
    let id = &receipt["submitted"][0];
    assert_eq!(cancel(&state, ORIGINAL), true);
    let old = json!({"action":"retry","id":id,"consent":true});
    assert!(rpc::terminal(&state, "translation_control", &old).is_err());
    let old = json!({"action":"retry","id":id,"consent":true,"requestId":REPLACEMENT,"replaceExisting":false});
    assert!(rpc::terminal(&state, "translation_control", &old).is_err());
    case.release_owner();
}

#[test]
fn remote_deadline_cancels_the_accepted_attempt() {
    let mut case = Case::new();
    case.seed();
    let address = case.start("timeout");
    case.translation(&address);
    let mut config = ServerConfig::new(case.root());
    config.bind = "127.0.0.1:0".into();
    let server = start(config).expect("reader server");
    let args = ["--mode", "server"];
    let command = [&args[..], TRANSLATE, &["--consent", "--timeout", "1s"]].concat();
    assert_eq!(case.call(&command, None, 124)["code"], "timeout");
    let view = case.ok(&[&args[..], &["translation", "queue"]].concat());
    assert_eq!(view["total"], 1);
    assert_eq!(view["items"][0]["status"], "cancelled");
    server.stop();
}
