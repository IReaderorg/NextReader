#![cfg(windows)]
use serde_json::{Value, json};
use std::{
    io::{Read, Write},
    process::{Command, Stdio},
};

fn frame(request: Value) -> Vec<u8> {
    let raw = request.to_string().into_bytes();
    let mut data = (raw.len() as u32).to_be_bytes().to_vec();
    data.extend(raw);
    data
}

fn read(input: &mut impl Read) -> Value {
    let mut size = [0; 4];
    input.read_exact(&mut size).expect("read frame header");
    let mut bytes = vec![0; u32::from_be_bytes(size) as usize];
    input.read_exact(&mut bytes).expect("read event");
    serde_json::from_slice(&bytes).expect("valid event")
}

fn supervisor() -> std::process::Child {
    Command::new(env!("CARGO_BIN_EXE_nextreader-js-supervisor"))
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .env("NEXTREADER_TEST_SECRET", "never-inherit")
        .spawn()
        .expect("launch trusted supervisor")
}

fn request() -> Value {
    json!({
        "v":1, "type":"run", "id":"fixture",
        "origins":["https://catalog.example.org"],
        "operation":{"kind":"search","term":"leaf","page":1},
        "script":"exports.default={id:'fixture',async searchNovels(q,p){const r=await fetch('https://catalog.example.org/?p='+p);return [{name:q+await r.text(),path:'book'}];}};",
    })
}

#[test]
fn isolated_worker_round_trips_one_synthetic_search() {
    let mut child = supervisor();
    let mut stdin = child.stdin.take().expect("input");
    let start = request();
    stdin.write_all(&frame(start)).expect("request");
    stdin
        .write_all(&frame(
            json!({"v":1,"type":"response","serial":1,"status":200,"headers":{},"body":"!"}),
        ))
        .expect("reply");
    drop(stdin);
    let result = child.wait_with_output().expect("supervisor");
    assert!(
        result.status.success(),
        "status {:?}: {}",
        result.status.code(),
        String::from_utf8_lossy(&result.stderr)
    );
    let mut events = result.stdout.as_slice();
    let fetch = read(&mut events);
    assert_eq!(fetch["type"], "fetch");
    assert_eq!(fetch["request"]["url"], "https://catalog.example.org/?p=1");
    assert_eq!(read(&mut events)["output"]["Books"][0]["name"], "leaf!");
    assert!(events.is_empty());
    assert!(result.stderr.is_empty());
}

#[test]
fn a_missing_grant_never_produces_a_fetch() {
    let mut child = supervisor();
    let mut start = request();
    start["origins"] = json!([]);
    child
        .stdin
        .take()
        .expect("input")
        .write_all(&frame(start))
        .expect("request");
    let result = child.wait_with_output().expect("worker");
    assert!(result.status.success());
    let mut out = result.stdout.as_slice();
    assert_eq!(
        read(&mut out)["error"]["OriginRequired"],
        "https://catalog.example.org"
    );
    assert!(out.is_empty());
}

#[test]
fn silent_broker_cannot_hold_the_child_open() {
    use std::time::{Duration, Instant};
    let mut child = supervisor();
    let mut input = child.stdin.take().expect("input");
    let mut output = child.stdout.take().expect("output");
    input.write_all(&frame(request())).expect("request");
    let fetch = read(&mut output);
    assert_eq!(fetch["type"], "fetch");
    let until = Instant::now() + Duration::from_secs(17);
    loop {
        if let Some(exit) = child.try_wait().expect("worker status") {
            assert!(!exit.success(), "blocked broker must fail closed");
            break;
        }
        if Instant::now() > until {
            let _ = child.kill();
            let _ = child.wait();
            panic!("worker did not enforce its own deadline");
        }
        std::thread::sleep(Duration::from_millis(30));
    }
    drop(input);
}

#[test]
fn supervisors_never_cancel_a_sibling() {
    let mut waiting = supervisor();
    let mut input = waiting.stdin.take().expect("input");
    let mut output = waiting.stdout.take().expect("output");
    input.write_all(&frame(request())).expect("request");
    assert_eq!(read(&mut output)["type"], "fetch");
    let mut other = supervisor();
    let mut writer = other.stdin.take().expect("sibling input");
    let mut reader = other.stdout.take().expect("sibling output");
    writer.write_all(&frame(request())).expect("request");
    assert_eq!(read(&mut reader)["type"], "fetch");
    waiting.kill().expect("stop only this supervisor");
    waiting.wait().expect("wait cancelled supervisor");
    writer
        .write_all(&frame(
            json!({"v":1,"type":"response","serial":1,"status":200,"headers":{},"body":"?"}),
        ))
        .expect("sibling response");
    assert_eq!(read(&mut reader)["output"]["Books"][0]["name"], "leaf?");
    assert!(other.wait().expect("sibling").success());
    // A subsequent normal launch also reclaims a stale lease left by hard cancellation.
    let mut cleanup = supervisor();
    cleanup
        .stdin
        .take()
        .expect("cleanup input")
        .write_all(&frame(json!({"v":2})))
        .expect("invalid frame");
    assert!(!cleanup.wait().expect("cleanup").success());
}
