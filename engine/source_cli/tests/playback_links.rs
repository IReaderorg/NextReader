//! Exercise the real author CLI and anonymous host resolver with static replies.
use omnira_source_host::protocol::pack_ptr_len;
use serde_json::{Value, json};
use std::{fs, path::PathBuf, process::Command};

const ID: &str = "test.fixture.links";
const CATALOG: &str = "https://catalog.example.test";
const MEDIA: &str = "https://media.example.test";
const SERVER: &str = "links.v1.episode.private-example";
const NEXT: &str = "opaque-fixture-cursor";

fn module() -> Vec<u8> {
    replies(false)
}

const PROVIDER: &str = "https://provider.example.test";
const BUILTIN: &str = "links.v1.builtin.filmtest.private-selection";

const EXPORTS: &[u8] = b"\x07\x3c\x04\x06memory\x02\0\x12omnira_abi_version\0\0\
        \x0comnira_alloc\0\x01\x0bomnira_call\0\x02";

fn replies(provider: bool) -> Vec<u8> {
    with_exports(provider, EXPORTS)
}

fn with_exports(provider: bool, exports: &[u8]) -> Vec<u8> {
    with_content(provider.then_some(BUILTIN), exports, None)
}

fn with_content(selection: Option<&str>, exports: &[u8], content: Option<Value>) -> Vec<u8> {
    // The import-free ABI 1 reply table used by wasm_sources/video/content.rs.
    // Fixture Novel does not expose selected servers. This guest dispatches
    // by operation initial and cannot issue an HTTP or WebView request.
    const PREFIX: &[u8] = b"\0asm\x01\0\0\0\
        \x01\x10\x03\x60\0\x01\x7f\x60\x01\x7f\x01\x7f\x60\x02\x7f\x7f\x01\x7e\
        \x03\x04\x03\0\x01\x02\x05\x04\x01\x01\x01\x01";
    const CODE: &[u8] = b"\x0a\x1a\x03\x04\0\x41\x01\x0b\x05\0\x41\x80\x20\x0b\
        \x0d\0\x20\0\x2d\0\x07\x41\x03\x74\x29\x03\0\x0b\
        \x0b\x87\x20\x01\0\x41\0\x0b\x80\x20";
    let mut manifest = json!({
        "kind":"manifest",
        "manifest":{"id":ID,"name":"Fixture","lang":"en","version":1,"base_urls":[CATALOG,MEDIA]},
        "extensions":{"capabilities":[
            {"id":"source.content","version":1,"required":true},
            {"id":"source.resolve","version":1,"required":true},
            {"id":"source.playback_links","version":1,"required":true}
        ]}
    });
    let mut selected = json!({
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
    if let Some(selection) = selection {
        for id in [
            "source.playback_index",
            "source.preferences",
            "source.playback_services",
            "source.playback_providers",
            "host.playback_context",
            "host.http.cookies",
        ] {
            manifest["extensions"]["capabilities"]
                .as_array_mut()
                .expect("capabilities")
                .push(json!({"id":id,"version":1,"required":true}));
        }
        manifest["extensions"]["capabilities"]
            .as_array_mut()
            .expect("capabilities")
            .push(json!({"id":"host.http","version":2,"required":true}));
        selected["work"]["key"] = json!(selection);
        selected["next_cursor"] = Value::Null;
        selected["work"]["parts"][0]["segments"][0]["tracks"] = json!([
            {"key":"stream","kind":"video","label":"private rendition",
             "url":"https://stream.example.test/master.m3u8?variant=synthetic"},
            {"key":"second","kind":"video","label":"private backup",
             "url":"https://stream.example.test/movie.mp4?hint=.m3u8"},
            {"key":"words","kind":"subtitle","label":"private captions","language":"en",
             "url":"https://words.example.test/secret.vtt"}
        ]);
    }
    let mut data = [0u8; 4096];
    let mut offset = 2048;
    for (op, reply) in [
        (b'm', manifest),
        (
            b'l',
            json!({"kind":"listings","listings":[{"id":"home","label":"Home"}]}),
        ),
        (
            b'b',
            json!({"kind":"book_page","page":{"books":[{"key":"private","title":"private"}]}}),
        ),
        (b's', json!({"kind":"book_page","page":{"books":[]}})),
        (
            b'p',
            json!({"kind":"preferences","version":1,"schema":{"version":1,"items":[]}}),
        ),
        (b'r', selected),
    ]
    .into_iter()
    .chain(content.map(|reply| (b'c', reply)))
    {
        let bytes = serde_json::to_vec(&reply).expect("fixture reply");
        let end = offset + bytes.len();
        data[offset..end].copy_from_slice(&bytes);
        let slot = usize::from(op) * 8;
        let packed = pack_ptr_len(offset as i32, bytes.len() as i32);
        data[slot..slot + 8].copy_from_slice(&packed.to_le_bytes());
        offset = end;
    }
    [PREFIX, exports, CODE, &data].concat()
}

#[test]
fn original_abi_one_exports_work_as_a_set_without_rewriting_identity() {
    use omnira_source_host::{
        policy::NetworkPolicy,
        runtime::{SourceContext, WasmSourceHost},
    };

    let host = WasmSourceHost::default();
    let mut context = SourceContext::new(NetworkPolicy::strict(Vec::new()));
    let original = b"\x07\x48\x04\x06memory\x02\0\x16nextreader_abi_version\0\0\
        \x10nextreader_alloc\0\x01\x0fnextreader_call\0\x02";
    let guest = with_exports(false, original);
    let manifest = host
        .inspect_manifest(&guest, &mut context)
        .expect("original ABI 1");
    assert_eq!(manifest.id, ID);
    assert_eq!(
        host.listings(&guest, &mut context).expect("listing")[0].id,
        "home"
    );

    // A renamed allocator must not be borrowed by a guest from another namespace.
    let mixed = b"\x07\x44\x04\x06memory\x02\0\x16nextreader_abi_version\0\0\
        \x0comnira_alloc\0\x01\x0fnextreader_call\0\x02";
    assert!(
        host.inspect_manifest(&with_exports(false, mixed), &mut context)
            .is_err()
    );
}

struct Fixture(PathBuf);

#[test]
fn direct_media_probe_reports_only_the_reviewed_host_without_opening_video() {
    let dir = std::env::temp_dir().join(format!("omnira-direct-probe-{}", std::process::id()));
    fs::create_dir(&dir).expect("exclusive fixture directory");
    let fixture = Fixture(dir);
    let content = json!({
        "kind":"content","version":1,
        "work":{"key":"private-work","kind":"movie","title":"Private movie","parts":[{
            "key":"movie","kind":"movie","title":"Private movie","segments":[{
                "key":"media","kind":"video","tracks":[
                    {"key":"sd","kind":"video","label":"360p","url":format!("{MEDIA}/private.mp4")},
                    {"key":"hd","kind":"video","label":"720p","url":format!("{MEDIA}/private-hd.mp4")},
                    {"key":"other","kind":"video","label":"Other","url":format!("{CATALOG}/private.mp4")},
                    {"key":"sub","kind":"subtitle","label":"English","language":"en",
                     "url":format!("{CATALOG}/private.vtt")}
                ]
            }]
        }]}
    });
    fs::write(
        fixture.0.join("direct.wasm"),
        with_content(None, EXPORTS, Some(content)),
    )
    .expect("write the direct media fixture");
    // No guest HTTP imports or media consent. The descriptors are local.
    for (origin, count) in [(MEDIA, 2), (CATALOG, 1), (PROVIDER, 0)] {
        let result = Command::new(env!("CARGO_BIN_EXE_omnira-source"))
            .current_dir(&fixture.0)
            .args([
                "probe",
                "direct.wasm",
                "--live",
                "--source",
                ID,
                "--catalog-origins",
                &format!("{CATALOG},{MEDIA}"),
                "--work",
                "https://catalog.example.test/private-work",
                "--provider-origin",
                origin,
            ])
            .output()
            .expect("probe the selected origin without a media request");
        let report: Value = serde_json::from_slice(&result.stdout).expect("probe output");
        assert_eq!(result.status.success(), count > 0, "{report}");
        assert_eq!(report["decoder"], "notRun");
        if count > 0 {
            assert_eq!(report["stage"], "descriptors");
            assert_eq!(report["qualities"], count);
            // The reviewed catalog also hosts a subtitle for the separate
            // media server. Listing it should not fetch either resource.
            assert_eq!(report["captions"], 1);
        } else {
            assert_eq!(report["stage"], "originReview");
        }
        assert!(report.get("mediaHttp").is_none());
        assert!(report.get("providerHttp").is_none());
        for word in ["private", "https:", ID, ".test"] {
            assert!(!report.to_string().contains(word));
        }
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn live_catalog_probe_uses_the_named_listing_without_returning_private_fields() {
    let dir = std::env::temp_dir().join(format!("omnira-catalog-probe-{}", std::process::id()));
    fs::create_dir(&dir).expect("exclusive fixture directory");
    let fixture = Fixture(dir);
    fs::write(fixture.0.join("guest.wasm"), module()).expect("import-free module");
    let run = |extra: &[&str]| {
        Command::new(env!("CARGO_BIN_EXE_omnira-source"))
            .current_dir(&fixture.0)
            .args([
                "probe",
                "guest.wasm",
                "--source",
                ID,
                "--catalog-origins",
                CATALOG,
            ])
            .args(extra)
            .output()
            .expect("CLI")
    };
    for flags in [
        vec!["--listing", "home"],
        vec!["--live", "--listing", "home", "--query", "private"],
        vec!["--live", "--listing", "home", "--page", "0"],
        vec!["--live", "--listing", "home", "--provider-origin", PROVIDER],
        vec!["--live", "--query", "private", "--media-origin", MEDIA],
        vec!["--live", "--listing", "home", "--caption", "1"],
        vec![
            "--live",
            "--listing",
            "home",
            "--part-key",
            "private-episode",
        ],
    ] {
        let output = run(&flags);
        assert!(!output.status.success() && output.stdout.is_empty());
        assert!(!String::from_utf8_lossy(&output.stderr).contains("private"));
    }
    for (flag, input, count) in [("--listing", "home", 1), ("--query", "private", 0)] {
        let output = run(&["--live", flag, input, "--page", "2"]);
        assert!(
            output.status.success(),
            "expected catalog report for {flag}"
        );
        let report: Value = serde_json::from_slice(&output.stdout).expect("JSON report");
        assert_eq!(report["stage"], "catalogReady");
        assert_eq!(report["catalogHttp"], json!([]), "fixture is offline");
        assert_eq!(report["items"], count);
        assert_eq!(report["page"], 2);
        assert_eq!(report["decoder"], "notRun");
        for word in ["private", "https:", ID, ".test"] {
            assert!(!report.to_string().contains(word));
        }
    }
}

#[test]
fn live_probe_requires_distinct_explicit_scopes_and_keeps_failed_selections_private() {
    let dir = std::env::temp_dir().join(format!("omnira-media-probe-{}", std::process::id()));
    fs::create_dir(&dir).expect("exclusive fixture directory");
    let fixture = Fixture(dir);
    fs::write(fixture.0.join("single.wasm"), replies(true))
        .expect("module without network imports");
    let run = |extra: &[&str]| {
        Command::new(env!("CARGO_BIN_EXE_omnira-source"))
            .current_dir(&fixture.0)
            .args([
                "probe",
                "single.wasm",
                "--source",
                ID,
                "--catalog-origins",
                CATALOG,
                "--work",
                "https://catalog.example.test/private-work",
            ])
            .args(extra)
            .output()
            .expect("isolated CLI")
    };
    for extra in [
        vec!["--provider-origin", PROVIDER],
        vec!["--live", "--provider-origin", "https://127.0.0.1"],
        vec![
            "--live",
            "--provider-origin",
            PROVIDER,
            "--modules",
            "private-plan.json",
        ],
        vec![
            "--live",
            "--provider-origin",
            PROVIDER,
            "--extractor-origins",
            PROVIDER,
        ],
        vec![
            "--live",
            "--provider-origin",
            "https://example.test/private",
        ],
        vec![
            "--live",
            "--provider-origin",
            PROVIDER,
            "--media-origin",
            "file:///example.test",
        ],
        vec!["--live", "--provider-origin", PROVIDER, "--episode", "1"],
        vec![
            "--live",
            "--provider-origin",
            PROVIDER,
            "--part-key",
            "private?token=secret",
        ],
        vec![
            "--live",
            "--provider-origin",
            PROVIDER,
            "--part-key",
            "private-episode",
            "--season",
            "1",
            "--episode",
            "1",
        ],
        vec!["--live", "--provider-origin", PROVIDER, "--caption", "1"],
        vec![
            "--live",
            "--provider-origin",
            PROVIDER,
            "--media-origin",
            MEDIA,
            "--caption",
            "0",
        ],
        vec![
            "--live",
            "--provider-origin",
            PROVIDER,
            "--redirect-origins",
            MEDIA,
        ],
        vec![
            "--live",
            "--provider-origin",
            PROVIDER,
            "--media-origin",
            MEDIA,
            "--redirect-origins",
            "file:///etc/passwd",
        ],
        vec![
            "--live",
            "--provider-origin",
            PROVIDER,
            "--media-origin",
            MEDIA,
            "--redirect-origins",
            MEDIA,
        ],
    ] {
        let output = run(&extra);
        assert!(!output.status.success() && output.stdout.is_empty());
        assert!(!String::from_utf8_lossy(&output.stderr).contains("private"));
    }
    // Even requesting a caption on a known media origin must go through
    // installation, catalog and resolver permissions before any lookup.
    let output = run(&[
        "--live",
        "--provider-origin",
        PROVIDER,
        "--media-origin",
        MEDIA,
        "--part-key",
        "private-episode",
        "--caption",
        "1",
    ]);
    let report: Value = serde_json::from_slice(&output.stdout).expect("redacted caption probe");
    assert!(!output.status.success());
    assert_eq!(report["stage"], "catalog");
    assert!(report.get("captionCues").is_none());
    assert!(!report.to_string().contains("private"));

    // An import-free guest has no catalog for this work. This operation
    // reaches the real installer but cannot make a network request.
    let output = run(&["--live", "--provider-origin", PROVIDER]);
    assert!(!output.status.success());
    let report: Value = serde_json::from_slice(&output.stdout).expect("bounded failure report");
    assert_eq!(report["decoder"], "notRun");
    assert_eq!(report["stage"], "catalog");
    let text = report.to_string();
    for word in ["private", "https:", ID, ".test", "Bearer"] {
        assert!(!text.contains(word));
    }
}

#[test]
fn packaged_types_are_compared_as_labels_and_checked_against_the_release() {
    let dir = std::env::temp_dir().join(format!("omnira-link-types-{}", std::process::id()));
    fs::create_dir(&dir).expect("exclusive fixture directory");
    let fixture = Fixture(dir);
    let run = |args: &[&str]| {
        Command::new(env!("CARGO_BIN_EXE_omnira-source"))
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
         "expect":{"kind":"content","next_cursor":NEXT,"work":{"key":SERVER,"parts":[{
             "segments":[{"tracks":[{"key":"high","label":"720p"}]}]
         }]}}},
        {"name":"noGrant","request":request,"expectError":"source.permission"},
        {"name":"repeatedCursor","request":continued,"grants":[MEDIA],
         "expectError":"source.invalid_response"},
        {"name":"partIsNotServer","request":with_part,"grants":[MEDIA],
         "expectError":"source.permission"}
    ]});
    let dir = std::env::temp_dir().join(format!("omnira-links-{}", std::process::id()));
    fs::create_dir(&dir).expect("exclusive fixture directory");
    let fixture = Fixture(dir);
    fs::write(fixture.0.join("links.wasm"), module()).expect("static module");
    fs::write(fixture.0.join("cases.json"), suite.to_string()).expect("offline cases");
    let output = Command::new(env!("CARGO_BIN_EXE_omnira-source"))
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
    assert_eq!(cases[1]["kind"], "content");
    assert_eq!(cases[2]["error"], "source.permission");
    assert_eq!(cases[3]["error"], "source.invalid_response");
    assert_eq!(cases[4]["error"], "source.permission");
    assert_eq!(cases[0]["playback"]["stage"], "playbackLinks");
    assert_eq!(cases[0]["playback"]["qualityCandidates"], 1);
    assert_eq!(cases[0]["playback"]["hlsHints"], 0);
    assert_eq!(cases[3]["playback"]["outcome"], "invalidResponse");
    for case in cases {
        assert_eq!(case["requests"], 0);
        assert_eq!(case["trace"], json!([]));
    }
}

impl Fixture {
    fn replay(&self, module: &str, cases: Value, trace: bool) -> std::process::Output {
        let suite = json!({"version":1,"source":ID,"cases":cases});
        fs::write(self.0.join("cases.json"), suite.to_string()).expect("cases");
        let mut cmd = Command::new(env!("CARGO_BIN_EXE_omnira-source"));
        cmd.current_dir(&self.0)
            .args(["test", module, "--cases", "cases.json"]);
        if trace {
            cmd.arg("--trace");
        }
        let out = cmd.output().expect("offline test");
        for data in [&out.stdout, &out.stderr] {
            let report = String::from_utf8_lossy(data);
            for private in [
                "filmtest",
                "links.v1.svc.",
                "manifest.json",
                "private-selection",
                "private title",
                "example.test",
                "private rendition",
                "private captions",
                "variant=synthetic",
                "secret.vtt",
                "master.m3u8",
                "movie.mp4",
                "Private Fixture Title",
            ] {
                assert!(!report.contains(private), "private playback field escaped");
            }
        }
        out
    }
}

#[test]
fn stream_service_replay_keeps_the_success_between_denied_selections() {
    const KEY: &str = "links.v1.svc.2.series.tt0000001.2.3";
    const VIDEO: &str = "https://stream.example.test";
    const WORDS: &str = "https://words.example.test";
    let dir = std::env::temp_dir().join(format!("omnira-service-replay-{}", std::process::id()));
    fs::create_dir(&dir).expect("exclusive fixture directory");
    let fixture = Fixture(dir);
    fs::write(
        fixture.0.join("guest.wasm"),
        with_content(Some(KEY), EXPORTS, None),
    )
    .expect("service");
    let request = json!({"op":"resolve","version":1,"role":"stream_provider",
        "work_key":KEY,"slot":2,"manifest":format!("{PROVIDER}/public/manifest.json")});
    let mut cases = json!([
        {"name":"wrongFirstOrigin","request":request,"grants":[VIDEO,PROVIDER,WORDS],
         "expectError":"source.permission"},
        {"name":"selected","request":request,"grants":[PROVIDER,VIDEO,WORDS],
         "expect":{"kind":"content","work":{"key":KEY,"parts":[{"segments":[{"tracks":[
            {"key":"stream"},{"key":"second"},{"key":"words","language":"en"}]}]}]}}},
        {"name":"noCaptionGrant","request":request,"grants":[PROVIDER,VIDEO],
         "expect":{"kind":"content","work":{"key":KEY,"parts":[{"segments":[{"tracks":[
            {"key":"stream"},{"key":"second"},{"key":"words","language":"en"}]}]}]}}}
    ]);
    let out = fixture.replay("guest.wasm", cases.clone(), true);
    assert!(out.status.success());
    let report: Value = serde_json::from_slice(&out.stdout).expect("trace");
    assert_eq!(report["passed"], 3);
    let results = &report["cases"];
    assert_eq!(results[0]["playback"]["outcome"], "permissionDenied");
    let selected = &results[1]["playback"];
    assert_eq!(selected["stage"], "stream_provider");
    assert_eq!(selected["qualityCandidates"], 2);
    assert_eq!(selected["hlsHints"], 1);
    assert_eq!(selected["captionCandidates"], 1);
    assert_eq!(results[2]["playback"]["captionCandidates"], 1);

    // An unexpected denial must fail the run without hiding the next choice.
    cases[0]["expectError"] = json!("source.stale");
    let partial = fixture.replay("guest.wasm", cases, true);
    assert!(!partial.status.success());
    let report: Value = serde_json::from_slice(&partial.stdout).expect("partial trace");
    assert_eq!(report["failed"], 1);
    assert_eq!(report["cases"][0]["failure"], "unexpectedError");
    assert_eq!(report["cases"][1]["playback"], *selected);
    assert_eq!(report["cases"][2]["passed"], true);
}

#[test]
fn provider_replay_binds_approval_and_returns_only_trace_counters() {
    let dir = std::env::temp_dir().join(format!("omnira-provider-replay-{}", std::process::id()));
    fs::create_dir(&dir).expect("exclusive fixture directory");
    let fixture = Fixture(dir);
    fs::write(fixture.0.join("guest.wasm"), replies(true)).expect("provider");
    fs::write(fixture.0.join("legacy.wasm"), module()).expect("links only");
    let run = |module: &str, cases: Value, trace: bool| fixture.replay(module, cases, trace);
    let approved = json!({
        "name":"approved","request":{"op":"resolve","version":1,"work_key":BUILTIN},
        "grants":[PROVIDER],"playbackProvider":"filmtest","playbackTitle":"private title",
        "expect":{"kind":"content","work":{"key":BUILTIN}}
    });
    let cases = json!([approved, {
        "name":"ordinary","request":approved["request"],"grants":[CATALOG],
        "expectError":"source.permission"
    }]);
    let plain = run("guest.wasm", cases.clone(), false);
    assert!(plain.status.success());
    let plain: Value = serde_json::from_slice(&plain.stdout).expect("summary");
    let traced = run("guest.wasm", cases, true);
    assert!(traced.status.success());
    let mut report: Value = serde_json::from_slice(&traced.stdout).expect("trace");
    let info = &report["cases"][0]["playback"];
    assert_eq!(info["stage"], "provider");
    assert_eq!(info["outcome"], "descriptors");
    assert_eq!(info["qualityCandidates"], 2);
    assert_eq!(info["hlsHints"], 1);
    assert_eq!(info["captionCandidates"], 1);
    assert_eq!(info["originsForReview"], 2);
    assert_eq!(report["cases"][1]["error"], "source.permission");
    for case in report["cases"].as_array_mut().expect("cases") {
        let object = case.as_object_mut().expect("case");
        object.remove("trace");
        object.remove("playback");
    }
    assert_eq!(plain, report);
    assert!(!run("legacy.wasm", json!([approved]), true).status.success());
    let mut session = approved.clone();
    session["name"] = json!("temporary");
    session["playbackContext"] = json!({"cookies":"temporary"});
    session["approveCookies"] = json!(true);
    let declined = json!({
        "name":"declined", "request":approved["request"], "grants":[PROVIDER],
        "playbackProvider":"filmtest","playbackContext":{"cookies":"temporary"},
        "approveCookies":false, "expectError":"source.permission"
    });
    let session_cases = run("guest.wasm", json!([session, declined]), true);
    assert!(
        session_cases.status.success(),
        "an opt-in playback jar must stay local to its own fixture"
    );
    let cases: Value = serde_json::from_slice(&session_cases.stdout).expect("session cases");
    assert_eq!(cases["cases"][0]["passed"], true);
    assert_eq!(cases["cases"][1]["error"], "source.permission");
    let mut untitled = approved.clone();
    untitled
        .as_object_mut()
        .expect("case")
        .remove("playbackTitle");
    assert!(run("guest.wasm", json!([untitled]), true).status.success());
    // A reviewed grant must not carry over to an unreviewed case in the
    // same suite, even if the case explicitly anticipates a denial.
    let unreviewed = json!({
        "name":"unreviewed","request":approved["request"],"grants":[PROVIDER],
        "expectError":"source.permission"
    });
    let denied = run("guest.wasm", json!([approved, unreviewed]), true);
    assert!(!denied.status.success() && denied.stdout.is_empty());
    for override_fields in [
        json!({"playbackProvider":"other"}),
        json!({"playbackContext":{"headers":"private"}}),
        json!({"playbackContext":{"referrer":"https://other.test"}}),
        json!({"playbackContext":{"cookies":"temporary"}}),
        json!({"approveCookies":true}),
        json!({"approveCookies":true,"playbackContext":{"cookies":"temporary"},
            "responses":[{"url":format!("{PROVIDER}/one"),"setCsrf":true,"body":"fixture"}]}),
        json!({"approveCookies":true,"playbackContext":{"cookies":"temporary"},
            "responses":[{"url":format!("{PROVIDER}/one"),"expectRequest":{"cookie":true},"body":"fixture"}]}),
        json!({"playbackTitle":"private title\n"}),
        json!({"playbackTitle":"https://other.example.test/title"}),
        json!({"grants":[]}),
        json!({"grants":[PROVIDER,CATALOG]}),
        // An anonymous provider may answer from another public origin, as
        // in the app. A temporary jar must stay on the reviewed origin.
        json!({"approveCookies":true,"playbackContext":{"cookies":"temporary"},
            "responses":[{"url":format!("{CATALOG}/private-selection"),"body":"private title"}]}),
        json!({"request":{"op":"resolve","version":1,"work_key":BUILTIN,"cursor":NEXT}}),
        json!({"request":{"op":"resolve","version":1,"work_key":BUILTIN,"role":"playback_index"}}),
        json!({"preferences":{}}),
        json!({"access":[]}),
    ] {
        let mut invalid = approved.clone();
        for (key, value) in override_fields.as_object().expect("fields") {
            invalid[key] = value.clone();
        }
        let output = run("guest.wasm", json!([invalid]), true);
        assert!(!output.status.success() && output.stdout.is_empty());
    }
}
