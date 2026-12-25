//! End-to-end dispatch, including real local provider IO and installed WASM.
use super::{TestServer, install_fixture_source, rpc_err, rpc_ok, translation_book};
use serde_json::{Value, json};
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::time::{Duration, Instant};

fn wait(mut read: impl FnMut() -> Option<Value>) -> Value {
    let end = Instant::now() + Duration::from_secs(8);
    loop {
        if let Some(value) = read() {
            return value;
        }
        assert!(Instant::now() < end, "job did not finish");
        std::thread::sleep(Duration::from_millis(10));
    }
}

#[test]
fn webview_receipts_recheck_the_account_and_cannot_be_replayed_or_overridden() {
    let server = TestServer::start();
    let addr = server.addr();
    install_fixture_source(addr);
    let source = &rpc_ok(addr, "wasm_list_sources", json!({}))[0];
    let url = "https://fixture.example.test/verified";
    let args = json!({"sourceId":source["id"], "url":url});
    let begin = || rpc_ok(addr, "wasm_source_begin_webview", args.clone());
    let mut page = json!({"sourceId":source["id"],"url":url,"finalUrl":url,"body":"synthetic-private","cookies":[]});
    assert_eq!(
        rpc_err(addr, "wasm_source_cache_webview", page.clone()),
        "source.conflict"
    );
    let mut altered = args.clone();
    altered["dir"] = json!("foreign");
    assert_eq!(
        rpc_err(addr, "wasm_source_begin_webview", altered),
        "source.permission"
    );
    page["receipt"] = begin();
    assert_eq!(page["receipt"].as_str().expect("opaque receipt").len(), 32);
    rpc_ok(
        addr,
        "wasm_source_merge_cookies",
        json!({
            "sourceId":source["id"],
            "cookies":[{"domain":"fixture.example.test","name":"session","value":"current","path":"/","secure":true}]
        }),
    );
    assert_eq!(
        rpc_err(addr, "wasm_source_cache_webview_checked", page.clone()),
        "source.conflict"
    );
    page["receipt"] = begin();
    rpc_ok(addr, "wasm_source_cache_webview_checked", page.clone());
    assert_eq!(
        rpc_err(addr, "wasm_source_cache_webview_checked", page.clone()),
        "source.conflict"
    );
    page["receipt"] = begin();
    page["dir"] = json!("foreign");
    assert_eq!(
        rpc_err(addr, "wasm_source_cache_webview_checked", page),
        "source.permission"
    );
}

#[test]
fn web_source_filters_revalidate_selection_and_use_the_installed_guest() {
    let server = TestServer::start();
    let addr = server.addr();
    install_fixture_source(addr);
    let source = &rpc_ok(addr, "wasm_list_sources", json!({}))[0];
    let row = json!({"sourceId":source["id"],"expectedSha256":source["sha256"],
        "expectedOrigins":source["approvedOrigins"],"expectedCoverOrigins":source["coverOrigins"]});
    let schema = rpc_ok(addr, "wasm_source_filters", json!({"selection":row}));
    assert_eq!(
        schema,
        json!([{"id":"genre","label":"Genre","options":["All","Fantasy","Sci-Fi"]}])
    );
    let url = "https://fixture.example.test/popular?page=1";
    let receipt = rpc_ok(
        addr,
        "wasm_source_begin_webview",
        json!({"sourceId":source["id"],"url":url}),
    );
    rpc_ok(
        addr,
        "wasm_source_cache_webview_checked",
        json!({
            "sourceId":source["id"],"url":url,"finalUrl":url,"cookies":[],"receipt":receipt,
            "body":r#"<article class="book"><h2>Fixture</h2><a class="link" href="/book1"></a></article>"#
        }),
    );
    let mut args = json!({"selection":row,"listingId":"popular","query":null,"page":1,
        "filters":[{"id":"genre","value":"Fantasy"}]});
    let page = rpc_ok(addr, "wasm_source_filtered_books", args.clone());
    assert_eq!(page["books"][0]["title"], "Fixture");
    args["filters"][0]["value"] = json!("sensitive-example");
    assert_eq!(
        rpc_err(addr, "wasm_source_filtered_books", args.clone()),
        "source.invalid"
    );
    args["filters"][0]["value"] = json!("Fantasy");
    args["selection"]["expectedCoverOrigins"] = json!(["https://unapproved.example.test"]);
    assert_eq!(
        rpc_err(addr, "wasm_source_filtered_books", args),
        "source.conflict"
    );
    let mut changed = row;
    changed["directory"] = json!("sensitive-example");
    assert_eq!(
        rpc_err(addr, "wasm_source_filters", json!({"selection":changed})),
        "source.invalid"
    );
}

#[test]
fn web_comparison_pins_selected_installations_and_returns_only_compact_rows() {
    let server = TestServer::start();
    let addr = server.addr();
    install_fixture_source(addr);
    let source = &rpc_ok(addr, "wasm_list_sources", json!({}))[0];
    for (path, body) in [
        (
            "/search?q=Waves&page=1",
            r#"<article class="book"><h2>Waves</h2><a class="link" href="/book1"></a></article>"#,
        ),
        (
            "/book1",
            r#"<h1 class="title">Waves</h1><p class="summary">Private synopsis</p>"#,
        ),
        (
            "/book1/chapters?page=1",
            r#"<ul class="chapters"><li><a href="/private/chapter/1">One</a></li></ul>"#,
        ),
    ] {
        let url = format!("https://fixture.example.test{path}");
        let receipt = rpc_ok(
            addr,
            "wasm_source_begin_webview",
            json!({"sourceId":source["id"],"url":url}),
        );
        rpc_ok(
            addr,
            "wasm_source_cache_webview_checked",
            json!({"sourceId":source["id"],"url":url,"finalUrl":url,"body":body,"cookies":[],"receipt":receipt}),
        );
    }
    let bad = json!({"query":"Waves","sources":[{"id":"invalid/name","sha256":"0".repeat(64)}]});
    assert_eq!(
        rpc_err(addr, "wasm_compare_start", bad),
        "comparison.invalid"
    );
    let token = rpc_ok(
        addr,
        "wasm_compare_start",
        json!({
            "dir":"ignored","query":"Waves","currentSourceId":source["id"],
            "sources":[{"id":source["id"],"sha256":source["sha256"]},{"id":"missing.fixture","sha256":"f".repeat(64)}]
        }),
    );
    let params = json!({"token":token});
    assert_eq!(
        rpc_err(
            addr,
            "wasm_compare_poll",
            json!({"token":token,"challengeId":"forged","verified":true})
        ),
        "comparison.stale"
    );
    let result = wait(|| {
        let state = rpc_ok(addr, "wasm_compare_poll", params.clone());
        assert!(state["challenge"].is_null());
        (state["finished"] == true).then_some(state)
    });
    assert_eq!(result["done"], 2);
    assert_eq!(result["unavailable"], json!(["missing.fixture"]));
    assert_eq!(result["entries"][0]["isCurrentSource"], true);
    assert_eq!(result["entries"][0]["title"], "Waves");
    assert_eq!(result["entries"][0]["latestChapter"], "One");
    assert_eq!(result["entries"][0]["chapterCount"], 1);
    assert!(!result.to_string().contains("/private"));
    assert!(!result.to_string().contains("Private synopsis"));
    rpc_ok(addr, "wasm_compare_cancel", params.clone());
    assert_eq!(
        rpc_err(addr, "wasm_compare_poll", params),
        "comparison.stale"
    );
}

#[test]
fn web_translation_consent_cancellation_and_durable_foreground_result() {
    let server = TestServer::start();
    let addr = server.addr();
    let book = translation_book(addr);
    let provider = TcpListener::bind("127.0.0.1:0").expect("private provider");
    provider.set_nonblocking(true).expect("nonblocking");
    let endpoint = format!("http://{}", provider.local_addr().expect("address"));
    let settings = rpc_ok(
        addr,
        "reading_server_set",
        json!({
            "revision":0,"server":{"endpoint":endpoint,"provider":"libreTranslate","model":"","source":"auto","target":"fr","prompt":""}
        }),
    );
    let mut request = json!({"bookId":book,"chapterIndices":[0],"text":"The last ferry.","approved":false,"apiKey":"","useGlossary":false,"revision":settings["revision"]});
    let submit = |request: &Value| json!({"db":"ignored","request":request});
    assert_eq!(
        rpc_err(addr, "translation_start", submit(&request)),
        "translation.rejected"
    );
    assert!(provider.accept().is_err());
    let mut unsafe_request = request.clone();
    unsafe_request["approved"] = json!("test-credential");
    assert_eq!(
        rpc_err(addr, "translation_start", submit(&unsafe_request)),
        "translation.rejected"
    );
    request["approved"] = json!(true);
    let mut with_key = request.clone();
    with_key["apiKey"] = json!("test-credential");
    for method in [
        "translation_start",
        "translation_start_exclusive",
        "translation_enqueue_next",
    ] {
        let mut payload = submit(&with_key);
        payload["replaceExisting"] = json!(false);
        payload["foregroundJob"] = json!("job");
        payload["identity"] = json!("identity");
        assert_eq!(rpc_err(addr, method, payload), "translation.rejected");
    }
    assert_eq!(
        rpc_err(
            addr,
            "translation_control",
            json!({"action":"retry","id":"job","apiKey":"test-credential"})
        ),
        "translation.rejected"
    );
    assert_eq!(
        rpc_ok(
            addr,
            "translation_review_next",
            json!({"bookId":book,"chapterIndex":0,"revision":settings["revision"]})
        ),
        Value::Null
    );
    assert!(provider.accept().is_err());
    rpc_ok(addr, "translation_control", json!({"action":"pause"}));
    let mut queued = request.clone();
    queued["text"] = Value::Null;
    let first = rpc_ok(addr, "translation_start", submit(&queued));
    let id = &first["submitted"][0];
    assert!(id.is_string());
    let cancelled = rpc_ok(
        addr,
        "translation_control",
        json!({"id":id,"action":"cancel"}),
    );
    assert_eq!(cancelled["tasks"][0]["status"], "cancelled");
    assert_eq!(
        rpc_err(addr, "translation_result", json!({"id":id})),
        "translation.cancelled"
    );
    rpc_ok(
        addr,
        "translation_control",
        json!({"id":id,"action":"dismiss"}),
    );

    rpc_ok(addr, "translation_control", json!({"action":"resume"}));
    assert!(provider.accept().is_err());
    let next = rpc_ok(addr, "translation_start", submit(&request));
    let id = &next["submitted"][0];
    let receive = || {
        let deadline = Instant::now() + Duration::from_secs(6);
        loop {
            let mut client = super::accept_provider(&provider, deadline);
            let mut reader = BufReader::new(&mut client);
            let mut line = String::new();
            if reader.read_line(&mut line).unwrap_or_default() == 0 {
                continue;
            }
            assert!(line.starts_with("POST /translate "));
            let mut len = 0;
            loop {
                line.clear();
                reader.read_line(&mut line).expect("header");
                if line.trim().is_empty() {
                    break;
                }
                if let Some(v) = line.to_ascii_lowercase().strip_prefix("content-length: ") {
                    len = v.trim().parse::<usize>().expect("length");
                }
            }
            assert!(len > 0 && len < 4096);
            let mut body = vec![0; len];
            reader.read_exact(&mut body).expect("body");
            assert!(String::from_utf8_lossy(&body).contains("The last ferry."));
            break client;
        }
    };
    {
        let mut client = receive();
        let reply = r#"{"translatedText":["Le dernier ferry."]}"#;
        write!(
            client,
            "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: {}\r\n\r\n{reply}",
            reply.len()
        )
        .expect("provider");
    }
    let result = wait(|| {
        let state = rpc_ok(addr, "translation_state", json!({}));
        assert!(!state.to_string().contains("test-credential"));
        assert!(!state.to_string().contains("ferry"));
        let task = &state["tasks"][0];
        assert_ne!(task["status"], "failed", "{task}");
        (task["status"] == "completed").then_some(state)
    });
    assert_eq!(result["tasks"][0]["saved"], true);
    let translated = rpc_ok(addr, "translation_result", json!({"id":id}));
    assert_eq!(translated, "Le dernier ferry.");
    let bilingual = rpc_ok(
        addr,
        "translation_bilingual",
        json!({"original":"The last ferry.","translated":translated}),
    );
    assert_eq!(bilingual, "The last ferry.\n\nLe dernier ferry.");
    assert_eq!(
        rpc_ok(
            addr,
            "translation_bilingual_columns",
            json!({"original":"🌊 Sea","translated":"Mer.\nBleu."})
        ),
        json!([0, 6, 0, 4, 0, 0, 5, 10])
    );
    rpc_ok(
        addr,
        "translation_control",
        json!({"id":id,"action":"dismiss"}),
    );
    assert_eq!(
        rpc_ok(addr, "translation_list", json!({}))[0]["bookId"],
        book
    );

    // Keep an active replacement from publishing over an edit made at
    // the same millisecond through another client of the HTTP API.
    let key = json!({"bookId":book,"chapterIndex":0,"matching":true});
    let mut current = rpc_ok(addr, "translation_get", key.clone());
    let replacement = rpc_ok(addr, "translation_start", submit(&queued));
    let id = &replacement["submitted"][0];
    let mut client = receive();
    current["text"] = json!("La modification.");
    rpc_ok(
        addr,
        "translation_save",
        json!({"entry":current,"original":"The last ferry."}),
    );
    let reply = r#"{"translatedText":["La réponse tardive."]}"#;
    write!(
        client,
        "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: {}\r\n\r\n{reply}",
        reply.len()
    )
    .expect("late result");
    drop(client);
    let task = wait(|| {
        let state = rpc_ok(addr, "translation_state", json!({}));
        let task = &state["tasks"][0];
        (task["status"] == "failed" || task["status"] == "completed").then(|| task.clone())
    });
    assert_eq!(task["issue"], "stale");
    assert_eq!(rpc_ok(addr, "translation_get", key), current);
    assert_eq!(
        rpc_err(
            addr,
            "translation_control",
            json!({"id":id,"action":"retry"})
        ),
        "translation.stale"
    );
    assert!(provider.accept().is_err());
}
