use super::{BASE64, TestServer, rpc_err, rpc_ok};
use base64::Engine as _;
use serde_json::{Value, json};
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::time::{Duration, Instant};

fn voice(address: &str) -> Value {
    json!({"kind":"piper","address":address,"speaker":"","language":"","model":"","speed":1.0,
        "apiName":"","parameters":"[\"{text}\"]","outputIndex":0,"legacy":false})
}

#[test]
fn web_profiles_are_revisioned_and_never_redirect_the_database() {
    let server = TestServer::start();
    let addr = server.addr();
    let initial = rpc_ok(addr, "speech_profiles_load", json!({}));
    assert_eq!(initial["items"], json!([]));
    let profile = json!({"name":"  Local  ","id":"","server":voice("http://localhost:5000")});
    let save = json!({"dbPath":"ignored","profile":profile,"expectedRevision":initial["revision"]});
    let first = rpc_ok(addr, "speech_profile_save", save.clone());
    assert_eq!(rpc_err(addr, "speech_profile_save", save), "speech.stale");
    let id = &first["items"][0]["id"];
    assert_eq!(first["items"][0]["name"], "Local");
    let selected = rpc_ok(
        addr,
        "speech_profile_select",
        json!({"id":id,"expectedRevision":first["revision"]}),
    );
    assert_eq!(&selected["activeId"], id);
    assert_eq!(rpc_ok(addr, "speech_profiles_load", json!({})), selected);
    let deleted = rpc_ok(
        addr,
        "speech_profile_delete",
        json!({"id":id,"expectedRevision":selected["revision"]}),
    );
    assert!(deleted["activeId"].is_null());
    assert_eq!(deleted["items"], json!([]));
    assert_eq!(
        rpc_err(
            addr,
            "speech_validate",
            json!({"server":voice("https://user:secret@example.org")})
        ),
        "speech.endpoint"
    );
    assert_eq!(
        rpc_err(
            addr,
            "speech_validate",
            json!({"server":{"kind":"private-input"}})
        ),
        "speech.rejected"
    );
    assert_eq!(
        rpc_ok(
            addr,
            "speech_passage_ends",
            json!({"text":format!("{}😀","a".repeat(319))})
        ),
        json!([319, 321])
    );
}

fn pcm() -> Vec<u8> {
    let mut wav=b"RIFF\x64\x01\0\0WAVEfmt \x10\0\0\0\x01\0\x01\0\x80\x3e\0\0\0\x7d\0\0\x02\0\x10\0data\x40\x01\0\0".to_vec();
    wav.resize(364, 0);
    wav
}

#[test]
fn web_speech_sends_only_approved_passages_and_returns_audio_or_metadata() {
    let server = TestServer::start();
    let addr = server.addr();
    let provider = TcpListener::bind("127.0.0.1:0").expect("local provider");
    provider.set_nonblocking(true).expect("nonblocking");
    let endpoint = format!("http://{}", provider.local_addr().expect("address"));
    let profile = rpc_ok(addr, "speech_validate", json!({"server":voice(&endpoint)}));
    let request = |approved: bool, id: &str| json!({"server":profile,"passage":"Solo","approved":approved,"requestId":id});
    assert_eq!(
        rpc_err(addr, "speech_render", request(false, "web-denied")),
        "speech.rejected"
    );
    rpc_ok(addr, "speech_cancel", json!({"requestId":"web-cancel"}));
    assert_eq!(
        rpc_err(addr, "speech_probe", request(true, "web-cancel")),
        "speech.cancelled"
    );
    assert!(provider.accept().is_err());
    let fixture = std::thread::spawn(move || {
        let until = Instant::now() + Duration::from_secs(8);
        for _ in 0..2 {
            let mut socket = super::accept_provider(&provider, until);
            let mut reader = BufReader::new(&socket);
            let mut length = None;
            for line in reader.by_ref().lines() {
                let line = line.expect("request line");
                if line.is_empty() {
                    break;
                }
                if let Some(size) = line.to_ascii_lowercase().strip_prefix("content-length:") {
                    length = Some(size.trim().parse::<usize>().expect("length"));
                }
            }
            let mut body = vec![0; length.expect("content length")];
            reader.read_exact(&mut body).expect("body");
            assert_eq!(
                serde_json::from_slice::<Value>(&body).expect("payload"),
                json!({"text":"Solo"})
            );
            let bytes = pcm();
            write!(&mut socket,"HTTP/1.1 200 OK\r\nContent-Type: audio/wav\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",bytes.len()).expect("headers");
            socket.write_all(&bytes).expect("audio");
        }
    });
    let meta = rpc_ok(addr, "speech_probe", request(true, "web-metadata"));
    assert_eq!(
        meta,
        json!({"sampleRate":16000,"channels":1,"bitsPerSample":16,"durationSeconds":0.01,"bytes":364})
    );
    let audio = rpc_ok(addr, "speech_render", request(true, "web-render"));
    assert_eq!(audio, BASE64.encode(pcm()));
    fixture.join().expect("provider");
}

#[test]
fn older_listening_position_checks_the_server_library_only() {
    let server = TestServer::start();
    let addr = server.addr();
    let book = rpc_ok(
        addr,
        "save_book",
        json!({"title":"Lake","author":"Ada","chapters":[
            {"title":"Same","text":"First."},
            {"title":"Same","text":"Second."},
            {"title":"Last","text":"Third."}
        ]}),
    );
    let method = "speech_legacy_matches";
    let args = |index: i32, name: &str| json!({"bookId":book["id"],"index":index,"title":name,"db":"ignored"});
    assert_eq!(rpc_ok(addr, method, args(1, "Lake · Same")), 2);
    assert_eq!(rpc_ok(addr, method, args(2, "Lake · Last")), 1);
    assert_eq!(rpc_ok(addr, method, args(2, "Lake · Same")), 0);
    assert_eq!(
        rpc_err(addr, method, args(-1, "Lake · Last")),
        "speech.rejected"
    );
}
