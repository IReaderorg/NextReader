//! Exercise the real author CLI and anonymous host resolver with static replies.
use nextreader_source_host::protocol::pack_ptr_len;
use serde_json::{Value, json};
use std::{fs, path::PathBuf, process::Command};

const ID: &str = "test.fixture.links";
const CATALOG: &str = "https://catalog.example.test";
const MEDIA: &str = "https://media.example.test";
const SERVER: &str = "links.v1.episode.private-example";
const NEXT: &str = "opaque-fixture-cursor";

fn module() -> Vec<u8> {
    // The import-free ABI 1 reply table used by wasm_sources/video/content.rs.
    // Fixture Novel does not expose selected servers. This guest dispatches
    // by operation initial and cannot issue an HTTP or WebView request.
    const MODULE: &[u8] = b"\0asm\x01\0\0\0\
        \x01\x10\x03\x60\0\x01\x7f\x60\x01\x7f\x01\x7f\x60\x02\x7f\x7f\x01\x7e\
        \x03\x04\x03\0\x01\x02\x05\x04\x01\x01\x01\x01\
        \x07\x48\x04\x06memory\x02\0\x16nextreader_abi_version\0\0\
        \x10nextreader_alloc\0\x01\x0fnextreader_call\0\x02\
        \x0a\x1a\x03\x04\0\x41\x01\x0b\x05\0\x41\x80\x20\x0b\
        \x0d\0\x20\0\x2d\0\x07\x41\x03\x74\x29\x03\0\x0b\
        \x0b\x87\x20\x01\0\x41\0\x0b\x80\x20";
    let manifest = json!({
        "kind":"manifest",
        "manifest":{"id":ID,"name":"Fixture","lang":"en","version":1,"base_urls":[CATALOG,MEDIA]},
        "extensions":{"capabilities":[
            {"id":"source.content","version":1,"required":true},
            {"id":"source.resolve","version":1,"required":true},
            {"id":"source.playback_links","version":1,"required":true}
        ]}
    });
    let selected = json!({
        "kind":"content","version":1,"next_cursor":NEXT,
        "work":{"key":SERVER,"kind":"series","title":"Private Fixture Title","parts":[{
            "key":"episode","kind":"episode","title":"First","segments":[{
                "key":"media","kind":"video","tracks":[{
                    "key":"high","kind":"video","label":"720p",
                    "url":format!("{MEDIA}/private-example.mp4?variant=synthetic")
                }]
            }]
        }]}
    });
    let mut data = [0u8; 4096];
    let mut offset = 2048;
    for (op, reply) in [
        (b'm', manifest),
        (b'l', json!({"kind":"listings","listings":[]})),
        (b'r', selected),
    ] {
        let bytes = serde_json::to_vec(&reply).expect("fixture reply");
        let end = offset + bytes.len();
        data[offset..end].copy_from_slice(&bytes);
        let slot = usize::from(op) * 8;
        let packed = pack_ptr_len(offset as i32, bytes.len() as i32);
        data[slot..slot + 8].copy_from_slice(&packed.to_le_bytes());
        offset = end;
    }
    [MODULE, &data].concat()
}

struct Fixture(PathBuf);

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn packaged_types_are_compared_as_labels_and_checked_against_the_release() {
    let dir = std::env::temp_dir().join(format!("nextreader-link-types-{}", std::process::id()));
    fs::create_dir(&dir).expect("exclusive fixture directory");
    let fixture = Fixture(dir);
    let run = |args: &[&str]| {
        Command::new(env!("CARGO_BIN_EXE_nextreader-source"))
            .current_dir(&fixture.0)
            .args(args)
            .output()
            .expect("offline author command")
    };
    let mut bytes = module();
    fs::write(fixture.0.join("legacy.wasm"), &bytes).expect("legacy module");
    // Append only the custom section. Both lengths fit one unsigned LEB128 byte.
    let name = b"omnira.types.v1";
    let tags = json!({(ID): ["serial", "movie"]}).to_string();
    let size = 1 + name.len() + tags.len();
    assert!(size < 128);
    bytes.extend_from_slice(&[0, size as u8, name.len() as u8]);
    bytes.extend_from_slice(name);
    bytes.extend_from_slice(tags.as_bytes());
    fs::write(fixture.0.join("tagged.wasm"), bytes).expect("tagged module");

    let inspect = run(&["inspect", "tagged.wasm"]);
    assert!(inspect.status.success());
    let report: Value = serde_json::from_slice(&inspect.stdout).expect("inspection");
    assert_eq!(report["supportedTypes"], json!(["series", "movie"]));
    let compare = run(&["compare", "legacy.wasm", "tagged.wasm"]);
    assert!(compare.status.success());
    let diff: Value = serde_json::from_slice(&compare.stdout).expect("comparison");
    let pair = &diff["variants"][0];
    assert_eq!(pair["previous"]["supportedTypes"], json!(["novel"]));
    assert_eq!(pair["proposed"]["supportedTypes"], report["supportedTypes"]);
    assert_eq!(
        pair["changes"],
        json!(["supportedTypes", "sameVersionDifferentBytes"])
    );
    assert_eq!(pair["addedOrigins"], json!([]));
    assert_eq!(pair["removedOrigins"], json!([]));

    let mut index = json!({"repo_version":1, "sources":[{
        "id":ID, "name":"Fixture", "lang":"en", "version":1, "abi":1,
        "origins":[CATALOG, MEDIA], "sha256":report["sha256"],
        "wasm_url":"https://repo.example.test/tagged.wasm"
    }]});
    let validate = |index: &Value| {
        fs::write(fixture.0.join("index.json"), index.to_string()).expect("index");
        run(&[
            "validate",
            "tagged.wasm",
            "--index",
            "index.json",
            "--repo-url",
            "https://repo.example.test/index.json",
        ])
    };
    assert!(validate(&index).status.success());
    index["sources"][0]["supportedTypes"] = json!(["series", "movie"]);
    assert!(validate(&index).status.success());
    index["sources"][0]["supportedTypes"] = json!(["movie", "series"]);
    let mismatch = validate(&index);
    assert!(!mismatch.status.success());
    assert!(String::from_utf8_lossy(&mismatch.stderr).contains("supportedTypes"));
}

#[test]
fn selected_server_replay_scopes_each_grant_and_redacts_the_result() {
    let request = json!({"op":"resolve","version":1,"work_key":SERVER});
    let mut continued = request.clone();
    continued["cursor"] = json!(NEXT);
    let mut with_part = request.clone();
    with_part["part_key"] = json!("episode");
    // Returning the incoming cursor again must fail. This distinguishes a
    // real continuation from silently replaying a first-page request.
    let suite = json!({"version":1,"source":ID,"cases":[
        {"name":"server","request":request,"grants":[MEDIA],
         "expect":{"kind":"content","next_cursor":NEXT,"work":{"key":SERVER,"parts":[{
             "segments":[{"tracks":[{"key":"high","label":"720p"}]}]
         }]}}},
        {"name":"catalogOnly","request":request,"grants":[CATALOG],
         "expectError":"source.permission"},
        {"name":"noGrant","request":request,"expectError":"source.permission"},
        {"name":"repeatedCursor","request":continued,"grants":[MEDIA],
         "expectError":"source.invalid_response"},
        {"name":"partIsNotServer","request":with_part,"grants":[MEDIA],
         "expectError":"source.permission"}
    ]});
    let dir = std::env::temp_dir().join(format!("nextreader-links-{}", std::process::id()));
    fs::create_dir(&dir).expect("exclusive fixture directory");
    let fixture = Fixture(dir);
    fs::write(fixture.0.join("links.wasm"), module()).expect("static module");
    fs::write(fixture.0.join("cases.json"), suite.to_string()).expect("offline cases");
    let output = Command::new(env!("CARGO_BIN_EXE_nextreader-source"))
        .current_dir(&fixture.0)
        .args(["test", "links.wasm", "--cases", "cases.json", "--trace"])
        .output()
        .expect("offline replay");
    for bytes in [&output.stdout, &output.stderr] {
        let text = String::from_utf8_lossy(bytes);
        for private in [
            SERVER,
            NEXT,
            CATALOG,
            MEDIA,
            "private-example",
            "variant=synthetic",
            "Private Fixture Title",
        ] {
            assert!(!text.contains(private), "replay leaked fixture data");
        }
    }
    assert!(output.status.success());
    let report: Value = serde_json::from_slice(&output.stdout).expect("redacted summary");
    assert_eq!(report["passed"], 5);
    assert_eq!(report["failed"], 0);
    let cases = report["cases"].as_array().expect("case summaries");
    assert_eq!(cases[0]["operation"], "resolve");
    assert_eq!(cases[0]["kind"], "content");
    assert_eq!(cases[0]["resultSha256"].as_str().map(str::len), Some(64));
    assert_eq!(cases[1]["error"], "source.permission");
    assert_eq!(cases[2]["error"], "source.permission");
    assert_eq!(cases[3]["error"], "source.invalid_response");
    assert_eq!(cases[4]["error"], "source.permission");
    for case in cases {
        assert_eq!(case["requests"], 0);
        assert_eq!(case["trace"], json!([]));
    }
}
