use nextreader_js_host::{MAX_FRAME, serve};
use serde_json::{Value, json};
use std::io::{Cursor, Read};

const MODULE: &str = r#"
    exports.default = {
      id:'fixture',
      async searchNovels(q, page) {
        const result = await fetch('https://catalog.example.org/?page=' + page);
        return [{name: q + await result.text(), path:'opaque'}];
      }
    };
"#;

fn frame(value: Value) -> Vec<u8> {
    let raw = value.to_string().into_bytes();
    let mut result = (raw.len() as u32).to_be_bytes().to_vec();
    result.extend(raw);
    result
}

fn start(origins: Vec<&str>) -> Vec<u8> {
    frame(json!({
      "v":1,"type":"run","script":MODULE,"id":"fixture","origins":origins,
      "operation":{"kind":"search","term":"雪","page":1}
    }))
}

fn next(output: &mut Cursor<Vec<u8>>) -> Value {
    let mut len = [0; 4];
    output.read_exact(&mut len).expect("frame");
    let mut buf = vec![0; u32::from_be_bytes(len) as usize];
    output.read_exact(&mut buf).expect("data");
    serde_json::from_slice(&buf).expect("object")
}

#[test]
fn command_round_trips_only_one_operation() {
    let mut data = start(vec!["https://catalog.example.org"]);
    data.extend(frame(
        json!({"v":1,"type":"response","serial":1,"status":200,"headers":{},"body":"fall"}),
    ));
    data.extend(start(vec![]));
    let mut writer = Vec::new();
    serve(data.as_slice(), &mut writer).expect("serve");
    let mut out = Cursor::new(writer);
    let fetch = next(&mut out);
    assert_eq!(fetch["v"], 1);
    assert_eq!(fetch["type"], "fetch");
    assert_eq!(fetch["serial"], 1);
    assert_eq!(
        fetch["request"]["url"],
        "https://catalog.example.org/?page=1"
    );
    assert_eq!(fetch["maxBytes"], 2097152);
    assert!(fetch["remainingMs"].as_u64().is_some_and(|ms| ms <= 12000));
    let result = next(&mut out);
    assert_eq!(result["type"], "result");
    assert_eq!(result["output"]["Books"][0]["name"], "雪fall");
    assert_eq!(out.position(), out.get_ref().len() as u64);
}

#[test]
fn consent_is_a_terminal_error_without_a_fetch_event() {
    let mut writer = Vec::new();
    serve(start(vec![]).as_slice(), &mut writer).expect("serve");
    let event = next(&mut Cursor::new(writer));
    assert_eq!(event["type"], "error");
    assert_eq!(
        event["error"]["OriginRequired"],
        "https://catalog.example.org"
    );
}

#[test]
fn malformed_and_oversized_inputs_do_not_reach_the_vm() {
    for input in [
        vec![0, 0],
        vec![0, 0, 0, 0],
        ((MAX_FRAME + 1) as u32).to_be_bytes().to_vec(),
        frame(json!({"v":2,"type":"run"})),
    ] {
        let mut writer = Vec::new();
        assert!(serve(input.as_slice(), &mut writer).is_err());
        assert!(writer.is_empty());
    }
}

#[test]
fn cancellation_denial_and_wrong_serial_never_return_content() {
    for (reply, expected) in [
        (
            json!({"v":1,"type":"cancel","serial":1}),
            json!("Cancelled"),
        ),
        (
            json!({"v":1,"type":"denied","serial":1}),
            json!({"Broker":"Denied"}),
        ),
        (
            json!({"v":1,"type":"response","serial":2,"status":200,"headers":{},"body":"stale"}),
            json!({"Broker":"Denied"}),
        ),
        (
            json!({"v":2,"type":"response","serial":1,"status":200,"headers":{},"body":"stale"}),
            json!({"Broker":"Denied"}),
        ),
        (
            json!({"v":1,"type":"response","serial":1,"status":200,"headers":{},"body":"a".repeat((2<<20)+1)}),
            json!({"Broker":"TooLarge"}),
        ),
    ] {
        let mut data = start(vec!["https://catalog.example.org"]);
        data.extend(frame(reply));
        let mut writer = Vec::new();
        serve(data.as_slice(), &mut writer).expect("serve");
        let mut out = Cursor::new(writer);
        assert_eq!(next(&mut out)["type"], "fetch");
        assert_eq!(next(&mut out)["error"], expected);
    }
}

#[test]
fn stdio_harness_runs_one_synthetic_module_over_binary_pipes() {
    use std::{
        io::Write,
        process::{Command, Stdio},
    };
    let mut child = Command::new(env!("CARGO_BIN_EXE_nextreader-js-worker"))
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("launch fixture worker");
    let mut input = child.stdin.take().expect("input");
    let mut data = start(vec!["https://catalog.example.org"]);
    data.extend(frame(
        json!({"v":1,"type":"response","serial":1,"status":200,"headers":{},"body":"fall"}),
    ));
    input.write_all(&data).expect("write input");
    drop(input);
    let result = child.wait_with_output().expect("worker response");
    assert!(result.status.success());
    assert!(result.stderr.is_empty());
    let mut out = Cursor::new(result.stdout);
    assert_eq!(next(&mut out)["type"], "fetch");
    assert_eq!(next(&mut out)["output"]["Books"][0]["name"], "雪fall");
    assert_eq!(out.position(), out.get_ref().len() as u64);
}

#[test]
fn explicit_ireader_initializer_uses_the_same_bounded_fetch_and_result_events() {
    let script = r#"
        globalThis.initSea=()=>({id:'7700123456789012345',name:'Sea',lang:'en',registered:true});
        globalThis.SourceBridge={async search(id,query,page){
            const reply=await fetch('https://catalog.example.org/search/'+page);
            return JSON.stringify({mangas:[{key:id,title:query+await reply.text()}],hasNextPage:false});
        }};
    "#;
    let run = |init: &str| {
        frame(json!({
            "v":1,"type":"run","id":"7700123456789012345","initFunction":init,"script":script,
            "origins":["https://catalog.example.org"],"operation":{"kind":"search","term":"雨","page":2}
        }))
    };
    let mut input = run("initSea");
    input.extend(frame(
        json!({"v":1,"type":"response","serial":1,"status":200,"headers":{},"body":"fall"}),
    ));
    let mut output = Vec::new();
    serve(input.as_slice(), &mut output).expect("serve IReader");
    let mut events = Cursor::new(output);
    let fetch = next(&mut events);
    assert_eq!(fetch["type"], "fetch");
    assert_eq!(
        fetch["request"]["url"],
        "https://catalog.example.org/search/2"
    );
    let result = next(&mut events);
    assert_eq!(result["output"]["Books"][0]["name"], "雨fall");
    assert_eq!(result["output"]["Books"][0]["path"], "7700123456789012345");
    assert_eq!(events.position(), events.get_ref().len() as u64);
    let mut rejected = Vec::new();
    serve(run("initSea()").as_slice(), &mut rejected).expect("rejection");
    assert_eq!(next(&mut Cursor::new(rejected))["error"], "InvalidInput");
}

#[test]
fn a_partial_ireader_field_cannot_downgrade_a_module_to_lnreader() {
    for value in [json!(null), json!(7), json!(["initSea"])] {
        let data = frame(json!({
            "v":1,"type":"run","id":"fixture","initFunction":value,"script":MODULE,"origins":[],
            "operation":{"kind":"search","term":"x","page":1}
        }));
        let mut out = Vec::new();
        assert!(serve(data.as_slice(), &mut out).is_err());
        assert!(out.is_empty());
    }
}

#[test]
fn novel_details_and_chapters_share_a_single_sandbox_and_explicit_broker_grant() {
    let script = r#"
        globalThis.initSea=()=>({id:'7700123456789012345',registered:true});
        globalThis.SourceBridge={
            async getBookDetails(id,book){
                const detail=await fetch(JSON.parse(book).key);
                this.selected=await detail.json();
                return JSON.stringify(this.selected);
            },
            async getChapters(id,book){
                if(this.selected.key!==JSON.parse(book).key) throw Error();
                return (await fetch(this.selected.key+'/chapters')).text();
            }
        };
    "#;
    let mut data = frame(json!({
        "v":1,"type":"run","id":"7700123456789012345","initFunction":"initSea","script":script,
        "origins":["https://catalog.example.org"],"operation":{"kind":"novel","path":"https://catalog.example.org/sea"}
    }));
    for (serial, body) in [
        (
            1,
            json!({"key":"https://catalog.example.org/sea","title":"Sea","author":"Writer"}),
        ),
        (2, json!([{"key":"page-1","name":"First","number":1}])),
    ] {
        data.extend(frame(json!({"v":1,"type":"response","serial":serial,"status":200,"headers":{},"body":body.to_string()})));
    }
    let mut output = Vec::new();
    serve(data.as_slice(), &mut output).expect("serve");
    let mut events = Cursor::new(output);
    let first = next(&mut events);
    let second = next(&mut events);
    assert_eq!(first["serial"], 1);
    assert_eq!(second["serial"], 2);
    assert_eq!(
        second["request"]["url"],
        "https://catalog.example.org/sea/chapters"
    );
    let result = next(&mut events);
    assert_eq!(result["output"]["Novel"]["name"], "Sea");
    assert_eq!(result["output"]["Novel"]["chapters"][0]["path"], "page-1");
    assert_eq!(events.position(), events.get_ref().len() as u64);
}
