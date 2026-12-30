use super::*;
use crate::data::{
    linked as store,
    wasm_sources::{install_from_bytes, set_source_enabled, source_set_setting},
};
use omnira_source_host::repository::read_module;
use std::path::PathBuf;

const ORIGIN: &str = "https://fixture.example.test";
const BOOK: &str = "https://fixture.example.test/work/9";
const ID: &str = "test.fixture.novel";
const HTML: &str = r#"<h1 class="title">Paper &amp; ink</h1><p class="author">Writer</p>
  <div class="summary">Printing</div><script>hidden</script><form><input value=secret></form>
  <ul class="chapters"><li><a href="/chapter/1">One</a></li><li><a href="/chapter/2">Two</a></li></ul>"#;

fn reply(body: &str) -> RawHttpResponse {
    RawHttpResponse {
        status: 200,
        headers: vec![("Content-Type".into(), "text/html; charset=UTF-8".into())],
        body: body.as_bytes().to_vec(),
    }
}

#[test]
fn public_html_only_rejects_redirects_authentication_incomplete_and_wrong_types() {
    for status in [201, 206, 301, 302, 307, 401, 403, 429, 503] {
        assert!(
            public_html(RawHttpResponse {
                status,
                ..reply(HTML)
            })
            .is_err()
        );
    }
    for (name, value) in [
        ("Cache-Control", "private, max-age=900"),
        ("WWW-Authenticate", "basic"),
        ("Content-Type", "text/html"),
        ("Content-Range", "bytes 0-100/300"),
        ("Content-Disposition", "attachment"),
    ] {
        let mut r = reply(HTML);
        r.headers.push((name.into(), value.into()));
        assert!(public_html(r).is_err(), "{name}");
    }
    for value in [
        "text/plain",
        "application/json",
        "text/html-test",
        "text/html; charset=gbk",
    ] {
        let mut r = reply(HTML);
        r.headers[0].1 = value.into();
        assert!(public_html(r).is_err());
    }
    assert!(public_html(reply(&"x".repeat(MAX_BYTES + 1))).is_err());
    let mut r = reply(HTML);
    r.body = vec![0xff];
    assert!(public_html(r).is_err());
    assert_eq!(public_html(reply(HTML)).expect("public utf8"), HTML);
}

struct Fixture {
    _temp: tempfile::TempDir,
    dir: String,
    db: String,
    target: RefreshTarget,
}
impl Fixture {
    fn new(extended: bool) -> Self {
        let root = tempfile::tempdir().expect("profile");
        let dir = root.path().join("sources").display().to_string();
        let db = root.path().join("books.sqlite").display().to_string();
        let path = if extended {
            PathBuf::from(
                std::env::var_os("OMNIRA_TEST_EXTENDED_FIXTURE").expect("compiled opt-in fixture"),
            )
        } else {
            PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm")
        };
        let wasm = read_module(&path).expect("fixture");
        install_from_bytes(&dir, &wasm, vec![ORIGIN.into()], vec![]).expect("install");
        let id = linked::link_book(
            &mut store::open(&db).expect("library"),
            LinkedDetails {
                genres: None,
                publication_status: None,
                source_id: ID.into(),
                book_url: BOOK.into(),
                title: "Local".into(),
                author: "Editor".into(),
                synopsis: "Original".into(),
                chapters: vec![LinkedChapter {
                    uploaded_at_ms: None,
                    title: "Local heading".into(),
                    url: format!("{ORIGIN}/chapter/1"),
                }],
            },
        )
        .expect("book")
        .id;
        let target = page::snapshot(&db, id).expect("current").0;
        Self {
            _temp: root,
            dir,
            db,
            target,
        }
    }
    fn open(&self, plain: bool, body: &str) -> Result<WasmBookPageSnapshot, String> {
        let target = &self.target;
        begin(
            &self.db,
            &self.dir,
            Selection::new(target.book_id, target.revision, ID, BOOK),
            plain,
            |url| {
                assert_eq!(url.as_str(), BOOK);
                Ok(reply(body))
            },
        )
    }
    fn prepare(
        &self,
        active: &WasmBookPageSnapshot,
        action: &str,
    ) -> Result<WasmBookPageReview, String> {
        prepare(
            &self.db,
            &self.dir,
            &active.session_id,
            &active.page_id,
            action,
        )
    }
    fn apply(
        &self,
        active: &WasmBookPageSnapshot,
        action: &str,
        review: &WasmBookPageReview,
    ) -> Result<(), String> {
        apply(
            &self.db,
            &self.dir,
            &active.session_id,
            &active.page_id,
            action,
            &review.receipt,
        )
    }
    fn current(&self) -> (RefreshTarget, [u8; 32]) {
        page::snapshot(&self.db, self.target.book_id).expect("read")
    }
}

#[test]
#[ignore = "requires existing Fixture Novel compiled with --features extensions"]
fn single_anonymous_get_then_an_offline_guest_and_atomic_apply_through_api() {
    use crate::{
        api,
        data::service_fixture::{Reply, provider_with_headers},
    };
    let f = Fixture::new(true);
    check_user_capture(&f);
    let before = f.current();
    let open = || {
        api::wasm_book_page_open(
            f.db.clone(),
            f.dir.clone(),
            f.target.book_id,
            f.target.revision,
            ID.into(),
            BOOK.into(),
            true,
        )
    };
    let (result, requests) = provider_with_headers(
        ORIGIN,
        vec![Reply(200, HTML.as_bytes().to_vec(), None)],
        "Content-Type: text/html; charset=UTF-8\r\nSet-Cookie: ignored=private\r\n",
        || {},
        open,
    );
    let snapshot = result.expect("one verified public response");
    assert_eq!(requests.len(), 1);
    assert_eq!(requests[0].line, "GET /work/9 HTTP/1.1\r\n");
    assert!(requests[0].headers["user-agent"].starts_with("Omnira/"));
    for key in ["cookie", "referer", "authorization", "proxy-authorization"] {
        assert!(!requests[0].headers.contains_key(key));
    }
    // The local HTTP listener has already shut down. Neither preparation nor
    // commit can load a second page or carry any browser state.
    let session = snapshot.session_id;
    let page = snapshot.page_id;
    let prepare = || {
        api::wasm_book_page_prepare(
            f.db.clone(),
            f.dir.clone(),
            session.clone(),
            page.clone(),
            "book_details".into(),
        )
    };
    let review = prepare().expect("offline review");
    assert!(prepare().is_err());
    assert_eq!(f.current(), before);
    let apply = || {
        api::wasm_book_page_apply(
            f.db.clone(),
            f.dir.clone(),
            session.clone(),
            page.clone(),
            "book_details".into(),
            review.receipt.clone(),
        )
    };
    apply().expect("once");
    assert!(apply().is_err());
    api::wasm_book_page_close(f.db.clone(), f.dir.clone(), session).expect("close");
    assert_eq!(f.current().0.title, "Paper & ink");
}

#[test]
#[ignore = "requires existing Fixture Novel compiled with --features extensions"]
fn discarded_apply_retry_cannot_consume_the_replacement_approval() {
    let f = Fixture::new(true);
    let initial = f.current();
    let active = f.open(true, HTML).expect("public page");
    let old = f.prepare(&active, "chapters").expect("first review");
    discard(&f.db, &f.dir, &active.session_id, &old.receipt).expect("dismiss");
    let current = f.prepare(&active, "chapters").expect("second review");
    discard(&f.db, &f.dir, &active.session_id, &old.receipt).expect("late dismiss");
    assert_eq!(
        f.apply(&active, "chapters", &old).expect_err("late apply"),
        STALE
    );
    assert_eq!(f.current(), initial);
    f.apply(&active, "chapters", &current)
        .expect("active approval");
    assert_ne!(f.current().1, initial.1);
    assert!(f.apply(&active, "chapters", &current).is_err());
    close(&f.db, &f.dir, &active.session_id).expect("close");
}

#[test]
#[ignore = "requires existing Fixture Novel compiled with --features extensions"]
fn incomplete_sanitized_link_sets_never_offer_a_shortened_list_as_complete() {
    let f = Fixture::new(true);
    let before = f.current();
    for (href, may_supply) in [
        ("chapter/2", true),
        ("./chapter/2", true),
        ("/chapter/2?session=discard", false),
    ] {
        let html = HTML.replace("/chapter/2", href);
        let active = match f.open(true, &html) {
            Ok(active) => active,
            Err(cause) if matches!(cause.as_str(), INVALID | DENIED) => continue,
            Err(cause) => panic!("unexpected page failure: {cause}"),
        };
        let result = f.prepare(&active, "chapters");
        close(&f.db, &f.dir, &active.session_id).expect("close");
        match result {
            Ok(review) if may_supply => assert_eq!(review.chapter_count, 2),
            Ok(_) => panic!("removed link produced an apparently complete list"),
            Err(cause) => assert!(matches!(cause.as_str(), INVALID | DENIED)),
        }
        assert_eq!(f.current(), before);
    }
    let intact = f.open(true, HTML).expect("ordinary document");
    let complete = f.prepare(&intact, "chapters").expect("intact list");
    assert_eq!(complete.chapter_count, 2);
    close(&f.db, &f.dir, &intact.session_id).expect("close");
    assert_eq!(f.current(), before);
}

#[test]
#[ignore = "requires existing Fixture Novel compiled with --features extensions, serial"]
fn close_wins_while_an_apply_is_queued_for_the_installation_guard() {
    use std::{sync::mpsc, thread, time::Duration};
    let f = Fixture::new(true);
    let initial = f.current();
    let active = f.open(true, HTML).expect("public page");
    let review = f.prepare(&active, "chapters").expect("review");
    let session = lookup(&f.db, &f.dir, &active.session_id).expect("registered");
    let owners = Arc::strong_count(&session);
    thread::scope(|scope| {
        let writer = crate::data::wasm_sources::source_write_guard();
        let apply = scope.spawn(|| f.apply(&active, "chapters", &review));
        // A cloned handle proves lookup completed. The write guard keeps
        // apply out of its commit path until the reader closes the page.
        let limit = Duration::from_secs(5);
        let start = Instant::now();
        while Arc::strong_count(&session) == owners && start.elapsed() < limit {
            thread::sleep(Duration::from_millis(1));
        }
        let queued = Arc::strong_count(&session) > owners;
        let (sent, received) = mpsc::channel();
        let close_page = || close(&f.db, &f.dir, &active.session_id);
        scope.spawn(move || sent.send(close_page()).expect("report close"));
        let closed = received.recv_timeout(limit);
        drop(writer);
        assert!(queued);
        closed.expect("close before admission").expect("closed");
        assert_eq!(
            apply
                .join()
                .expect("apply worker")
                .expect_err("closed session"),
            STALE
        );
    });
    assert_eq!(f.current(), initial);
}

#[test]
fn library_only_illustrated_keys_never_become_browser_destinations() {
    let f = Fixture::new(false);
    let rows = crate::api::wasm_list_sources(f.dir.clone()).expect("installed fixture");
    let row = rows.iter().find(|src| src.id == ID).expect("fixture");
    let visit = |url: &str| {
        crate::api::wasm_source_public_site(
            f.db.clone(),
            f.dir.clone(),
            row.into(),
            url.into(),
            None,
            None,
            None,
        )
    };
    assert!(visit(BOOK).is_ok());
    for key in ["demo-series", "read/m/3/episode/8", "read/m/3?lang=en"] {
        assert_eq!(
            visit(&format!("{ORIGIN}/.omnira/illustrated/v1/{key}")),
            Err("source.unsupported".to_owned())
        );
    }
}

#[test]
fn missing_declaration_and_stale_links_never_visit_the_page() {
    let f = Fixture::new(false);
    let r = f.target.revision;
    for (n, url) in [
        (r, BOOK),
        (r + 1, BOOK),
        (r, "https://other.invalid/private"),
    ] {
        let denied = begin(
            &f.db,
            &f.dir,
            Selection::new(f.target.book_id, n, ID, url),
            false,
            |_| panic!("no transport"),
        );
        assert!(denied.is_err());
    }
}

#[test]
#[ignore = "requires existing Fixture Novel compiled with --features extensions"]
fn the_review_binds_the_exact_document_action_profile_and_one_use_approval() {
    use crate::api;

    let mut f = Fixture::new(true);
    let active = f.open(true, HTML).expect("public page");
    assert!(active.display.is_empty());
    assert_eq!(active.origin, ORIGIN);
    assert_eq!(active.actions, ["book_details", "chapters"]);
    assert_eq!(
        active.paragraphs,
        ["Paper & ink", "Writer", "Printing", "One", "Two"]
    );
    let initial = f.current();
    let review = f.prepare(&active, "book_details").expect("details");
    assert_eq!(review.title, "Paper & ink");
    assert_eq!(review.author, "Writer");
    assert_eq!(f.current(), initial);
    assert!(f.apply(&active, "chapters", &review).is_err());
    assert!(f.apply(&active, "book_details", &review).is_err());
    let review = f.prepare(&active, "book_details").expect("review");
    discard(&f.db, &f.dir, &active.session_id, &review.receipt).expect("discard");
    assert!(f.apply(&active, "book_details", &review).is_err());
    assert!(prepare(&f.db, &f.dir, &active.session_id, "wrong", "book_details").is_err());
    assert!(
        prepare(
            &f.db,
            "other",
            &active.session_id,
            &active.page_id,
            "book_details"
        )
        .is_err()
    );
    assert_eq!(f.current(), initial);
    let review = f.prepare(&active, "book_details").expect("review");
    f.apply(&active, "book_details", &review)
        .expect("checked metadata commit");
    assert!(f.apply(&active, "book_details", &review).is_err());
    f.target = f.current().0;
    assert_eq!(f.target.title, "Paper & ink");
    let active = f.open(false, HTML).expect("native preview");
    assert!(active.paragraphs.is_empty());
    assert!(
        std::str::from_utf8(&active.display)
            .expect("utf8")
            .contains("Paper &amp; ink")
    );
    let review = f.prepare(&active, "chapters").expect("complete");
    assert_eq!(review.chapter_count, 2);
    let previous = f.current().1;
    f.apply(&active, "chapters", &review).expect("list");
    assert_ne!(f.current().1, previous);
    assert_eq!(f.current().0.title, "Paper & ink");

    // The extended fixture returns page.incomplete for two rows with only
    // one link. The usable row would otherwise append a third chapter.
    let id = f.target.book_id;
    api::store_download(
        f.db.clone(),
        id,
        format!("{ORIGIN}/chapter/2"),
        "Retained text".into(),
    )
    .expect("offline chapter");
    api::bookmark(f.db.clone(), id, 1, true).expect("bookmark");
    api::set_position(f.db.clone(), id, 1, 0.375).expect("position");
    api::mark_as_read(f.db.clone(), id, 1, true).expect("read");
    let position = api::reader_position(f.db.clone(), id).expect("saved position");
    assert_eq!(
        (position.chapter_count, position.chapter, position.progress),
        (2, 1, 0.375)
    );
    let complete = f.current();
    let partial = f
        .open(
            true,
            r#"<ul class="chapters"><li>Two</li><li><a href="/chapter/3">Three</a></li></ul>"#,
        )
        .expect("public document");
    assert_eq!(
        f.prepare(&partial, "chapters").err().as_deref(),
        Some(INVALID)
    );
    assert_eq!(f.apply(&partial, "chapters", &review), Err(STALE.into()));
    close(&f.db, &f.dir, &partial.session_id).expect("close");

    api::release_idle_library(f.db.clone());
    assert_eq!(f.current(), complete);
    assert_eq!(
        api::reader_position(f.db.clone(), id).expect("reopen"),
        position
    );
    let rows = api::contents(f.db.clone(), id).expect("retained index");
    assert_eq!(rows.len(), 2);
    assert!(rows[1].bookmarked && rows[1].was_read && rows[1].available);
    assert_eq!(
        api::read_chapter(f.db, id, 1).expect("read offline").text,
        "Retained text"
    );
}

#[test]
#[ignore = "requires existing Fixture Novel compiled with --features extensions"]
fn stale_permission_close_and_an_incomplete_list_preserve_the_book() {
    let f = Fixture::new(true);
    let before = f.current();
    let active = f
        .open(false, &format!("{HTML}<a class='next-chapters'>Next</a>"))
        .expect("preview");
    assert!(f.prepare(&active, "chapters").is_err());
    close(&f.db, &f.dir, &active.session_id).expect("close");
    for which in 0..3 {
        let active = f.open(false, HTML).expect("public");
        let review = f.prepare(&active, "chapters").expect("complete");
        match which {
            0 => close(&f.db, &f.dir, &active.session_id).expect("closed"),
            1 => source_set_setting(&f.dir, ID, "view".into(), "changed".into()).expect("settings"),
            _ => set_source_enabled(&f.dir, ID, false).expect("revoke"),
        }
        assert!(f.apply(&active, "chapters", &review).is_err());
        assert_eq!(f.current(), before);
        close(&f.db, &f.dir, &active.session_id).expect("idempotent close");
        assert!(f.prepare(&active, "book_details").is_err());
    }
}

#[test]
#[ignore = "requires existing Fixture Novel compiled with --features extensions"]
fn revoke_during_fetch_discards_every_byte_before_exposing_a_page() {
    let f = Fixture::new(true);
    let result = begin(
        &f.db,
        &f.dir,
        Selection::new(f.target.book_id, f.target.revision, ID, BOOK),
        true,
        |_| {
            set_source_enabled(&f.dir, ID, false).expect("disable");
            Ok(reply(HTML))
        },
    );
    assert!(result.is_err());
}

// Reuse the extended, compiled fixture and the existing CLI-first integration gate.
fn check_user_capture(f: &Fixture) {
    use crate::api;
    let rows = api::wasm_list_sources(f.dir.clone()).expect("installed");
    let row = rows.iter().find(|src| src.id == ID).expect("fixture");
    let begin = || {
        api::wasm_book_page_begin_capture(
            f.db.clone(),
            f.dir.clone(),
            row.into(),
            f.target.book_id,
            f.target.revision,
            BOOK.into(),
        )
        .expect("capture allowed")
        .expect("guest supports a public page")
    };
    let submit = |pending: &WasmBookPageSnapshot, address: &str, html: &str| {
        api::wasm_book_page_finish_capture(
            f.db.clone(),
            f.dir.clone(),
            pending.session_id.clone(),
            pending.page_id.clone(),
            address.into(),
            html.into(),
        )
    };
    let before = f.current();
    for (url, body) in [
        (&format!("{ORIGIN}/work/10")[..], HTML),
        (BOOK, "<input type=password>"),
        (BOOK, "<input autocomplete=one-time-code>"),
        (BOOK, "<p>Verify you are human</p>"),
    ] {
        let capture = begin();
        assert!(capture.paragraphs.is_empty());
        assert!(f.prepare(&capture, "book_details").is_err());
        assert!(submit(&capture, url, body).is_err());
        assert!(submit(&capture, BOOK, HTML).is_err());
    }
    let cancelled = begin();
    close(&f.db, &f.dir, &cancelled.session_id).expect("cancel");
    assert!(submit(&cancelled, BOOK, HTML).is_err());
    let live = begin();
    let result = submit(&live, BOOK, HTML).expect("sanitized public document");
    assert!(result.display.is_empty());
    assert!(!result.paragraphs.join(" ").contains("secret"));
    assert!(submit(&live, BOOK, HTML).is_err());
    let review = f.prepare(&result, "book_details").expect("offline review");
    assert_eq!(review.title, "Paper & ink");
    assert_eq!(
        before,
        f.current(),
        "fetch and review must not update the book"
    );
    close(&f.db, &f.dir, &result.session_id).expect("close");
    assert!(f.apply(&result, "book_details", &review).is_err());

    let chapter = format!("{ORIGIN}/chapter/1");
    let approved = |page: &str, index: u32| {
        api::wasm_source_public_site(
            f.db.clone(),
            f.dir.clone(),
            row.into(),
            page.into(),
            Some(f.target.book_id),
            Some(f.target.revision),
            Some(index),
        )
    };
    assert!(approved(&chapter, 0).is_ok());
    assert!(approved(&chapter, 1).is_err());
    assert!(approved(BOOK, 0).is_err());
}
