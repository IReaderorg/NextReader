//! Real CLI, application engine, SQLite and loopback provider fixtures only.
use nextreader_engine::{
    api,
    data::dev_fixture::{self, Preset, Recipe},
    domain::{
        Chapter,
        reading_preferences::ReadingServer,
        reading_rules::{RuleKind, TermType, TextRule},
        speech_profiles::SpeechProfile,
        speech_service::{SpeechProvider, SpeechServer},
        translation_service::{TranslationAction as Action, TranslationRequest},
    },
};
use serde_json::Value;
use std::{
    fs,
    io::Write,
    path::PathBuf,
    process::{Command, Stdio},
    sync::{Mutex, MutexGuard},
};

#[path = "integrations/cancellation.rs"]
mod cancellation;
#[path = "integrations/cloud_edits.rs"]
mod cloud_edits;
#[path = "integrations/guardrails.rs"]
mod guardrails;
#[path = "integrations/private_io.rs"]
mod private_io;

struct Case {
    dir: tempfile::TempDir,
    running: bool,
}

// The embedded servers share the process-wide two-worker diagnostic budget.
// Reserve it per fixture, leaving concurrent clients of that server independent.
// Drop the listener before admitting another profile.
struct ReaderFixture {
    _server: nextreader_server::RunningServer,
    _reservation: MutexGuard<'static, ()>,
}

impl Case {
    fn new() -> Self {
        let case = Self {
            dir: tempfile::tempdir().expect("private case"),
            running: false,
        };
        fs::create_dir(case.root()).expect("library root");
        case
    }
    fn reader_server(&self) -> ReaderFixture {
        // Device keys are process-local. Run credential operations in the
        // unlocked reader, never pass the key to a CLI subprocess.
        #[cfg(not(windows))]
        {
            api::device_vault_slot(self.db()).expect("fixture slot");
            let key = api::device_vault_create(self.db()).expect("fixture key");
            api::device_vault_unlock(self.db(), key).expect("unlock fixture");
        }
        self.release_owner();
        self.serve()
    }
    fn serve(&self) -> ReaderFixture {
        static SERVER: Mutex<()> = Mutex::new(());
        let reservation = SERVER
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let mut config = nextreader_server::ServerConfig::new(self.root());
        config.bind = "127.0.0.1:0".into();
        ReaderFixture {
            _server: nextreader_server::start(config).expect("reader server"),
            _reservation: reservation,
        }
    }
    fn root(&self) -> PathBuf {
        self.dir.path().join("data")
    }
    // Native setup holds a shared connection lease. Wait for any cancelled
    // worker to release its handle before starting an exclusive CLI process.
    fn release_owner(&self) {
        use std::time::{Duration, Instant};
        let deadline = Instant::now() + Duration::from_secs(8);
        loop {
            api::release_idle_library(self.db());
            match nextreader_engine::data::ownership::claim(&self.root()) {
                Ok(_) => return,
                Err(reason) if reason == "profile.busy" && Instant::now() < deadline => {
                    std::thread::sleep(Duration::from_millis(20))
                }
                Err(reason) => panic!("fixture lease not released: {reason}"),
            }
        }
    }
    fn db(&self) -> String {
        self.root().join("library.sqlite3").display().to_string()
    }
    fn command(&self) -> Command {
        let mut command = Command::new(env!("CARGO_BIN_EXE_nextreader"));
        command
            .current_dir(self.dir.path())
            .env("NEXTREADER_DATA_DIR", self.dir.path().join("never-open"))
            .env("NEXTREADER_DEV_HOME", self.dir.path().join("development"))
            .arg("--json");
        command
    }
    fn service(&self) -> Command {
        let mut command = self.command();
        command.args(["--quiet", "--profile", "integrations", "dev", "services"]);
        command
    }
    fn start(&mut self, preset: &str) -> String {
        let out = self
            .service()
            .args(["start", "--preset", preset, "--ttl-seconds", "45"])
            .output()
            .expect("simulator");
        assert!(out.status.success(), "{out:?}");
        self.running = true;
        let envelope: Value = serde_json::from_slice(&out.stdout).expect("port");
        let port = envelope["result"]["port"].as_u64().expect("port number");
        format!("http://127.0.0.1:{port}")
    }
    fn seed(&self) {
        api::save_book(
            self.db(),
            "Private title".into(),
            "Private author".into(),
            vec![
                Chapter {
                    title: "Private heading".into(),
                    text: "Private passage".into(),
                },
                Chapter {
                    title: "Other heading".into(),
                    text: "Other passage".into(),
                },
            ],
        )
        .expect("book");
        let mut revision = 0;
        for kind in [RuleKind::Glossary, RuleKind::Replacement] {
            revision = api::reading_rule_put(
                self.db(),
                TextRule {
                    id: String::new(),
                    kind,
                    source: "Private source".into(),
                    target: "Private replacement".into(),
                    enabled: true,
                    match_case: false,
                    is_regex: false,
                    book_id: None,
                    term_type: TermType::Custom,
                    note: "Private note".into(),
                },
                revision,
            )
            .expect("rules")
            .revision;
        }
        api::release_idle_library(self.db());
    }
    fn translation(&self, address: &str) -> i64 {
        let revision = api::reading_rules_revision(self.db()).expect("rule revision");
        let revision = api::reading_server_set(
            self.db(),
            Some(ReadingServer {
                provider: "libreTranslate".into(),
                endpoint: address.into(),
                source: "auto".into(),
                target: "fr".into(),
                model: String::new(),
                prompt: String::new(),
                tuning: None,
            }),
            revision,
        )
        .expect("provider")
        .revision;
        api::release_idle_library(self.db());
        revision
    }
    fn speech(&self, address: &str) {
        let snapshot = api::speech_profile_save(
            self.db(),
            SpeechProfile {
                id: String::new(),
                name: "Private voice".into(),
                server: SpeechServer {
                    kind: SpeechProvider::Piper,
                    address: address.into(),
                    speaker: String::new(),
                    language: String::new(),
                    model: String::new(),
                    speed: 1.0,
                    api_name: String::new(),
                    parameters: String::new(),
                    output_index: 0,
                    legacy: false,
                },
            },
            0,
        )
        .expect("speech profile");
        api::speech_profile_select(
            self.db(),
            Some(snapshot.items[0].id.clone()),
            snapshot.revision,
        )
        .expect("select");
        api::release_idle_library(self.db());
    }
    fn call(&self, args: &[&str], stdin: Option<&str>, exit: i32) -> Value {
        let mut child = self
            .command()
            .arg("--verbose")
            .arg("--data-dir")
            .arg(self.root())
            .args(args)
            .stdin(if stdin.is_some() {
                Stdio::piped()
            } else {
                Stdio::null()
            })
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .expect("CLI");
        if let Some(value) = stdin {
            child
                .stdin
                .take()
                .expect("pipe")
                .write_all(value.as_bytes())
                .expect("write fixture");
        }
        let out = child.wait_with_output().expect("CLI exit");
        assert!(!self.dir.path().join("never-open").exists());
        for body in [&out.stdout, &out.stderr] {
            let text = String::from_utf8_lossy(body);
            for secret in [
                "Private ",
                "Other passage",
                "Harbor",
                "synthetic-public-key",
                "synthetic-user-session",
                "synthetic-refresh",
                "synthetic-tracker-token",
                "bad-synthetic-key",
                "127.0.0.1",
                "fixture.invalid",
                "reader@example.test",
                "Chronicle ",
                "Lantern ",
                "before dawn",
                self.dir.path().to_str().expect("path"),
            ] {
                assert!(!text.contains(secret), "private value in command output");
            }
        }
        if stdin.is_some() && exit == 0 {
            // The successful retry exercises the real progress path under --json.
            assert!(String::from_utf8_lossy(&out.stderr).contains("  translation  "));
        }
        let mut obj: Value = serde_json::from_slice(&out.stdout).expect("one JSON document");
        assert_eq!(
            out.status.code(),
            Some(exit),
            "unexpected CLI exit for {} ({})",
            args.first().unwrap_or(&"unknown"),
            obj["error"]["code"]
        );
        assert_eq!(obj["ok"], exit == 0);
        obj[if exit == 0 { "result" } else { "error" }].take()
    }
    fn ok(&self, args: &[&str]) -> Value {
        self.call(args, None, 0)
    }
}

impl Drop for Case {
    fn drop(&mut self) {
        if self.running {
            let _ = self.service().arg("stop").output();
        }
        api::release_idle_library(self.db());
    }
}

const TRANSLATE: &[&str] = &[
    "translate",
    "--book",
    "1",
    "--chapter",
    "1",
    "--target",
    "fr",
];

#[test]
fn disconnected_status_is_redacted_and_inspection_does_not_register_a_device() {
    let case = Case::new();
    case.seed();
    #[cfg(not(windows))]
    let _reader = case.reader_server();
    let before = fs::read(case.db()).expect("bytes");
    let status = case.ok(&["sync", "status"]);
    assert_eq!(status["configured"], false);
    assert_eq!(status["devices"], 0);
    assert_eq!(case.ok(&["sync", "conflicts"])["total"], 0);
    assert_eq!(case.ok(&["tracking", "list"])["total"], 5);
    assert_eq!(case.ok(&["rules", "list"])["total"], 2);
    let restricted = case.ok(&["rules", "list", "--page-size", "1"]);
    assert_eq!(restricted["items"].as_array().expect("page").len(), 1);
    assert_eq!(restricted["nextOffset"], 1);
    assert_eq!(case.ok(&["glossary", "list"])["total"], 1);
    assert_eq!(case.ok(&["speech", "profiles"])["total"], 0);
    assert_eq!(case.ok(&["translation", "queue"])["total"], 0);
    assert_eq!(
        case.call(&["sync", "run", "--consent"], None, 7)["code"],
        "unavailable"
    );
    assert_eq!(
        case.call(
            &[
                "tracking",
                "update",
                "--book",
                "1",
                "--tracker",
                "kitsu",
                "--chapter",
                "1",
                "--consent"
            ],
            None,
            7
        )["code"],
        "unavailable"
    );
    assert_eq!(fs::read(case.db()).expect("no provisional device"), before);
}

#[test]
fn translation_reuses_persisted_tasks_without_leaking_keys_or_replacing_prior_slots() {
    let mut case = Case::new();
    case.seed();
    let address = case.start("success");
    case.translation(&address);
    assert_eq!(case.call(TRANSLATE, None, 4)["code"], "consent_required");
    let before = fs::read(case.db()).expect("initial database");
    assert_eq!(
        case.ok(&[TRANSLATE, &["--dry-run"]].concat())["dryRun"],
        true
    );
    assert_eq!(fs::read(case.db()).expect("untouched"), before);
    assert_eq!(
        case.call(
            &[
                "translate",
                "--book",
                "1",
                "--chapter",
                "1",
                "--target",
                "de",
                "--consent"
            ],
            None,
            5
        )["code"],
        "conflict"
    );
    let attempt = case.call(
        &[TRANSLATE, &["--key-stdin", "--consent"]].concat(),
        Some("bad-synthetic-key\n"),
        4,
    );
    assert_eq!(attempt["code"], "permission");
    let queue = case.ok(&["translation", "queue"]);
    let id = queue["items"][0]["id"].as_str().expect("failed ID");
    assert_eq!(queue["items"][0]["issue"], "credentials");
    let retry = [
        "translation",
        "retry",
        "--id",
        id,
        "--target",
        "fr",
        "--key-stdin",
        "--consent",
    ];
    let result = case.call(&retry, Some("synthetic-public-key\n"), 0);
    assert_eq!(result["saved"], true);
    assert_eq!(result["id"], id);
    assert_eq!(
        case.ok(&["translation", "list", "--book", "1"])["items"][0]["chapter"],
        1
    );
    case.call(&[TRANSLATE, &["--consent"]].concat(), None, 5);
    case.call(&[TRANSLATE, &["--dry-run"]].concat(), None, 5);
    assert_eq!(
        case.ok(&[TRANSLATE, &["--consent", "--yes"]].concat())["saved"],
        true
    );
    let entry = api::translation_get(case.db(), 1, 0, true)
        .expect("read translation")
        .expect("saved response");
    assert_eq!(entry.text, "Harbor");
    api::release_idle_library(case.db());
    let bytes = fs::read(case.db()).expect("database");
    for key in ["synthetic-public-key", "bad-synthetic-key"] {
        assert!(!bytes.windows(key.len()).any(|part| part == key.as_bytes()));
    }
}

#[test]
fn foreign_jobs_paused_queues_and_expired_approval_cannot_be_silently_adopted() {
    let mut case = Case::new();
    case.seed();
    let address = case.start("success");
    let revision = case.translation(&address);
    api::translation_control(case.db(), Action::Pause, None, None).expect("pause");
    case.release_owner();
    case.call(&[TRANSLATE, &["--consent"]].concat(), None, 5);
    assert_eq!(case.ok(&["translation", "queue"])["total"], 0);
    let state = api::translation_start(
        case.db(),
        TranslationRequest {
            book_id: 1,
            chapter_indices: vec![0],
            text: None,
            use_glossary: false,
            revision,
            approved: true,
            api_key: String::new(),
        },
    )
    .expect("existing queue");
    let id = &state.submitted[0];
    api::translation_control(case.db(), Action::Cancel, Some(id.clone()), None).expect("cancel");
    api::translation_control(case.db(), Action::Resume, None, None).expect("resume");
    case.translation(&address);
    let retry = [
        "translation",
        "retry",
        "--id",
        id,
        "--target",
        "fr",
        "--consent",
    ];
    assert_eq!(case.call(&retry, None, 5)["code"], "conflict");
    api::translation_control(case.db(), Action::Clear, None, None).expect("expire");
    case.release_owner();
    assert_eq!(case.call(&retry, None, 3)["code"], "not_found");
}

#[test]
fn speech_output_is_private_bounded_and_never_replaces_files() {
    let mut case = Case::new();
    case.seed();
    let address = case.start("success");
    case.speech(&address);
    let list = case.ok(&["speech", "profiles"]);
    assert_eq!(list["items"][0]["active"], true);
    let cmd = [
        "speech",
        "synthesize",
        "--book",
        "1",
        "--chapter",
        "1",
        "--output",
        "voice.wav",
    ];
    let file = case.dir.path().join("voice.wav");
    assert_eq!(case.call(&cmd, None, 4)["code"], "consent_required");
    assert_eq!(
        case.ok(&[&cmd[..], &["--dry-run"]].concat())["dryRun"],
        true
    );
    assert!(!file.exists());
    let write = [&cmd[..], &["--consent"]].concat();
    let result = case.ok(&write);
    assert_eq!(result["bytes"], 3244);
    let stale = [&cmd[..], &["--voice", "1", "--revision", "0", "--consent"]].concat();
    assert_eq!(case.call(&stale, None, 5)["code"], "conflict");
    let bytes = fs::read(&file).expect("audio");
    assert_eq!(&bytes[..4], b"RIFF");
    assert_eq!(case.call(&write, None, 5)["code"], "conflict");
    assert_eq!(fs::read(&file).expect("unchanged"), bytes);
    fs::write(case.dir.path().join("input.txt"), "🌊".repeat(161)).expect("oversized input");
    let oversized = [
        "speech",
        "synthesize",
        "--input",
        "input.txt",
        "--output",
        "other.wav",
        "--consent",
    ];
    assert_eq!(case.call(&oversized, None, 2)["code"], "limit");
    assert!(!case.dir.path().join("other.wav").exists());
}

#[test]
fn deadline_cancels_only_its_own_work_and_publishes_no_partial_output() {
    let mut case = Case::new();
    case.seed();
    let address = case.start("timeout");
    let revision = case.translation(&address);
    case.speech(&address);
    let native = api::translation_start(
        case.db(),
        TranslationRequest {
            book_id: 1,
            chapter_indices: vec![0],
            text: None,
            use_glossary: false,
            revision,
            approved: true,
            api_key: String::new(),
        },
    )
    .expect("independent owner");
    let id = native.submitted[0].clone();
    assert_eq!(
        case.call(&[TRANSLATE, &["--consent"]].concat(), None, 5)["code"],
        "busy"
    );
    let active = api::translation_state(case.db()).expect("owner");
    assert!(matches!(
        active.tasks[0].status,
        nextreader_engine::domain::translation_service::TranslationTaskStatus::Running
            | nextreader_engine::domain::translation_service::TranslationTaskStatus::Queued
    ));
    api::translation_control(case.db(), Action::Cancel, Some(id), None).expect("release owner");
    case.release_owner();
    let request = [TRANSLATE, &["--consent", "--timeout", "1s"]].concat();
    assert_eq!(case.call(&request, None, 124)["code"], "timeout");
    let queue = case.ok(&["translation", "queue"]);
    assert!(
        queue["items"]
            .as_array()
            .expect("tasks")
            .iter()
            .all(|row| row["status"] == "cancelled")
    );
    let speech = [
        "speech",
        "synthesize",
        "--book",
        "1",
        "--chapter",
        "2",
        "--output",
        "expired.wav",
        "--consent",
        "--timeout",
        "1s",
    ];
    assert_eq!(case.call(&speech, None, 124)["code"], "timeout");
    assert!(!case.dir.path().join("expired.wav").exists());
}

#[test]
fn persisted_conflicts_are_inspectable_without_materializing_private_summaries() {
    let case = Case::new();
    dev_fixture::seed(&case.root(), Recipe::preset(Preset::Conflicts, 0), || false)
        .expect("conflicts");
    let status = case.ok(&["sync", "status"]);
    assert_eq!(status["conflicts"], 1);
    let conflicts = case.ok(&["sync", "conflicts"]);
    assert_eq!(conflicts["total"], 1);
    assert!(conflicts["items"][0].get("localSummary").is_none());
    assert!(conflicts["items"][0].get("entityId").is_none());
}

#[test]
fn terminal_checks_approval_and_never_accepts_provider_or_secret_overrides() {
    use nextreader_server::{ServerConfig, ServerState, rpc};
    use serde_json::json;

    let case = Case::new();
    case.seed();
    case.release_owner();
    let state = ServerState::new(ServerConfig::new(case.root())).expect("isolated server");
    let offline = json!({"inspectStored":true});
    for (method, input, expected) in [
        (
            "translation_start_exclusive",
            json!({"submission":{"approved":false,"apiKey":""}}),
            "translation.consent",
        ),
        (
            "translation_start_exclusive",
            json!({"submission":{"approved":true,"apiKey":"synthetic-private"}}),
            "translation.consent",
        ),
        (
            "translation_control",
            json!({"action":"retry","jobId":"synthetic-private"}),
            "integration.consent",
        ),
        (
            "speech_render",
            json!({"approved":true,"server":{"url":"synthetic-private"}}),
            "speech.consent",
        ),
        ("speech_render", json!({"approved":false}), "speech.consent"),
        (
            "cloud_load",
            json!({"platform":"cli"}),
            "integration.consent",
        ),
        (
            "cloud_sync_configured_library",
            json!({"consent":"true"}),
            "integration.consent",
        ),
        (
            "cloud_sync_configured_queue",
            json!({}),
            "integration.consent",
        ),
        (
            "tracking_change",
            json!({"change":{"action":"send"}}),
            "integration.consent",
        ),
        (
            "tracking_accounts",
            json!({"token":"synthetic-private"}),
            "profile.unsafe",
        ),
        (
            "speech_profiles_load",
            json!({"password":"synthetic-private"}),
            "profile.unsafe",
        ),
        (
            "reading_preferences",
            json!({"db":"synthetic-private"}),
            "profile.unsafe",
        ),
        ("speech_cancel", offline, "profile.unsafe"),
    ] {
        let issue = rpc::terminal(&state, method, &input).expect_err("unsafe terminal request");
        assert_eq!(issue, expected, "{method}");
    }
}

#[test]
fn loopback_server_reuses_the_recorded_profile_and_rejects_transient_secrets() {
    let mut case = Case::new();
    case.seed();
    let address = case.start("success");
    case.speech(&address);
    case.translation(&address);
    let local = case.ok(&["rules", "list"]);
    let server = case.serve();
    let remote = &["--mode", "server"];
    assert_eq!(case.ok(&[&remote[..], &["rules", "list"]].concat()), local);
    let denied = [&remote[..], TRANSLATE, &["--consent", "--key-stdin"]].concat();
    assert_eq!(case.call(&denied, None, 7)["code"], "unavailable");
    assert_eq!(
        case.ok(&[&remote[..], TRANSLATE, &["--consent"]].concat())["saved"],
        true
    );
    let speech = [
        "speech",
        "synthesize",
        "--book",
        "1",
        "--chapter",
        "2",
        "--output",
        "remote.wav",
        "--consent",
    ];
    assert_eq!(case.ok(&[&remote[..], &speech[..]].concat())["bytes"], 3244);
    drop(server);
}

#[cfg(windows)]
#[test]
fn configured_sync_uses_the_protected_session_and_explicit_scope() {
    use nextreader_engine::domain::community::CommunityLogin;
    let mut case = Case::new();
    case.seed();
    let address = case.start("success");
    let state = api::sync_config_load(case.db(), None).expect("configuration");
    api::sync_config_project(
        case.db(),
        state.revision,
        address,
        Some("synthetic-public-key".into()),
    )
    .expect("configure");
    api::community_sign_in(
        case.db(),
        CommunityLogin {
            email: "reader@example.test".into(),
            password: "fixture-only".into(),
            username: String::new(),
        },
    )
    .expect("sign in with synthetic account");
    api::set_position(case.db(), 1, 0, 0.5).expect("progress");
    api::release_idle_library(case.db());
    let cmd = ["sync", "run", "--library"];
    assert_eq!(case.call(&cmd, None, 4)["code"], "consent_required");
    assert_eq!(
        case.ok(&[&cmd[..], &["--dry-run"]].concat())["dryRun"],
        true
    );
    let summary = case.ok(&[&cmd[..], &["--consent"]].concat());
    assert_eq!(summary["report"]["operation"], "library");
    assert_eq!(summary["report"]["failed"], 0);
    let state = api::cloud_load(case.db(), "cli".into()).expect("device");
    let queued = api::cloud_enqueue_snapshot(case.db(), state.revision).expect("progress snapshot");
    assert_eq!(queued.queue.len(), 1);
    api::release_idle_library(case.db());
    assert_eq!(
        case.call(&["sync", "run", "--revision", "0", "--consent"], None, 5)["code"],
        "conflict"
    );
    let progress = case.ok(&["sync", "run", "--consent"]);
    assert_eq!(progress["report"]["operation"], "queue");
    assert_eq!(progress["report"]["pushed"], 1);
    assert_eq!(progress["queued"], 0);
}

#[cfg(windows)]
#[test]
fn tracking_uses_a_sealed_link_and_keeps_dry_runs_offline() {
    use nextreader_engine::domain::tracking::Tracker;
    let case = Case::new();
    case.seed();
    let snapshot = serde_json::json!({
        "provider":"mangaUpdates","token":"synthetic-tracker-token","id":"7","name":"Private account",
        "books":[{"book":1,"id":"12","title":"Private tracking title","total":12,"auto":false,
            "reading":{"chapter":1,"status":"reading","score":null}}]
    });
    assert!(
        api::tracking_import(case.db(), Tracker::MangaUpdates, snapshot.to_string())
            .expect("vault")
    );
    api::release_idle_library(case.db());
    let list = case.ok(&["tracking", "list", "--book", "1"]);
    let account = list["items"]
        .as_array()
        .expect("accounts")
        .iter()
        .find(|row| row["tracker"] == "mangaUpdates")
        .expect("linked provider");
    assert_eq!(account["connected"], true);
    assert_eq!(account["linked"], true);
    let command = [
        "tracking",
        "update",
        "--book",
        "1",
        "--tracker",
        "mangaUpdates",
        "--chapter",
        "2",
    ];
    assert_eq!(case.call(&command, None, 4)["code"], "consent_required");
    let before = fs::read(case.db()).expect("encrypted fixture");
    assert!(
        !before
            .windows(b"synthetic-tracker-token".len())
            .any(|part| part == b"synthetic-tracker-token")
    );
    assert_eq!(
        case.ok(&[&command[..], &["--dry-run"]].concat())["sent"],
        false
    );
    let invalid = [&command[..], &["--dry-run", "--score", "9"]].concat();
    assert_eq!(case.call(&invalid, None, 2)["code"], "invalid_input");
    assert_eq!(fs::read(case.db()).expect("unchanged"), before);
}
