use super::*;
use serde_json::json;

#[test]
fn endpoints_are_derived_only_from_canonical_translation_destinations() {
    for (provider, origin, path, key) in [
        ("openAi", "https://api.openai.com", "/v1/models", "sample"),
        ("openRouter", "https://openrouter.ai", "/api/v1/models", ""),
        (
            "nvidia",
            "https://integrate.api.nvidia.com",
            "/v1/models",
            "",
        ),
        (
            "claude",
            "https://api.anthropic.com",
            "/v1/models?limit=1000",
            "sample",
        ),
        (
            "deepSeek",
            "https://api.deepseek.com",
            "/v1/models",
            "sample",
        ),
        ("ollama", "http://127.0.0.1:11434", "/api/tags", ""),
        (
            "openAiCompatible",
            "https://fixture.example",
            "/v1/models",
            "sample",
        ),
    ] {
        assert_eq!(
            destination(provider, origin, key).expect("resolve destination"),
            format!("{origin}{path}")
        );
    }
    for (provider, input, expected, key) in [
        (
            "openAiCompatible",
            "https://fixture.example/v1",
            "https://fixture.example/v1/models",
            "sample",
        ),
        (
            "openAiCompatible",
            "https://fixture.example/api/v1/",
            "https://fixture.example/api/v1/models",
            "sample",
        ),
        (
            "openAiCompatible",
            "https://api.groq.com/openai/v1/chat/completions",
            "https://api.groq.com/openai/v1/models",
            "sample",
        ),
        (
            "openAiCompatible",
            "http://localhost:8080/v1",
            "http://localhost:8080/v1/models",
            "",
        ),
        (
            "ollama",
            "http://localhost:11434",
            "http://localhost:11434/api/tags",
            "",
        ),
    ] {
        assert_eq!(destination(provider, input, key).expect(input), expected);
    }
    let gemini =
        "https://generativelanguage.googleapis.com/v1beta/models/gemini-test:generateContent";
    assert_eq!(
        destination("gemini", gemini, "sample").expect("resolve destination"),
        "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000"
    );
    for endpoint in [
        "https://api.openai.com.example",
        "https://api.openai.com/v1/models",
        "https://reader@api.openai.com",
        "https://api.openai.com?leak=1",
    ] {
        assert_eq!(
            destination("openAi", endpoint, "sample"),
            Err(Issue::Rejected)
        );
    }
    for endpoint in ["file:///etc/passwd", "https://fixture.example/a/../"] {
        assert!(destination("openAiCompatible", endpoint, "").is_err());
    }
    assert_eq!(
        destination("openAiCompatible", "http://192.168.1.1", "").expect("lan endpoint"),
        "http://192.168.1.1/v1/models"
    );
    assert_eq!(
        destination("ollama", "http://127.0.0.1:11434", "sample"),
        Err(Issue::Credentials)
    );
    assert_eq!(destination("gemini", gemini, ""), Err(Issue::Credentials));
    assert_eq!(
        destination("openAiCompatible", "https://fixture.example", "bad\r\nkey"),
        Err(Issue::Credentials)
    );
}

#[test]
fn gemini_only_offers_generation_and_preserves_canonical_ids() {
    let body = json!({"models":[
        {"name":"models/gemini-test","displayName":"Example","supportedGenerationMethods":["generateContent"]},
        {"name":"models/gemini-embeddings","supportedGenerationMethods":["embedContent"]},
        {"name":"models/other","supportedGenerationMethods":["generateContent"]},
        {"name":"models/gemini-../unsafe","supportedGenerationMethods":["generateContent"]}
    ]});
    let rows = decode("gemini", body.to_string().as_bytes(), "sample").expect("decode fixture");
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].id, "gemini-test");
    assert_eq!(rows[0].name, "Example");
}

#[test]
fn catalogs_are_bounded_and_do_not_return_reflected_keys_or_unsafe_names() {
    let body = json!({"data":[
        {"id":"org/model:free","name":"Real name"}, {"id":"org/model:free"},
        {"id":"sample"}, {"id":"unexpected","name":"Bearer sample"},
        {"id":"unsafe\nname"}, {"id":"image","architecture":{"output_modalities":["image"]}}
    ]});
    let rows = decode("openRouter", body.to_string().as_bytes(), "sample").expect("decode fixture");
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].id, "org/model:free");
    assert_eq!(rows[0].name, "Real name");
    let local =
        decode("ollama", br#"{"models":[{"name":"local:8b"}]}"#, "").expect("decode fixture");
    assert_eq!(local[0].id, "local:8b");
    let many = json!({"data":vec![json!({"id":"example"}); MAX_MODELS + 1]});
    assert!(matches!(
        decode("openAi", many.to_string().as_bytes(), ""),
        Err(Issue::TooLarge)
    ));
    assert!(matches!(
        decode("ollama", b"{}", ""),
        Err(Issue::BadResponse)
    ));
    assert!(matches!(
        decode("nvidia", br#"{"data":[]}"#, ""),
        Err(Issue::Empty)
    ));
    for payload in [
        br#"{"models":[{"id":"gpt-6-luna-free","display_name":"Luna Free"}]}"#.as_slice(),
        br#"[{"id":"gpt-6-luna-free","name":"Luna Free"}]"#.as_slice(),
        br#"["gpt-6-luna-free"]"#.as_slice(),
    ] {
        let compat = decode("openAiCompatible", payload, "sample").expect("compat catalog");
        assert_eq!(compat.len(), 1);
        assert_eq!(compat[0].id, "gpt-6-luna-free");
    }
}

#[test]
fn google_images_have_a_single_approved_key_only_catalog_lookup() {
    use crate::data::{
        art_generation::available_models,
        service_fixture::{json as reply, provider},
    };
    use crate::domain::art_generation::{GOOGLE, POLLINATIONS, supports};

    let key = "test-header-only";
    for (secret, approved) in [(key, false), ("", true), ("bad\r\nheader", true)] {
        assert!(matches!(
            available_models(secret.into(), approved),
            Err(error) if error == "art.invalid"
        ));
    }

    let mut entries = vec![
        ("imagen-4.0-fast-generate-001", "Fast", "predict"),
        ("gemini-3-future-image", "First", "generateContent"),
        ("gemini-3-future-image", "Duplicate", "generateContent"),
        ("gemini-2.5-flash-image", "Old label", "generateContent"),
        ("imagen-4.0-ultra-generate-001", "Ultra", "predict"),
        ("nano-banana-pro-preview", "Nano", "generateContent"),
        ("gemini-text-only", "Nano Banana", "generateContent"),
        ("gemini-other-image", "Wrong method", "predict"),
        ("imagen-4.0-generate-001", "Wrong method", "generateContent"),
        ("imagen-3.0-upscale-001", "Upscaler", "predict"),
        (
            "gemini-image-test-header-only",
            "Reflected ID",
            "generateContent",
        ),
        ("gemini-image-future", key, "generateContent"),
        ("gemini-evil:action-image", "Unsafe", "generateContent"),
        ("gemini-evil/image", "Unsafe path", "generateContent"),
    ]
    .into_iter()
    .map(|(id, name, method)| {
        json!({
            "name":format!("models/{id}"),"displayName":name,
            "supportedGenerationMethods":[method],
        })
    })
    .collect::<Vec<_>>();
    for i in 0..80 {
        entries.push(json!({
            "name":format!("models/imagen-3.0-generate-{i}"),
            "supportedGenerationMethods":["predict"],
        }));
    }
    let body = json!({"models":entries}).to_string();
    let (result, requests) = provider(
        "https://generativelanguage.googleapis.com",
        vec![reply(&body)],
        || available_models(key.into(), true),
    );
    let request = &requests[0];
    assert!(
        request
            .line
            .starts_with("GET /v1beta/models?pageSize=1000 ")
    );
    assert!(!request.line.contains(key));
    assert_eq!(request.headers["x-goog-api-key"], key);
    assert!(!request.headers.contains_key("authorization"));
    assert!(request.bytes.is_empty());
    let rows = result.expect("image choices");
    assert_eq!(rows.len(), 64);
    assert_eq!(rows[0].label, "Nano Banana");
    assert_eq!(rows[1].label, "Nano Banana Pro");
    assert_eq!(rows[2].label, "First");
    assert_eq!(rows[3].label, "Imagen 4 Ultra");
    assert_eq!(rows[4].label, "Imagen 4 Fast");
    assert_eq!(rows[5].id, "imagen-3.0-generate-0");
    assert!(rows.iter().all(|model| {
        model.discoverable
            && model.requires_key
            && model.address == GOOGLE
            && supports(GOOGLE, &model.id)
            && !supports(POLLINATIONS, &model.id)
            && !model.id.contains(key)
            && !model.label.contains(key)
    }));
    assert!(
        rows.iter()
            .skip(5)
            .all(|row| row.id.starts_with("imagen-3.0-generate-"))
    );
}

#[test]
fn test_connection_classifies_http_statuses_and_uses_minimal_ping_urls() {
    assert_eq!(
        ping_destination(
            "gemini",
            "https://generativelanguage.googleapis.com",
            "sample"
        )
        .expect("gemini ping"),
        "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1"
    );
    assert_eq!(
        ping_destination("claude", "https://api.anthropic.com", "sample").expect("claude ping"),
        "https://api.anthropic.com/v1/models?limit=1"
    );
    assert_eq!(
        ping_destination("openAiCompatible", "https://proxy.example/api/v1", "sample")
            .expect("compat ping"),
        "https://proxy.example/api/v1/models"
    );
    // When a model is selected, Test connection probes the real completion endpoint.
    match build_ping_plan(
        "openAiCompatible",
        "https://proxy.example/v1/chat/completions",
        "sample-key",
        Some("gpt-6-luna-free"),
    )
    .expect("completion ping")
    {
        PingPlan::Completion { url, body } => {
            assert_eq!(url, "https://proxy.example/v1/chat/completions");
            let parsed: Value = serde_json::from_slice(&body).expect("json body");
            assert_eq!(parsed["model"], "gpt-6-luna-free");
            assert_eq!(parsed["max_tokens"], 1);
        }
        PingPlan::Get(_) => panic!("expected completion probe when model is provided"),
    }
    assert_eq!(
        build_ping_plan(
            "openAiCompatible",
            "https://proxy.example/v1/chat/completions",
            "sample-key",
            None,
        )
        .expect("models fallback"),
        PingPlan::Get("https://proxy.example/v1/models".into())
    );

    let ok = classify_probe(Ok((200, Vec::new())), 42, "sample-key");
    assert_eq!(
        ok,
        TranslationConnectionStatus {
            ok: true,
            status_code: Some(200),
            latency_ms: 42,
            issue: None,
            detail: None,
        }
    );
    for status in [401, 403] {
        let body = br#"{"error":{"message":"A valid API key is required."}}"#.to_vec();
        let auth = classify_probe(Ok((status, body)), 15, "sample-key");
        assert!(!auth.ok);
        assert_eq!(auth.status_code, Some(status));
        assert_eq!(auth.issue, Some(Issue::Credentials));
        assert_eq!(auth.detail.as_deref(), Some("A valid API key is required."));
    }
    let not_found = classify_probe(Ok((404, Vec::new())), 18, "sample-key");
    assert!(!not_found.ok);
    assert_eq!(not_found.status_code, Some(404));
    assert_eq!(not_found.issue, Some(Issue::Rejected));

    let limited = classify_probe(Ok((429, Vec::new())), 21, "sample-key");
    assert!(!limited.ok);
    assert_eq!(limited.status_code, Some(429));
    assert_eq!(limited.issue, Some(Issue::Busy));

    let server_err = classify_probe(Ok((503, Vec::new())), 30, "sample-key");
    assert!(!server_err.ok);
    assert_eq!(server_err.status_code, Some(503));
    assert_eq!(server_err.issue, Some(Issue::Unavailable));

    let timeout = classify_probe(Err(Issue::Timeout), 12_000, "sample-key");
    assert!(!timeout.ok);
    assert_eq!(timeout.status_code, None);
    assert_eq!(timeout.issue, Some(Issue::Timeout));
}
