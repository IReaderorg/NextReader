use nextreader_engine::{
    data::speech_service as speech,
    domain::speech_service::{SpeechProvider as Kind, SpeechServer},
};
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    io::{BufRead, BufReader, Read, Write},
    net::{TcpListener, TcpStream},
    thread,
    time::{Duration, Instant},
};

fn settings(kind: Kind, address: &str) -> SpeechServer {
    SpeechServer {
        kind,
        address: address.into(),
        speaker: String::new(),
        language: String::new(),
        model: String::new(),
        speed: 1.0,
        api_name: "/speak".into(),
        parameters: r#"[null, "{text}", 2, "en", false]"#.into(),
        output_index: 1,
        legacy: false,
    }
}

fn local(kind: Kind) -> (TcpListener, SpeechServer) {
    let listener = TcpListener::bind("127.0.0.1:0").expect("listen");
    listener.set_nonblocking(true).expect("nonblocking");
    let server = settings(
        kind,
        &format!("http://{}", listener.local_addr().expect("address")),
    );
    (listener, server)
}

struct Wire {
    socket: TcpStream,
    headers: String,
    body: Vec<u8>,
}

impl Wire {
    fn request(listener: &TcpListener) -> Self {
        let until = Instant::now() + Duration::from_secs(8);
        let socket = loop {
            match listener.accept() {
                Ok((socket, _)) => break socket,
                Err(error)
                    if error.kind() == std::io::ErrorKind::WouldBlock && Instant::now() < until =>
                {
                    thread::sleep(Duration::from_millis(5));
                }
                Err(error) => panic!("missing loopback request: {error}"),
            }
        };
        socket.set_nonblocking(false).expect("readable");
        socket
            .set_read_timeout(Some(Duration::from_secs(4)))
            .expect("timeout");
        let mut reader = BufReader::new(&socket);
        let mut headers = String::new();
        while !headers.ends_with("\r\n\r\n") {
            assert!(reader.read_line(&mut headers).expect("header") > 0);
        }
        let length = headers
            .lines()
            .filter_map(|line| line.split_once(':'))
            .find(|(name, _)| name.eq_ignore_ascii_case("content-length"))
            .map_or(0, |(_, n)| n.trim().parse::<usize>().expect("size"));
        assert!(length < 64 * 1024);
        let mut body = vec![0; length];
        reader.read_exact(&mut body).expect("request body");
        Self {
            socket,
            headers,
            body,
        }
    }

    fn json(&self) -> Value {
        serde_json::from_slice(&self.body).expect("request JSON")
    }

    fn reply(mut self, body: &[u8]) {
        write!(
            self.socket,
            "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: {}\r\n\r\n",
            body.len()
        )
        .expect("header");
        self.socket.write_all(body).expect("reply");
    }
}

/// Noncanonical sample. A fixed 44-byte header parser would include metadata
/// as audio or read the sample rate from the wrong chunk.
fn pcm() -> Vec<u8> {
    let mut bytes = b"RIFF\0\0\0\0WAVEJUNK\x03\0\0\0odd\0fmt \x10\0\0\0".to_vec();
    bytes.extend([1, 0, 1, 0, 0x80, 0x3e, 0, 0, 0x00, 0x7d, 0, 0, 2, 0, 16, 0]);
    bytes.extend(b"data");
    bytes.extend(320u32.to_le_bytes());
    bytes.resize(bytes.len() + 320, 0);
    let len = (bytes.len() - 8) as u32;
    bytes[4..8].copy_from_slice(&len.to_le_bytes());
    bytes
}

#[test]
fn validation_is_offline_and_enforces_exact_destinations_and_provider_fields() {
    for link in [
        "http://remote.example",
        "https://user:secret@host",
        "https://example.org?x=private",
        "https://example.org#fragment",
        "https://example.org:123456",
        "http://localhost.evil",
        "file:///root",
        "https://ex ample.org",
        "https://example.org/%2e%2e/",
        "https://example.org/translate",
        "http://127.1:5200",
    ] {
        assert_eq!(
            speech::validate(settings(Kind::Coqui, link)).expect_err("unsafe address"),
            "speech.endpoint"
        );
    }
    let loopback = speech::validate(settings(Kind::Coqui, "http://localhost:5000")).expect("local");
    assert_eq!(loopback.address, "http://127.0.0.1:5000/api/tts");
    let openai =
        speech::validate(settings(Kind::Openai, "https://speech.example")).expect("defaults");
    assert_eq!(openai.address, "https://speech.example/v1/audio/speech");
    assert_eq!(openai.model, "kokoro");
    assert_eq!(openai.speaker, "af_heart");
    let (listener, mut server) = local(Kind::Gradio);
    let valid = speech::validate(server.clone()).expect("gradio");
    assert!(valid.address.ends_with("/gradio_api/call/speak"));
    assert_eq!(speech::validate(valid.clone()).expect("idempotent"), valid);
    for value in [
        "bad",
        "[true]",
        r#"["{text}","{text}"]"#,
        r#"[{"data":"{text}"}]"#,
        r#"["{text}",[42]]"#,
        r#"["{text}",1e9999]"#,
    ] {
        server.parameters = value.into();
        assert_eq!(
            speech::validate(server.clone()).expect_err("invalid parameters"),
            "speech.parameters"
        );
    }
    server.api_name = "../bad".into();
    assert_eq!(
        speech::validate(server).expect_err("method"),
        "speech.method"
    );
    assert!(listener.accept().is_err());
}

#[test]
fn no_request_without_valid_passage_live_approval_and_unique_token() {
    let (listener, server) = local(Kind::Coqui);
    for (id, passage, approved, code) in [
        ("denied", "private".into(), false, "speech.rejected"),
        ("blank", " \n\t".into(), true, "speech.rejected"),
        ("length", "🌕".repeat(161), true, "speech.tooLarge"),
        ("bad/id", "private".into(), true, "speech.rejected"),
    ] {
        assert_eq!(
            speech::render(server.clone(), passage, approved, id.into()).expect_err("blocked"),
            code
        );
    }
    speech::cancel("preempt").expect("early cancel");
    assert_eq!(
        speech::render(server, "private".into(), true, "preempt".into()).expect_err("cancelled"),
        "speech.cancelled"
    );
    assert!(listener.accept().is_err());
}

#[test]
fn direct_providers_send_one_bounded_utterance_and_return_validated_pcm() {
    const TEXT: &str = "A & B 猫";
    for (kind, id) in [
        (Kind::Coqui, "coqui"),
        (Kind::Piper, "piper"),
        (Kind::Openai, "openai"),
    ] {
        let (listener, mut server) = local(kind);
        server.speaker = " p3 ".into();
        server.language = "ja".into();
        server.speed = 1.5;
        let worker = thread::spawn(move || speech::render(server, TEXT.into(), true, id.into()));
        let wire = Wire::request(&listener);
        match kind {
            Kind::Coqui => {
                assert!(wire.headers.starts_with("POST /api/tts "));
                assert!(
                    wire.headers
                        .to_ascii_lowercase()
                        .contains("application/x-www-form-urlencoded")
                );
                let form: HashMap<_, _> = url::form_urlencoded::parse(&wire.body).collect();
                assert_eq!(form["speaker_id"], "p3");
                assert_eq!(form["language_id"], "ja");
                assert_eq!(form["text"], TEXT);
            }
            Kind::Piper => {
                assert!(wire.headers.starts_with("POST / "));
                assert_eq!(wire.json(), json!({"text":TEXT,"voice":"p3"}));
            }
            Kind::Openai => {
                assert!(wire.headers.starts_with("POST /v1/audio/speech "));
                assert_eq!(
                    wire.json(),
                    json!({"input":TEXT,"model":"kokoro","voice":"p3","speed":1.5,"response_format":"wav"})
                );
            }
            _ => unreachable!(),
        }
        wire.reply(&pcm());
        assert_eq!(worker.join().expect("worker").expect("synthesize"), pcm());
        assert!(listener.accept().is_err());
    }
}

#[test]
fn studio_probe_uses_the_validated_data_chunk_for_duration() {
    let (listener, server) = local(Kind::Piper);
    let worker = thread::spawn(move || speech::probe(server, "short".into(), true, "probe".into()));
    Wire::request(&listener).reply(&pcm());
    let info = worker.join().expect("worker").expect("probe");
    assert_eq!(info.sample_rate, 16_000);
    assert_eq!(info.channels, 1);
    assert_eq!(info.bits_per_sample, 16);
    assert_eq!(info.bytes, pcm().len() as u32);
    assert!((info.duration_seconds - 0.01).abs() < 1e-8);
}

#[test]
fn gradio_completes_on_a_split_event_without_waiting_for_server_eof() {
    for legacy in [true, false] {
        let (listener, mut server) = local(Kind::Gradio);
        server.legacy = legacy;
        let worker = thread::spawn(move || {
            speech::render(server, "A & B 猫".into(), true, format!("gradio-{legacy}"))
        });
        let root = if legacy { "" } else { "/gradio_api" };
        let post = Wire::request(&listener);
        assert!(
            post.headers
                .starts_with(&format!("POST {root}/call/speak "))
        );
        assert_eq!(post.json(), json!({"data":[null,"A & B 猫",2,"en",false]}));
        post.reply(br#"{"event_id":"abc-1"}"#);
        let mut events = Wire::request(&listener);
        assert!(
            events
                .headers
                .starts_with(&format!("GET {root}/call/speak/abc-1 "))
        );
        write!(events.socket,"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n").expect("stream");
        for part in [
            "event: heartbeat\r\ndata: null\r\n\r\nevent: comp",
            "lete\r",
            "\ndata: [null,\n",
            "data: {\"path\":\"/tmp/sound.wav\"}]\r\n\r\n",
        ] {
            write!(events.socket, "{:x}\r\n{part}\r\n", part.len()).expect("event");
        }
        let file = Wire::request(&listener);
        assert!(
            file.headers
                .starts_with(&format!("GET {root}/file=/tmp/sound.wav "))
        );
        file.reply(&pcm());
        assert_eq!(worker.join().expect("worker").expect("synthesize"), pcm());
        drop(events);
    }
}

#[test]
fn rejected_job_and_file_do_not_trigger_further_requests() {
    for (id, event) in [
        ("bad-job", None),
        (
            "bad-origin",
            Some(
                "event: complete\ndata: [null,{\"url\":\"https://other.example/gradio_api/file=x\"}]\n\n",
            ),
        ),
        (
            "bad-path",
            Some("event: complete\ndata: [null,{\"path\":\"/tmp/../secret\"}]\n\n"),
        ),
        ("bad-event", Some("event: error\ndata: private detail\n\n")),
    ] {
        let (listener, server) = local(Kind::Gradio);
        let worker =
            thread::spawn(move || speech::render(server, "private".into(), true, id.into()));
        let post = Wire::request(&listener);
        if let Some(data) = event {
            post.reply(br#"{"event_id":"safe"}"#);
            Wire::request(&listener).reply(data.as_bytes());
        } else {
            post.reply(br#"{"event_id":"../secret"}"#);
        }
        assert_eq!(
            worker.join().expect("worker").expect_err("blocked"),
            "speech.badResponse"
        );
        assert!(listener.accept().is_err());
    }
}

#[test]
fn cancellation_while_waiting_for_an_event_stops_the_download() {
    let (listener, server) = local(Kind::Gradio);
    let worker =
        thread::spawn(move || speech::render(server, "private".into(), true, "cancel-poll".into()));
    Wire::request(&listener).reply(br#"{"event_id":"safe"}"#);
    let _events = Wire::request(&listener);
    speech::cancel("cancel-poll").expect("cancel");
    assert_eq!(
        worker.join().expect("worker").expect_err("cancelled"),
        "speech.cancelled"
    );
    assert!(listener.accept().is_err());
}

#[test]
fn untrusted_audio_and_redirects_return_only_public_errors() {
    for (id, status, size, expected) in [
        ("bad-wave", 200, 7, "speech.badResponse"),
        ("huge-wave", 200, 6 * 1024 * 1024 + 1, "speech.tooLarge"),
        ("redirect", 302, 7, "speech.unavailable"),
        ("forbidden", 403, 7, "speech.unavailable"),
    ] {
        let (listener, server) = local(Kind::Piper);
        let worker =
            thread::spawn(move || speech::render(server, "private".into(), true, id.into()));
        let mut wire = Wire::request(&listener);
        write!(wire.socket,"HTTP/1.1 {status} Result\r\nLocation: /private\r\nConnection: close\r\nContent-Length: {size}\r\n\r\nprivate").expect("error reply");
        drop(wire);
        assert_eq!(
            worker.join().expect("worker").expect_err("audio error"),
            expected
        );
        assert!(listener.accept().is_err());
    }
}

#[test]
fn cancelling_a_pending_submission_stops_both_replay_and_event_polling() {
    let (listener, server) = local(Kind::Gradio);
    let client = server.clone();
    let run = thread::spawn(move || speech::render(client, "one".into(), true, "pending".into()));
    let mut first = Wire::request(&listener);
    assert_eq!(
        speech::render(server.clone(), "two".into(), true, "pending".into())
            .expect_err("duplicate"),
        "speech.busy"
    );
    speech::cancel("pending").expect("cancel");
    let body = br#"{"event_id":"safe"}"#;
    let _ = write!(
        first.socket,
        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n",
        body.len()
    );
    let _ = first.socket.write_all(body);
    assert_eq!(
        run.join().expect("worker").expect_err("cancel"),
        "speech.cancelled"
    );
    assert_eq!(
        speech::render(server, "three".into(), true, "pending".into()).expect_err("replay"),
        "speech.cancelled"
    );
    assert!(listener.accept().is_err());
}

#[test]
fn gradio_stops_oversized_live_events_before_downloading_any_file() {
    let (listener, server) = local(Kind::Gradio);
    let run =
        thread::spawn(move || speech::render(server, "private".into(), true, "event-limit".into()));
    Wire::request(&listener).reply(br#"{"event_id":"safe"}"#);
    let mut events = Wire::request(&listener);
    write!(
        events.socket,
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n"
    )
    .expect("header");
    let part = " ".repeat(128 * 1024 + 1);
    let _ = write!(events.socket, "{:x}\r\n{part}\r\n", part.len());
    assert_eq!(
        run.join().expect("worker").expect_err("oversize"),
        "speech.tooLarge"
    );
    assert!(listener.accept().is_err());
}

#[test]
fn seven_day_cleanup_requires_a_current_review_and_preserves_the_saved_voice() {
    use nextreader_engine::{
        api, data::sqlite::evict_path, domain::speech_profiles::SpeechProfile,
    };
    use std::{fs, time::SystemTime};

    let root = tempfile::tempdir().expect("profile directory");
    let db = root
        .path()
        .join("speech.sqlite3")
        .to_string_lossy()
        .into_owned();
    let mut server = settings(Kind::Piper, "http://localhost:5000");
    server.speaker = "amy".into();
    let profile = SpeechProfile {
        id: String::new(),
        name: "Narrator".into(),
        server,
    };
    let saved = api::speech_profile_save(db.clone(), profile, 0).expect("save voice");
    let id = saved.items[0].id.clone();
    let active = api::speech_profile_select(db.clone(), Some(id.clone()), saved.revision)
        .expect("select voice");
    assert_eq!(active.active_id, Some(id));
    assert_eq!(active.items[0].server.speaker, "amy");

    assert_eq!(api::speech_cache_size(db.clone(), false).expect("empty"), 0);
    let cache = fs::read_dir(root.path())
        .expect("profile")
        .map(|entry| entry.expect("entry"))
        .find(|entry| {
            entry
                .file_name()
                .to_string_lossy()
                .starts_with("speech-cache-v1-")
        })
        .expect("profile cache")
        .path();
    let old = cache.join(format!("{}.wav", "a".repeat(64)));
    let recent = cache.join(format!("{}.wav", "b".repeat(64)));
    let audio = pcm();
    fs::write(&old, &audio).expect("old clip");
    fs::write(&recent, &audio).expect("recent clip");
    let now = SystemTime::now();
    let age = |days: u64| {
        fs::OpenOptions::new()
            .write(true)
            .open(&old)
            .expect("open clip")
            .set_modified(now - Duration::from_secs(86_400 * days))
            .expect("set age");
    };
    age(9);
    let review = api::speech_aged_inventory(db.clone(), 7).expect("review");
    assert_eq!((review.clips, review.bytes as usize), (1, audio.len()));
    assert_eq!(
        api::speech_clear_aged_inventory(db.clone(), 6, review.revision.clone())
            .expect_err("same files, unapproved age"),
        "speech.stale"
    );
    age(8); // Same eligible name, size and count, different timestamp.
    assert_eq!(
        api::speech_clear_aged_inventory(db.clone(), 7, review.revision.clone())
            .expect_err("changed clip"),
        "speech.stale"
    );
    assert_eq!(fs::read(&old).expect("old preserved"), audio);
    assert_eq!(fs::read(&recent).expect("recent preserved"), audio);

    let fresh = api::speech_aged_inventory(db.clone(), 7).expect("review again");
    assert_eq!((fresh.clips, fresh.bytes as usize), (1, audio.len()));
    assert_ne!(fresh.revision, review.revision);
    api::speech_clear_aged_inventory(db.clone(), 7, fresh.revision).expect("approved cleanup");
    assert!(!old.try_exists().expect("old clip removed"));
    assert_eq!(fs::read(&recent).expect("recent retained"), audio);
    let left = api::speech_cache_inventory(db.clone()).expect("remaining clips");
    assert_eq!((left.clips, left.bytes as usize), (1, audio.len()));
    evict_path(&db);
    assert_eq!(
        api::speech_profiles_load(db.clone()).expect("reopen"),
        active
    );
    evict_path(&db);
}
