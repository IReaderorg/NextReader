use super::*;
use serde_json::json;

#[test]
fn endpoints_are_derived_only_from_canonical_translation_destinations() {
    for (provider, origin, path, key) in [
        ("openAi", "https://api.openai.com", "/v1/models", "sample"),
        ("openRouter", "https://openrouter.ai", "/api/v1/models", ""),
        ("nvidia", "https://integrate.api.nvidia.com", "/v1/models", ""),
        ("claude", "https://api.anthropic.com", "/v1/models?limit=1000", "sample"),
        ("deepSeek", "https://api.deepseek.com", "/v1/models", "sample"),
        ("ollama", "http://127.0.0.1:11434", "/api/tags", ""),
        ("openAiCompatible", "https://fixture.example", "/v1/models", "sample"),
    ] {
        assert_eq!(destination(provider, origin, key).unwrap(), format!("{origin}{path}"));
    }
    let gemini = "https://generativelanguage.googleapis.com/v1beta/models/gemini-test:generateContent";
    assert_eq!(destination("gemini", gemini, "sample").unwrap(),
        "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000");
    for endpoint in [
        "https://api.openai.com.example", "https://api.openai.com/v1/models",
        "https://reader@api.openai.com", "https://api.openai.com?leak=1",
    ] {
        assert_eq!(destination("openAi", endpoint, "sample"), Err(Issue::Rejected));
    }
    for endpoint in ["http://127.1", "https://fixture.example/a/../", "http://192.168.1.1"] {
        assert!(destination("openAiCompatible", endpoint, "").is_err());
    }
    assert_eq!(destination("ollama", "http://127.0.0.1:11434", "sample"), Err(Issue::Credentials));
    assert_eq!(destination("gemini", gemini, ""), Err(Issue::Credentials));
    assert_eq!(destination("openAiCompatible", "https://fixture.example", "bad\r\nkey"), Err(Issue::Credentials));
}

#[test]
fn gemini_only_offers_generation_and_preserves_canonical_ids() {
    let body = json!({"models":[
        {"name":"models/gemini-test","displayName":"Example","supportedGenerationMethods":["generateContent"]},
        {"name":"models/gemini-embeddings","supportedGenerationMethods":["embedContent"]},
        {"name":"models/other","supportedGenerationMethods":["generateContent"]},
        {"name":"models/gemini-../unsafe","supportedGenerationMethods":["generateContent"]}
    ]});
    let rows = decode("gemini", body.to_string().as_bytes(), "sample").unwrap();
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
    let rows = decode("openRouter", body.to_string().as_bytes(), "sample").unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].id, "org/model:free");
    assert_eq!(rows[0].name, "Real name");
    let local = decode("ollama", br#"{"models":[{"name":"local:8b"}]}"#, "").unwrap();
    assert_eq!(local[0].id, "local:8b");
    let many = json!({"data":vec![json!({"id":"example"}); MAX_MODELS + 1]});
    assert!(matches!(decode("openAi", many.to_string().as_bytes(), ""), Err(Issue::TooLarge)));
    assert!(matches!(decode("ollama", b"{}", ""), Err(Issue::BadResponse)));
    assert!(matches!(decode("nvidia", br#"{"data":[]}"#, ""), Err(Issue::Empty)));
}
