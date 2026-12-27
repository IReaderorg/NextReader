//! Exercise the browser /rpc envelope in process, without a listener or media.
use nextreader_server::{ServerConfig, ServerState, rpc};
use serde_json::{Value, json};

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
