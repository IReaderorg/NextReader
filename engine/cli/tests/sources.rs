#[path = "sources/plugins.rs"]
mod plugins;
mod source_fixture;
use source_fixture::*;
use std::fs;

#[test]
#[ignore = "requires existing Fixture Novel compiled with --features extensions"]
fn offline_inspection_reports_declared_extensions_without_a_session() {
    let tmp = tempfile::tempdir().expect("temp");
    let root = tmp.path().join("uninitialized");
    let file = std::env::var("NEXTREADER_TEST_EXTENDED_FIXTURE").expect("compiled opt-in fixture");
    let info = run(&root, &["source", "inspect", &file], 0);
    assert_eq!(info["id"], ID);
    assert_eq!(info["media"]["version"], 1);
    assert_eq!(
        info["media"]["kinds"],
        serde_json::json!(["novel", "manga", "manhua", "movie", "serial"])
    );
    assert_eq!(
        info["pageActions"],
        serde_json::json!(["book_details", "chapters"])
    );
    assert!(!info.to_string().contains(".mp4"));
    assert!(!root.exists());
}

#[test]
fn offline_inspection_and_preview_do_not_initialize_a_profile_or_expand_permissions() {
    let tmp = tempfile::tempdir().expect("temp");
    let root = tmp.path().join("uninitialized");
    let info = run(&root, &["source", "inspect", FILE], 0);
    assert_eq!(info["id"], ID);
    assert!(info.get("media").is_none());
    assert!(info.get("pageActions").is_none());
    assert_eq!(info["origins"], serde_json::json!([ORIGIN]));
    let dry = run(
        &root,
        &[
            "source",
            "install",
            FILE,
            "--approve-origin",
            ORIGIN,
            "--dry-run",
        ],
        0,
    );
    assert_eq!(dry["dryRun"], true);
    let replaced = run(
        &root,
        &[
            "source",
            "install",
            FILE,
            "--approve-origin",
            ORIGIN,
            "--expect-sha256",
            &"0".repeat(64),
            "--yes",
            "--consent",
        ],
        5,
    );
    assert_eq!(replaced["code"], "conflict");
    for origin in [
        "https://other.invalid",
        "http://localhost",
        "https://sensitive-example@test.invalid",
    ] {
        let result = run(
            &root,
            &[
                "source",
                "install",
                FILE,
                "--approve-origin",
                origin,
                "--yes",
                "--consent",
            ],
            4,
        );
        assert_eq!(result["code"], "permission");
    }
    run(&root, &["source", "install", FILE, "--consent", "--yes"], 4);
    run(
        &root,
        &[
            "source",
            "install",
            FILE,
            "--approve-origin",
            ORIGIN,
            "--yes",
        ],
        4,
    );
    run(
        &root,
        &[
            "source",
            "install",
            FILE,
            "--approve-origin",
            ORIGIN,
            "--consent",
        ],
        4,
    );
    assert!(!root.exists());

    let file = tmp.path().join("sensitive-example.wasm");
    fs::write(&file, b"sensitive-example").expect("invalid");
    let path = file.to_str().expect("path");
    run(&root, &["source", "inspect", path], 2);
    fs::File::create(&file)
        .expect("size")
        .set_len(8 * 1024 * 1024 + 1)
        .expect("oversized");
    assert_eq!(run(&root, &["source", "inspect", path], 2)["code"], "limit");
    assert!(!root.exists());
}

#[test]
fn registry_permissions_and_adult_visibility_are_rechecked_before_use() {
    let tmp = tempfile::tempdir().expect("temp");
    let root = tmp.path();
    install(root);
    run(root, &["source", "enable", "../invalid", "--dry-run"], 2);
    run(root, &["source", "search", ID, "  ", "--dry-run"], 2);
    run(
        root,
        &[
            "source",
            "compare",
            "Fixture",
            "--source",
            ID,
            "--source",
            ID,
            "--dry-run",
        ],
        2,
    );
    assert_eq!(run(root, &["source", "list"], 0)["items"][0]["id"], ID);
    assert_eq!(
        run(root, &["source", "diagnose", ID], 0)["localInstall"],
        true
    );
    run(root, &["source", "popular", ID], 4);
    run(root, &["source", "search", ID, "sensitive-example"], 4);
    run(root, &["source", "disable", ID, "--yes"], 0);
    assert_eq!(
        run(root, &["source", "list"], 0)["items"][0]["enabled"],
        false
    );
    run(root, &["source", "popular", ID, "--consent"], 4);
    run(root, &["source", "enable", ID, "--yes", "--consent"], 0);
    run(
        root,
        &[
            "source",
            "details",
            ID,
            "https://other.invalid/sensitive-example",
            "--consent",
        ],
        4,
    );
    let registry = root.join("wasm_sources/registry.json");
    let mut data: serde_json::Value =
        serde_json::from_slice(&fs::read(&registry).expect("registry")).expect("metadata");
    data["sources"][0]["nsfw"] = true.into();
    data["sources"][0]["name"] = "sensitive-example".into();
    fs::write(registry, serde_json::to_vec(&data).expect("registry")).expect("replace");
    assert_eq!(run(root, &["source", "list"], 0)["total"], 0);
    for command in ["popular", "filters", "diagnose", "enable", "disable"] {
        run(root, &["source", command, ID, "--consent", "--yes"], 3);
    }
}

#[test]
fn compiled_source_browsing_and_comparison_use_the_existing_runtime() {
    let tmp = tempfile::tempdir().expect("temp");
    let root = tmp.path();
    install(root);
    let page = r#"<article class="book"><a class="link" href="/book/1"></a><h2>Fixture</h2><p class="author">Reader</p></article>"#;
    cache(
        root,
        &[
            ("/popular?page=1", page),
            ("/search?q=Fixture&page=1", page),
            (
                "/book/1",
                r#"<h1 class="title">Fixture</h1><p class="summary">sensitive-example</p>"#,
            ),
            (
                "/book/1/chapters?page=1",
                r#"<ul class="chapters"><li><a href="/chapter/1">One</a></li></ul>"#,
            ),
        ],
    );
    let available = run(root, &["source", "filters", ID], 0);
    assert_eq!(available["sourceId"], ID);
    assert_eq!(
        available["items"][0],
        serde_json::json!({
            "id": "genre",
            "kind": "select",
            "defaultToggle": null,
            "label": "Genre",
            "options": ["All", "Fantasy", "Sci-Fi"]
        })
    );
    assert_eq!(
        run(root, &["source", "filters", ID, "--dry-run"], 0)["requiresConsent"],
        false
    );
    assert_eq!(
        run(
            root,
            &[
                "source",
                "popular",
                ID,
                "--filter",
                "genre=Fantasy",
                "--dry-run"
            ],
            0
        )["requiresConsent"],
        true
    );
    run(
        root,
        &["source", "popular", ID, "--filter", "genre=Fantasy"],
        4,
    );
    run(
        root,
        &[
            "source",
            "popular",
            ID,
            "--filter",
            "genre=sensitive-example",
            "--consent",
        ],
        2,
    );
    run(
        root,
        &[
            "source",
            "popular",
            ID,
            "--filter",
            "genre=All",
            "--filter",
            "genre=Fantasy",
            "--dry-run",
        ],
        2,
    );
    run(
        root,
        &[
            "source",
            "popular",
            ID,
            "--filter",
            "sensitive-example",
            "--dry-run",
        ],
        2,
    );
    let filtered = run(
        root,
        &[
            "source",
            "popular",
            ID,
            "--filter",
            "genre=Fantasy",
            "--consent",
        ],
        0,
    );
    assert_eq!(filtered["items"][0]["title"], "Fixture");
    let filtered = run(
        root,
        &[
            "source",
            "search",
            ID,
            "Fixture",
            "--filter",
            "genre=Sci-Fi",
            "--consent",
        ],
        0,
    );
    assert_eq!(filtered["items"][0]["title"], "Fixture");
    let popular = run(root, &["source", "popular", ID, "--consent"], 0);
    let key = popular["items"][0]["key"].as_str().expect("key");
    assert_eq!(
        run(root, &["source", "search", ID, "Fixture", "--consent"], 0)["items"][0]["title"],
        "Fixture"
    );
    assert_eq!(
        run(root, &["source", "details", ID, key, "--consent"], 0)["title"],
        "Fixture"
    );
    assert_eq!(
        run(root, &["source", "chapters", ID, key, "--consent"], 0)["items"][0]["title"],
        "One"
    );
    assert_eq!(
        run(root, &["source", "compare", "Fixture", "--consent"], 0)["items"][0]["chapterCount"],
        1
    );
}
