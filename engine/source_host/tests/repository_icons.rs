use nextreader_source_host::repository::parse_repository_index;
use serde_json::{Value, json};

// The old packaged row has icon_url and no pins. Keep the existing identity,
// substitute a reserved HTTPS origin, and never load or register a guest.
fn packaged_row() -> Value {
    json!({
        "repo_version":1,
        "sources":[{
            "id":"org.nextreader.en.freewebnovel","name":"FreeWebNovel","version":1,"abi":1,
            "lang":"en","origins":["https://books.example.test"],
            "wasm_url":"https://repo.example.test/source.wasm","sha256":"a".repeat(64),
            "icon_url":"https://repo.example.test/icon.png"
        }]
    })
}

#[test]
fn invalid_optional_artwork_does_not_invalidate_the_source_or_expose_bad_links() {
    let packaged = packaged_row();
    let legacy = parse_repository_index(packaged.to_string().as_bytes(), false).expect("old row");
    assert_eq!(
        legacy.sources[0].icon_url.as_deref(),
        Some("https://repo.example.test/icon.png")
    );
    for bad in [
        json!("http://repo.example.test/icon"),
        json!("https://guest@repo.example.test/icon"),
        json!("https://repo.example.test/icon?session=private"),
        json!("https://127.0.0.1/icon"),
        json!("https://repo.example.test/ico\nn"),
        json!(true),
    ] {
        let mut raw = packaged.clone();
        raw["sources"][0]["icon_url"] = bad;
        let parsed =
            parse_repository_index(raw.to_string().as_bytes(), false).expect("optional icon");
        let row = &parsed.sources[0];
        assert_eq!(row.icon_url, None);
        assert_eq!(row.id, legacy.sources[0].id);
        assert_eq!(row.origins, legacy.sources[0].origins);
        assert!(row.cover_origins.is_empty());
    }
}

#[test]
fn metadata_pins_are_optional_and_restricted_to_the_exact_index_origin() {
    use nextreader_source_host::repository::parse_repository_with_icons;
    let review = |raw: &Value| {
        parse_repository_with_icons(
            raw.to_string().as_bytes(),
            "https://repo.example.test/index.json",
        )
        .expect("optional artwork")
    };
    let mut raw = packaged_row();
    let (legacy, icons) = review(&raw);
    let id = legacy.sources[0].id.as_str();
    assert_eq!(icons[id].sha256, None);
    assert_eq!(icons[id].size, None);
    raw["sources"][0]["icon_sha256"] = json!("b".repeat(64));
    raw["sources"][0]["icon_size"] = json!(30_512);
    let (_, pinned) = review(&raw);
    assert_eq!(pinned[id].size, Some(30_512));
    assert_eq!(pinned[id].sha256, Some("b".repeat(64)));
    for (field, bad) in [
        ("icon_url", json!("https://other.example.test/icon.png")),
        ("icon_url", json!("https://repo.example.test:8443/icon.png")),
        ("icon_sha256", json!("invalid")),
        ("icon_sha256", Value::Null),
        ("icon_size", json!(0)),
        ("icon_size", json!("30512")),
        ("icon_size", json!(131073)),
    ] {
        let mut malformed = raw.clone();
        malformed["sources"][0][field] = bad;
        let (index, icons) = review(&malformed);
        assert!(icons.is_empty());
        assert_eq!(index.sources[0].icon_url, None);
        assert_eq!(index.sources[0].sha256, legacy.sources[0].sha256);
    }
}
