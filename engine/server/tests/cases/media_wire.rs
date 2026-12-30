//! Exercise the browser /rpc envelope in process, without fetching media.
use omnira_server::{ServerConfig, ServerState, rpc};
use serde_json::{Value, json};

const VIDEO_ORIGIN: &str = "https://fixture.example.test";

fn open_fixture_player(state: &ServerState) -> (String, Value) {
    use base64::Engine as _;
    use omnira_source_host::protocol::pack_ptr_len;

    // Same import-free ABI 1 reply table as wasm_sources/video/content.rs.
    // The normal Fixture Novel build has no video extension. This direct MP4
    // issues a real local capability without a decoder or upstream connection.
    const MODULE: &[u8] = b"\0asm\x01\0\0\0\
        \x01\x10\x03\x60\0\x01\x7f\x60\x01\x7f\x01\x7f\x60\x02\x7f\x7f\x01\x7e\
        \x03\x04\x03\0\x01\x02\x05\x04\x01\x01\x01\x01\
        \x07\x3c\x04\x06memory\x02\0\x12omnira_abi_version\0\0\
        \x0comnira_alloc\0\x01\x0bomnira_call\0\x02\
        \x0a\x1a\x03\x04\0\x41\x01\x0b\x05\0\x41\x80\x20\x0b\
        \x0d\0\x20\0\x2d\0\x07\x41\x03\x74\x29\x03\0\x0b\
        \x0b\x87\x20\x01\0\x41\0\x0b\x80\x20";
    let manifest = json!({
        "kind":"manifest",
        "manifest":{"id":"test.fixture.video","name":"Fixture","lang":"en","version":1,
            "base_urls":[VIDEO_ORIGIN]},
        "extensions":{"capabilities":[{"id":"source.content","version":1,"required":true}]}
    });
    let content = json!({
        "kind":"content","version":1,
        "work":{"key":"book/1","kind":"mixed","title":"Edition","parts":[{
            "key":"episode","kind":"episode","title":"First","segments":[{
                "key":"media","kind":"video","tracks":[{
                    "key":"main","kind":"video","label":"720p","seekable":true,
                    "url":format!("{VIDEO_ORIGIN}/main.mp4")
                }]
            }]
        }]}
    });
    let mut data = [0u8; 4096];
    let mut offset = 2048;
    for (op, reply) in [
        (b'm', manifest),
        (b'l', json!({"kind":"listings","listings":[]})),
        (b'c', content),
    ] {
        let bytes = serde_json::to_vec(&reply).expect("fixture reply");
        let end = offset + bytes.len();
        data[offset..end].copy_from_slice(&bytes);
        let slot = usize::from(op) * 8;
        let packed = pack_ptr_len(offset as i32, bytes.len() as i32);
        data[slot..slot + 8].copy_from_slice(&packed.to_le_bytes());
        offset = end;
    }
    let installed = rpc::dispatch(
        state,
        "wasm_install_from_bytes",
        &json!({
            "wasmBytes": super::BASE64.encode([MODULE, &data].concat()),
            "approvedOrigins":[VIDEO_ORIGIN],"coverOrigins":[]
        }),
    )
    .expect("install local fixture");
    let mut request = json!({
        "selection":{"sourceId":installed["id"],"expectedSha256":installed["sha256"],
            "expectedOrigins":[VIDEO_ORIGIN],"expectedCoverOrigins":[]},
        "bookUrl":format!("{VIDEO_ORIGIN}/book/1")
    });
    let episodes = rpc::dispatch(state, "wasm_source_videos", &request).expect("choices");
    let choice = &episodes[0]["choices"][0];
    request["choiceId"] = choice["id"].clone();
    request["approvedHost"] = choice["host"].clone();
    request["consent"] = json!(true);
    let ticket = rpc::dispatch(state, "wasm_source_play_video", &request)
        .expect("play fixture")
        .as_str()
        .expect("player ticket")
        .to_owned();
    (ticket, request["selection"].take())
}

#[test]
fn unsaved_history_reopens_the_exact_episode_and_cannot_cross_profiles() {
    let temp = tempfile::tempdir().expect("isolated profiles");
    let profile = || ServerConfig::new(temp.path().join("viewer"));
    let state = ServerState::new(profile()).expect("first session");
    let (ticket, selection) = open_fixture_player(&state);
    let list = |state: &ServerState| {
        rpc::dispatch(
            state,
            "wasm_media_visits",
            &json!({"search":"","limit":1,"latest":true}),
        )
        .expect("most recent media")
    };
    let mut sample = json!({
        "ticket":ticket,
        "position":{"revision":0,"positionMs":3000,"durationMs":8000},
        "ended":false,"incognito":true
    });
    assert!(rpc::dispatch(&state, "video_save_position", &sample).is_err());
    assert_eq!(list(&state)["items"], json!([]));
    sample["incognito"] = json!(false);
    rpc::dispatch(&state, "video_save_position", &sample).expect("first public progress");
    rpc::dispatch(&state, "close_video", &sample).expect("close");
    drop(state);

    let state = ServerState::new(profile()).expect("reopen viewer");
    let page = list(&state);
    let visit = &page["items"][0];
    assert_eq!(visit["title"], "Edition");
    assert_eq!(visit["progress"], 0.375);
    assert!(!page.to_string().contains(VIDEO_ORIGIN));
    let target = json!({
        "selection":selection, "token":visit["token"], "episodeKeys":["other","episode"]
    });
    let method = "wasm_media_visit_target";
    let selected = rpc::dispatch(&state, method, &target).expect("resolve a public media visit");
    assert_eq!(selected["bookUrl"], format!("{VIDEO_ORIGIN}/book/1"));
    assert_eq!(selected["episodeIndex"], 1);
    assert!(selected["savedId"].is_null());
    let other = ServerState::new(ServerConfig::new(temp.path().join("other"))).expect("other");
    assert!(rpc::dispatch(&other, method, &target).is_err());
    let read = json!({
        "selection":selection, "request":{
            "bookUrl":selected["bookUrl"],"bookTitle":"Edition","recording":false
        }
    });
    assert!(
        rpc::dispatch(&state, "wasm_illustrated_visit", &read)
            .expect("a private read creates no visit")
            .is_null()
    );
    let mut remove = json!({"token":visit["token"],"consent":false});
    let method_remove = "wasm_media_visit_remove";
    assert!(rpc::dispatch(&state, method_remove, &remove).is_err());
    assert_eq!(list(&state), page);
    remove["consent"] = json!(true);
    rpc::dispatch(&state, method_remove, &remove).expect("remove the reviewed visit");
    assert!(rpc::dispatch(&state, method, &target).is_err());
    assert_eq!(list(&state)["items"], json!([]));
}

#[test]
fn subtitle_search_requires_consent_and_a_provider_on_the_active_profile() {
    let temp = tempfile::tempdir().expect("profiles");
    let state = ServerState::new(ServerConfig::new(temp.path().join("owner"))).expect("owner");
    let other = ServerState::new(ServerConfig::new(temp.path().join("other"))).expect("other");
    let (ticket, _) = open_fixture_player(&state);
    let method = "video_discover_captions";
    let mut params = json!({"ticket":ticket,"operationId":"lookup","providerId":"provider.forged",
        "approvedOrigins":[VIDEO_ORIGIN],"consent":false});
    let fail = |code: &str| json!({"ok":false,"error":code});
    assert_eq!(
        rpc::envelope(&state, method, &params),
        fail("video.permission")
    );
    params["consent"] = json!(true);
    assert_eq!(
        rpc::envelope(&other, method, &params),
        fail("video.permission")
    );
    assert_eq!(
        rpc::envelope(&state, method, &params),
        fail("source.permission")
    );
    rpc::dispatch(&state, "close_video", &params).expect("close");
    assert_eq!(
        rpc::envelope(&state, method, &params),
        fail("video.expired")
    );
}

#[test]
fn redirect_review_is_scoped_to_the_server_profile_and_live_player() {
    let temp = tempfile::tempdir().expect("isolated profiles");
    let state = ServerState::new(ServerConfig::new(temp.path().join("owner"))).expect("owner");
    let other = ServerState::new(ServerConfig::new(temp.path().join("other"))).expect("other");
    let (ticket, _) = open_fixture_player(&state);
    let origin = "video_redirect_origin";
    let decision = "video_redirect_decision";
    let failed = |code: &str| json!({"ok":false,"error":code});
    let empty = json!({"ok":true,"result":null});
    let mut review = json!({
        "ticket":ticket,"origin":"https://cdn.example.test","approved":true,
        "dir":other.sources_dir(),"approvedOrigins":["https://cdn.example.test"]
    });

    // Neither a path nor a grant supplied by the client can nominate a host.
    assert_eq!(rpc::envelope(&state, origin, &review), empty);
    for approved in [true, false] {
        review["approved"] = json!(approved);
        assert_eq!(
            rpc::envelope(&state, decision, &review),
            failed("video.stale")
        );
    }
    assert_eq!(rpc::envelope(&state, origin, &review), empty);
    let installed = rpc::dispatch(&state, "wasm_list_sources", &json!({})).expect("grants");
    assert_eq!(installed[0]["approvedOrigins"], json!([VIDEO_ORIGIN]));
    assert_eq!(installed[0]["coverOrigins"], json!([]));

    review["dir"] = json!(state.sources_dir());
    review["approved"] = json!(true);
    for method in [origin, decision] {
        assert_eq!(
            rpc::envelope(&other, method, &review),
            failed("video.permission")
        );
        let mut forged = review.clone();
        forged["ticket"] = json!(format!("{ticket}x"));
        assert_eq!(
            rpc::envelope(&state, method, &forged),
            failed("video.expired")
        );
        for field in &["ticket", "origin", "approved"] {
            if method == origin && *field != "ticket" {
                continue;
            }
            let mut broken = review.clone();
            broken.as_object_mut().expect("params").remove(*field);
            assert_eq!(
                rpc::envelope(&state, method, &broken),
                failed(&format!("missing parameter '{field}'"))
            );
            broken[*field] = json!(1);
            assert_eq!(
                rpc::envelope(&state, method, &broken),
                failed(&format!("invalid parameter '{field}'"))
            );
        }
    }
    assert_eq!(
        rpc::envelope(&state, "close_video", &json!({"ticket":ticket})),
        empty
    );
    for method in [origin, decision] {
        assert_eq!(
            rpc::envelope(&state, method, &review),
            failed("video.expired")
        );
    }
}

#[test]
fn media_flat_and_nested_requests_share_permission_and_validation_gates() {
    let temp = tempfile::tempdir().expect("isolated profile");
    let state = ServerState::new(ServerConfig::new(temp.path())).expect("server state");
    let origin = "https://fixture.example.test";
    let book = "https://fixture.example.test/title/1";
    let selection = json!({
        "sourceId": "test.fixture.novel", "expectedSha256": "a".repeat(64),
        "expectedOrigins": [origin], "expectedCoverOrigins": []
    });
    let attachment = json!({
        "bookUrl": book, "id": "b".repeat(64), "approvedOrigins": [origin],
        "operationId": "import-1"
    });
    let reviewed = json!({"selection": selection, "consent": false});
    let mut finish = reviewed.clone();
    finish["receipt"] = json!("c".repeat(64));

    for (method, outer, request, permission) in [
        (
            "offline_media_save_caption",
            json!({"id": "d".repeat(64), "approved": false, "incognito": false}),
            json!({"ticket": "fixture", "index": 0, "language": "en",
                "revision": "e".repeat(64), "replace": null}),
            "video.permission",
        ),
        (
            "wasm_attachment_prepare_import",
            reviewed.clone(),
            attachment.clone(),
            "source.permission",
        ),
        (
            "wasm_attachment_finish_import",
            finish,
            attachment,
            "source.permission",
        ),
        (
            "wasm_video_resolve",
            reviewed,
            json!({"bookUrl": book, "choiceId": "b".repeat(64), "page": 0,
                "token": "c".repeat(64), "operationId": "resolve-1"}),
            "video.permission",
        ),
    ] {
        let call = |params: &Value| rpc::envelope(&state, method, params);
        let denied = json!({"ok": false, "error": permission});
        let fields = request.as_object().expect("reviewed fields");
        let mut flat = outer.clone();
        flat.as_object_mut().expect("outer").extend(fields.clone());
        let mut nested = outer.clone();
        nested["request"] = request.clone();
        assert_eq!(call(&flat), denied, "{method} flat");
        assert_eq!(call(&nested), denied, "{method} nested");

        // A malformed review must fail decoding before the permission check.
        // The flat parser can name the field, the typed parser names request.
        let invalid = |params: &Value, field: &str| {
            let reply = call(params);
            assert_eq!(reply["ok"], false, "{method} {field}");
            let error = reply["error"].as_str().expect("parameter error");
            let reason = error.split_once(':').map_or(error, |(head, _)| head);
            assert!(
                reason == "invalid parameter 'request'"
                    || reason == format!("invalid parameter '{field}'"),
                "{method} {field} returned {error}"
            );
        };
        for (field, value) in fields {
            // Even one flat key alongside a complete request is ambiguous.
            let mut mixed = nested.clone();
            mixed[field.as_str()] = value.clone();
            invalid(&mixed, field);

            let mut old = flat.clone();
            let mut current = nested.clone();
            let mut combined = flat.clone();
            old.as_object_mut().expect("params").remove(field);
            current["request"]
                .as_object_mut()
                .expect("review")
                .remove(field);
            if field == "replace" {
                assert_eq!(call(&old), denied, "flat omitted replace");
                assert_eq!(call(&current), denied, "nested omitted replace");
                old["replace"] = json!(0);
                current["request"]["replace"] = json!(0);
                assert_eq!(call(&old), denied, "flat replace index zero");
                assert_eq!(call(&current), denied, "nested replace index zero");
            } else {
                invalid(&old, field);
                invalid(&current, field);

                // Complete legacy fields must never supply a missing reviewed value.
                combined["request"] = current["request"].clone();
                invalid(&combined, field);
            }
            let bad = match field.as_str() {
                "approvedOrigins" => json!([origin, false]),
                "page" | "index" | "replace" => json!(-1),
                _ => json!(false),
            };
            old[field.as_str()] = bad.clone();
            invalid(&old, field);
            current["request"][field.as_str()] = bad;
            invalid(&current, field);

            combined["request"] = current["request"].take();
            invalid(&combined, field);
        }

        // Presence of request rules out falling back to valid legacy fields.
        for second in [Value::Null, json!(false), json!({}), json!([]), request] {
            let mut mixed = flat.clone();
            mixed["request"] = second;
            invalid(&mixed, "request");
        }
        for key in outer.as_object().expect("outer").keys() {
            let mut old = flat.clone();
            old.as_object_mut().expect("params").remove(key);
            let mut current = nested.clone();
            current.as_object_mut().expect("params").remove(key);
            let missing = json!({"ok": false, "error": format!("missing parameter '{key}'")});
            assert_eq!(call(&old), missing, "{method} flat");
            assert_eq!(call(&current), missing, "{method} nested");
        }
        nested["request"]["unexpected"] = json!(false);
        invalid(&nested, "request");
    }
}
