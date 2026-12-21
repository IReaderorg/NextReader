use super::*;

#[test]
fn worker_paths_preserve_ireader_edition_names_without_double_encoding() {
    let book = "0000-0123456789a";
    for (engine, file, encoded) in [
        ("google gemini", "12_5_google gemini", "12_5_google%20gemini"),
        ("openai (chatgpt)", "unknown_openai chatgpt", "unknown_openai%20chatgpt"),
        ("nextreader", "unknown_nextreader", "unknown_nextreader"),
        ("ollama (local llm)", "7_0_ollama local llm", "7_0_ollama%20local%20llm"),
    ] {
        let key = format!("translations/{book}/fa/{file}_abcdef01.bin");
        assert_eq!(object_route(&key, book, "fa", engine).unwrap(),
            format!("object/translations/{book}/fa/{encoded}_abcdef01.bin"));
        let query = hash_route("-12", "fa", engine);
        let pairs = url::form_urlencoded::parse(query.strip_prefix("hash?").unwrap().as_bytes())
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
        key.replace("book", "other"), key.replace("fr", "it"),
        key.replace("unknown", "a/b"), key.replace("unknown", ".."),
        key.replace("unknown", "%2e%2e"), key.replace("unknown", "a\\b"),
        key.replace("google gemini", "google%20gemini"), key.replace("gemini", "other"),
        key.replace("abcd", "xyz"), format!("{key}?test"), format!("{key}#frag"),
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
    assert!(unique_rows(&[row("a","one"), row("a","two")], 200).is_err());
    assert!(unique_rows(&[row("a","one"), row("b","one")], 200).is_err());
    assert!(unique_rows(&[row("a","one"), row("b","two")], 200).is_ok());
    assert!(unique_rows(&[row("a","one"), row("b","two")], 1).is_err());
}
