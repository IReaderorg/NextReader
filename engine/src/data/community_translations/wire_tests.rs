use super::*;

#[test]
fn worker_paths_preserve_ireader_edition_names_without_double_encoding() {
    let book = "0000-0123456789a";
    for (engine, file, encoded) in [
        (
            "google gemini",
            "12_5_google gemini",
            "12_5_google%20gemini",
        ),
        (
            "openai (chatgpt)",
            "unknown_openai chatgpt",
            "unknown_openai%20chatgpt",
        ),
        ("nextreader", "unknown_nextreader", "unknown_nextreader"),
        (
            "ollama (local llm)",
            "7_0_ollama local llm",
            "7_0_ollama%20local%20llm",
        ),
    ] {
        let key = format!("translations/{book}/fa/{file}_abcdef01.bin");
        assert_eq!(
            object_route(&key, book, "fa", engine).expect("build object route"),
            format!("object/translations/{book}/fa/{encoded}_abcdef01.bin")
        );
        let query = hash_route("-12", "fa", engine);
        let pairs = url::form_urlencoded::parse(
            query
                .strip_prefix("hash?")
                .expect("expected route prefix")
                .as_bytes(),
        )
        .collect::<Vec<_>>();
        assert_eq!(pairs.len(), 3);
        assert_eq!(pairs[2].0, "engineId");
        assert_eq!(pairs[2].1, engine);
    }
}

#[test]
fn a_metadata_row_cannot_select_another_object_or_route() {
    let key = "translations/book/fr/unknown_google gemini_0000abcd.bin";
    for other in [
        key.replace("book", "other"),
        key.replace("fr", "it"),
        key.replace("unknown", "a/b"),
        key.replace("unknown", ".."),
        key.replace("unknown", "%2e%2e"),
        key.replace("unknown", "a\\b"),
        key.replace("google gemini", "google%20gemini"),
        key.replace("gemini", "other"),
        key.replace("abcd", "xyz"),
        format!("{key}?test"),
        format!("{key}#frag"),
    ] {
        assert!(object_route(&other, "book", "fr", "google gemini").is_none());
    }
    for name in ["", " ", "name/other", "x%2Fy", "a?x", "../b", "a&b", "a\nb"] {
        assert!(engine_stem(name).is_none());
    }
}

#[test]
fn duplicated_identifiers_and_object_keys_are_ambiguous_before_filtering() {
    let row = |id: &str, key: &str| json!({"id":id, "r2_object_key":key});
    assert!(unique_rows(&[row("a", "one"), row("a", "two")], 200).is_err());
    assert!(unique_rows(&[row("a", "one"), row("b", "one")], 200).is_err());
    assert!(unique_rows(&[row("a", "one"), row("b", "two")], 200).is_ok());
    assert!(unique_rows(&[row("a", "one"), row("b", "two")], 1).is_err());
}

#[test]
fn foreground_publication_requires_exact_job_and_source() {
    let job = "ab".repeat(16);
    let mut chapter = CommunityChapter {
        endpoint: "https://worker.example".into(),
        revision: 3,
        mature: false,
        unclassified: false,
        title: "Test book".into(),
        chapter: "First".into(),
        author: "Test author".into(),
        identity: "after".into(),
        source_identity: "original".into(),
        saved_engine: "google gemini".into(),
        saved_job: job.clone(),
        saved: Some(TranslationRecord {
            book_id: 1,
            chapter_index: 0,
            title: "First".into(),
            source_lang: "en".into(),
            target_lang: "fr".into(),
            source_hash: source_hash("Good morning"),
            text: "Bonjour".into(),
            updated_at_ms: 2,
        }),
    };
    let mut request = CommunityTranslationRequest {
        approved: true,
        action: "shareSaved".into(),
        minimum_rating: 0.0,
        allow_mature: false,
        book_id: 1,
        chapter_index: 0,
        target_language: "fr".into(),
        contributor_name: "Translator".into(),
        endpoint: chapter.endpoint.clone(),
        revision: 3,
        identity: chapter.identity.clone(),
        preview_hash: "original".into(),
        id: job,
    };
    assert!(authorize_foreground(&chapter, &request).is_ok());
    request.preview_hash = "old".into();
    assert_eq!(
        authorize_foreground(&chapter, &request)
            .expect_err("reject invalid request to check saved translation attribution"),
        CHANGED
    );
    request.preview_hash = "original".into();
    request.id = "cd".repeat(16);
    assert_eq!(
        authorize_foreground(&chapter, &request)
            .expect_err("reject invalid request to check saved translation attribution"),
        CHANGED
    );
    request.id = chapter.saved_job.clone();
    request.target_language = "es".into();
    assert_eq!(
        authorize_foreground(&chapter, &request)
            .expect_err("reject invalid request to check saved translation attribution"),
        CHANGED
    );
    request.target_language = "fr".into();
    chapter.unclassified = true;
    assert_eq!(
        authorize_foreground(&chapter, &request)
            .expect_err("reject invalid request to check saved translation attribution"),
        DENIED
    );
    chapter.unclassified = false;
    chapter.mature = true;
    request.allow_mature = true;
    assert_eq!(
        authorize_foreground(&chapter, &request)
            .expect_err("reject invalid request to check saved translation attribution"),
        DENIED
    );
    chapter.mature = false;
    request.allow_mature = false;
    request.contributor_name.clear();
    assert_eq!(
        authorize_foreground(&chapter, &request)
            .expect_err("reject invalid request to check saved translation attribution"),
        DENIED
    );
}
