//! Exercise the real compiled in-tree module against its private response cache.
use nextreader_engine::api;
use nextreader_engine::data::wasm_sources::{self, refresh_target, source_catalog_checked};
use nextreader_engine::domain::linked::{LinkedChapter, LinkedDetails};
use nextreader_engine::domain::migration::RefreshTarget;
use nextreader_source_host::{protocol::HostHttpResponse, repository::SourceInstaller};
use std::cell::Cell;
use std::fs;
use std::time::Duration;

const ID: &str = "test.fixture.novel";
const ORIGIN: &str = "https://fixture.example.test";
const BOOK: &str = "https://fixture.example.test/book/1";
const FILE: &str = concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm"
);

struct Fixture {
    _root: tempfile::TempDir,
    db: String,
    dir: String,
    digest: String,
    book_id: u32,
}

impl Fixture {
    fn new() -> Self {
        let root = tempfile::tempdir().expect("private fixture");
        let db = root
            .path()
            .join("library.db")
            .to_string_lossy()
            .into_owned();
        let dir = root.path().join("sources").to_string_lossy().into_owned();
        let source = wasm_sources::install_from_bytes(
            &dir,
            &fs::read(FILE).expect("build the existing fixture module"),
            vec![ORIGIN.into()],
            vec![],
        )
        .expect("install fixture");
        assert_eq!(source.id, ID);
        let installer = SourceInstaller::new(&dir);
        let mut cache = installer.load_http_cache(ID);
        for (suffix, html) in [
            (
                "",
                r#"<h1 class="title">Harbor</h1><div class="author">River</div><div class="summary">Summary</div><img class="cover" src="/picture">"#,
            ),
            (
                "/chapters?page=1",
                r#"<ul class="chapters"><li><a href="/1">One</a></li><li><a href="/2">Two</a></li></ul><a class="next-chapters">Next</a>"#,
            ),
            (
                "/chapters?page=2",
                r#"<ul class="chapters"><li><a href="/2">Repeated</a></li><li><a href="/3">Three</a></li></ul>"#,
            ),
        ] {
            let url = format!("{BOOK}{suffix}");
            cache.put_url(
                &url,
                &HostHttpResponse {
                    body: html.to_string(),
                    headers: Default::default(),
                    status: 200,
                    final_url: url.clone(),
                },
                Duration::from_secs(3600),
            );
        }
        installer
            .save_http_cache(ID, &cache)
            .expect("cache fixture pages");
        let book = api::link_source_book(
            db.clone(),
            LinkedDetails {
                genres: None,
                publication_status: None,
                source_id: ID.into(),
                book_url: BOOK.into(),
                title: "Old title".into(),
                author: "River".into(),
                synopsis: String::new(),
                chapters: vec![LinkedChapter {
                    uploaded_at_ms: None,
                    url: format!("{ORIGIN}/1"),
                    title: "One".into(),
                }],
            },
        )
        .expect("book");
        Self {
            _root: root,
            db,
            dir,
            digest: source.sha256,
            book_id: book.id,
        }
    }

    fn target(&self) -> RefreshTarget {
        api::refresh_targets(self.db.clone(), vec![self.book_id])
            .expect("targets")
            .remove(0)
    }

    fn count(&self) -> u32 {
        api::list_books(self.db.clone()).expect("books")[0].chapter_count
    }
}

#[test]
fn compiled_cached_catalog_loads_once_and_only_new_links_count() {
    let fixture = Fixture::new();
    let result = api::wasm_source_catalog(
        fixture.dir.clone(),
        ID.into(),
        fixture.digest.clone(),
        BOOK.into(),
    )
    .expect("catalog");
    assert_eq!(result.info.title, "Harbor");
    assert_eq!(
        result.info.cover_url.as_deref(),
        Some("https://fixture.example.test/picture")
    );
    assert_eq!(
        result
            .chapters
            .iter()
            .map(|row| row.title.as_str())
            .collect::<Vec<_>>(),
        ["One", "Two", "Three"]
    );
    assert_eq!(fixture.count(), 1);
    let target = fixture.target();
    for added in [2, 0] {
        let result = refresh_target(
            &fixture.db,
            &fixture.dir,
            target.clone(),
            &fixture.digest,
            &|| false,
        )
        .expect("idempotent refresh");
        assert_eq!(result.added, added);
        assert_eq!(result.book.chapter_count, 3);
        assert_eq!(result.book.id, fixture.book_id);
    }
    assert_eq!(fixture.count(), 3);
}

#[test]
fn same_digest_with_a_new_origin_between_approval_and_execution_is_stale() {
    use nextreader_engine::data::migration::update::{self, UpdateIssue, UpdateState};

    let fixture = Fixture::new();
    let plan = update::plan(&fixture.db, &fixture.dir, 0, None, 1).expect("plan");
    let UpdateState::Ready { selection } = &plan.items[0].state else {
        panic!("missing approval");
    };
    let checks = Cell::new(0);
    let result = update::apply(
        &fixture.db,
        &fixture.dir,
        fixture.book_id,
        selection,
        &|| {
            checks.set(checks.get() + 1);
            // The first checkpoint precedes the CLI identity check. The next is
            // inside catalog dispatch, just before it opens the guest session.
            if checks.get() == 2 {
                let replaced = wasm_sources::install_from_bytes(
                    &fixture.dir,
                    &fs::read(FILE).expect("fixture"),
                    vec![ORIGIN.into(), "https://new.example.test".into()],
                    vec![],
                )
                .expect("change permissions");
                assert_eq!(replaced.sha256, fixture.digest);
            }
            false
        },
    )
    .expect("result");
    assert_eq!(checks.get(), 2);
    assert!(matches!(
        result.state,
        UpdateState::Failed {
            issue: UpdateIssue::Conflict
        }
    ));
    assert_eq!(fixture.count(), 1);
}

#[test]
fn cached_redirect_to_a_revoked_origin_is_not_source_data() {
    let fixture = Fixture::new();
    let installer = SourceInstaller::new(&fixture.dir);
    let mut cache = installer.load_http_cache(ID);
    cache.put_url(
        BOOK,
        &HostHttpResponse {
            status: 200,
            final_url: "https://elsewhere.example.test/revoked".into(),
            body: r#"<h1 class="title">Stale content</h1>"#.into(),
            headers: Default::default(),
        },
        Duration::from_secs(3600),
    );
    installer
        .save_http_cache(ID, &cache)
        .expect("install stale cached redirect");
    let result = refresh_target(
        &fixture.db,
        &fixture.dir,
        fixture.target(),
        &fixture.digest,
        &|| false,
    );
    assert_eq!(
        result.expect_err("changed permissions"),
        "catalog.unavailable"
    );
    assert_eq!(fixture.count(), 1);
}

#[test]
fn changed_settings_between_guest_calls_cannot_commit_or_revert_user_edits() {
    let fixture = Fixture::new();
    let calls = Cell::new(0);
    let current = || {
        calls.set(calls.get() + 1);
        if calls.get() == 3 {
            wasm_sources::source_set_setting(&fixture.dir, ID, "language".into(), "new".into())
                .expect("edit during source read");
        }
        false
    };
    let failed = refresh_target(
        &fixture.db,
        &fixture.dir,
        fixture.target(),
        &fixture.digest,
        &current,
    )
    .expect_err("settings changed");
    assert_eq!(failed, "catalog.stale");
    assert_eq!(
        SourceInstaller::new(&fixture.dir).load_settings(ID)["language"],
        "new"
    );
    assert_eq!(fixture.count(), 1);
}

#[test]
fn cancellation_stale_target_and_changed_installation_leave_the_library_untouched() {
    let fixture = Fixture::new();
    let mut stale = fixture.target();
    stale.revision += 1;
    assert_eq!(
        refresh_target(&fixture.db, &fixture.dir, stale, &fixture.digest, &|| false)
            .expect_err("stale revision"),
        "refresh.stale"
    );
    let calls = Cell::new(0);
    let cancelled = || {
        calls.set(calls.get() + 1);
        calls.get() >= 4
    };
    assert_eq!(
        refresh_target(
            &fixture.db,
            &fixture.dir,
            fixture.target(),
            &fixture.digest,
            &cancelled
        )
        .expect_err("cancel"),
        "catalog.cancelled"
    );
    assert_eq!(
        source_catalog_checked(&fixture.dir, ID, &"a".repeat(64), BOOK, false, &|| false)
            .expect_err("wrong module"),
        "catalog.stale"
    );
    wasm_sources::set_source_enabled(&fixture.dir, ID, false).expect("disable");
    assert_eq!(
        source_catalog_checked(&fixture.dir, ID, &fixture.digest, BOOK, false, &|| false)
            .expect_err("disabled"),
        "catalog.stale"
    );
    assert_eq!(fixture.count(), 1);
}

#[test]
fn disable_after_the_last_page_prevents_commit() {
    let fixture = Fixture::new();
    let calls = Cell::new(0);
    let still_running = || {
        calls.set(calls.get() + 1);
        // Initial checkpoint, metadata, two guest pages, final publication.
        if calls.get() == 5 {
            wasm_sources::set_source_enabled(&fixture.dir, ID, false)
                .expect("disable before commit");
        }
        false
    };
    let failed = refresh_target(
        &fixture.db,
        &fixture.dir,
        fixture.target(),
        &fixture.digest,
        &still_running,
    )
    .expect_err("revoked after dispatch");
    assert_eq!(failed, "catalog.stale");
    assert_eq!(fixture.count(), 1);
}

#[test]
fn headless_refresh_excludes_adult_and_unapproved_sources() {
    let fixture = Fixture::new();
    let file = std::path::Path::new(&fixture.dir).join("registry.json");
    let mut registry: serde_json::Value =
        serde_json::from_slice(&fs::read(&file).expect("fixture registry")).expect("json");
    for (field, value) in [
        ("nsfw", serde_json::json!(true)),
        (
            "approved_origins",
            serde_json::json!(["https://elsewhere.example.test"]),
        ),
    ] {
        registry["sources"][0]["nsfw"] = serde_json::json!(false);
        registry["sources"][0][field] = value;
        fs::write(
            &file,
            serde_json::to_vec(&registry).expect("encode registry"),
        )
        .expect("change approval");
        assert_eq!(
            refresh_target(
                &fixture.db,
                &fixture.dir,
                fixture.target(),
                &fixture.digest,
                &|| false
            )
            .expect_err("unavailable source"),
            "catalog.stale"
        );
        assert_eq!(fixture.count(), 1);
    }
}
