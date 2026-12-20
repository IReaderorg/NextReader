//! Public contracts used by CLI and server. Every library here is synthetic.
use nextreader_engine::{
    api,
    domain::{
        Chapter,
        annotations::AnnotationDraft,
        category_rules::{CategoryRuleKind, CategoryRuleRecord},
        collection_page::{ChapterConstraint, ChapterFilter, ChapterOrder, ChapterQuery},
        quotes::{QuoteRecord, QuoteStyle},
        shelf_query::{ShelfConstraint, ShelfFilter, ShelfOrder, ShelfQuery},
    },
};

struct Library {
    _dir: tempfile::TempDir,
    db: String,
}

impl Library {
    fn new() -> Self {
        let dir = tempfile::tempdir().expect("workspace");
        let db = dir.path().join("library.sqlite3").display().to_string();
        Self { _dir: dir, db }
    }

    fn add(&self, title: &str, headings: &[&str]) -> u32 {
        api::save_book(
            self.db.clone(),
            title.into(),
            "River".into(),
            headings
                .iter()
                .map(|title| Chapter {
                    title: (*title).into(),
                    text: "A🌊B Voyage".into(),
                })
                .collect(),
        )
        .expect("save")
        .id
    }
}

impl Drop for Library {
    fn drop(&mut self) {
        api::release_idle_library(self.db.clone());
    }
}

fn shelf() -> ShelfQuery {
    ShelfQuery {
        order: ShelfOrder::Title,
        ascending: true,
        filters: Vec::new(),
        category: 0,
        search: None,
        show_all: true,
        show_smart: true,
        hide_categorized: false,
        limit: 1,
    }
}

fn chapters(book_id: Option<u32>) -> ChapterQuery {
    ChapterQuery {
        book_id,
        filters: Vec::new(),
        search: None,
        order: ChapterOrder::Source,
        descending: false,
        offset: 0,
        limit: 32,
    }
}

#[test]
fn shelf_window_matches_ordered_selection_without_exposing_other_rows() {
    let lib = Library::new();
    let db = &lib.db;
    let last = lib.add("Été z", &["first"]);
    lib.add("Été a", &["first"]);
    lib.add("Winter", &["first"]);
    let mut query = shelf();
    query.search = Some(" ÉTÉ ".into());
    let full = api::shelf_query(db.clone(), query.clone()).expect("scope");
    let page = api::shelf_window(db.clone(), query.clone(), 1).expect("window");
    assert_eq!(page.total, 2);
    assert_eq!(page.items.len(), 1);
    assert_eq!(page.items[0].id, full.ids[1]);
    assert_eq!(page.items[0].id, last);
    assert!(
        api::shelf_window(db.clone(), query.clone(), 2)
            .expect("test shelf window")
            .items
            .is_empty()
    );
    api::set_favorite(db.clone(), last, true).expect("test set favorite");
    query.filters.push(ShelfConstraint {
        filter: ShelfFilter::Favorites,
        include: true,
    });
    assert_eq!(
        api::shelf_window(db.clone(), query, 0)
            .expect("test shelf window")
            .total,
        1
    );
    let mut stale = shelf();
    stale.category = 888;
    assert_eq!(
        api::shelf_window(db.clone(), stale, 0).expect_err("reject invalid shelf window"),
        "collection.missing"
    );
}

#[test]
fn duplicates_precede_narrowing_and_titles_keep_their_source_ordinals() {
    let lib = Library::new();
    let book = lib.add(
        "Harbour",
        &[" Locked ", "Zulu", "Unlocked", "locked", "🔒 Four"],
    );
    let db = &lib.db;
    api::bookmark(db.clone(), book, 3, true).expect("test bookmark");
    let mut q = chapters(Some(book));
    q.search = Some("LOCK".into());
    q.filters = vec![ChapterFilter::Duplicate, ChapterFilter::Bookmarked]
        .into_iter()
        .map(|filter| ChapterConstraint {
            filter,
            include: true,
        })
        .collect();
    let page = api::chapter_page(db.clone(), q.clone()).expect("test chapter page");
    assert_eq!(page.items.len(), 1);
    assert_eq!(page.items[0].index, 3);
    q.filters = vec![ChapterConstraint {
        filter: ChapterFilter::Locked,
        include: false,
    }];
    q.search = None;
    q.order = ChapterOrder::Title;
    q.limit = 1;
    let page = api::chapter_page(db.clone(), q.clone()).expect("test chapter page");
    assert_eq!(page.total, 2);
    assert_eq!(page.items[0].index, 2);
    q.offset = 1;
    assert_eq!(
        api::chapter_page(db.clone(), q)
            .expect("test chapter page")
            .items[0]
            .index,
        1
    );
    let other = lib.add("Light", &["A"]);
    api::bookmark(db.clone(), other, 0, true).expect("test bookmark");
    let mut q = chapters(None);
    q.filters.push(ChapterConstraint {
        filter: ChapterFilter::Bookmarked,
        include: true,
    });
    q.offset = 1;
    q.limit = 1;
    let page = api::chapter_page(db.clone(), q).expect("test chapter page");
    assert_eq!(page.total, 2);
    assert_eq!((page.items[0].book_id, page.items[0].index), (other, 0));
    assert!(api::chapter_page(db.clone(), chapters(None)).is_err());
}

#[test]
fn text_continues_at_utf8_boundaries_without_touching_position_or_history() {
    let lib = Library::new();
    let book = lib.add("Tide", &["Wave"]);
    let db = &lib.db;
    let first = api::chapter_text(db.clone(), book, 0, 0, 4).expect("test chapter text");
    assert_eq!(first.text, "A");
    assert_eq!(first.next_offset, Some(1));
    let second = api::chapter_text(db.clone(), book, 0, 1, 4).expect("test chapter text");
    assert_eq!(second.text, "🌊");
    assert_eq!(second.next_offset, Some(5));
    let rest = api::chapter_text(db.clone(), book, 0, 5, 64).expect("test chapter text");
    assert_eq!(rest.text, "B Voyage");
    assert_eq!(rest.next_offset, None);
    assert!(api::chapter_text(db.clone(), book, 0, 2, 4).is_err());
    assert!(api::chapter_text(db.clone(), book, 0, 0, 65_537).is_err());
    assert!(api::chapter_text(db.clone(), book, 0, u32::MAX, 4).is_err());
    assert!(
        api::library_activity(db.clone(), true, 0, 1)
            .expect("test library activity")
            .is_empty()
    );
    assert_eq!(
        api::shelf_page(db.clone(), vec![book]).expect("test shelf page")[0].last_read,
        0.0
    );
}

#[test]
fn annotation_and_quote_text_are_omitted_until_explicitly_requested() {
    let lib = Library::new();
    let book = lib.add("Sunrise", &["Wave"]);
    let db = &lib.db;
    let mark = api::create_annotation(
        db.clone(),
        AnnotationDraft {
            book_id: book,
            index: 0,
            start_utf16: 5,
            end_utf16: 11,
            quote: "Voyage".into(),
            note: "private note".into(),
            color: 2,
        },
    )
    .expect("test create annotation");
    let quote = api::quote_save(
        db.clone(),
        QuoteRecord {
            id: String::new(),
            text: "Private %_ quote".into(),
            author: "private writer".into(),
            book_title: "private book".into(),
            chapter_title: "private chapter".into(),
            style: QuoteStyle::Paper,
            created_at_ms: 0,
            updated_at_ms: 0,
        },
    )
    .expect("test quote save");
    let summaries =
        api::annotation_page(db.clone(), None, None, false, 0, 1).expect("test annotation page");
    assert_eq!(summaries[0].id, mark.id);
    assert!(summaries[0].has_note && summaries[0].quote.is_none() && summaries[0].note.is_none());
    let details = api::annotation_page(db.clone(), Some(book), Some(0), true, 0, 1)
        .expect("test annotation page");
    assert_eq!(details[0].quote.as_deref(), Some("Voyage"));
    assert_eq!(details[0].note.as_deref(), Some("private note"));
    let summaries =
        api::quote_page(db.clone(), Some("%_".into()), false, 0, 1).expect("test quote page");
    assert_eq!(summaries[0].id, quote.id);
    assert!(
        !serde_json::to_string(&summaries)
            .expect("test quote page")
            .to_lowercase()
            .contains("private")
    );
    let details = api::quote_page(db.clone(), None, true, 0, 1).expect("test quote page");
    assert_eq!(details[0].text.as_deref(), Some("Private %_ quote"));
    assert!(
        api::quote_page(db.clone(), None, true, 1, 1)
            .expect("test quote page")
            .is_empty()
    );
    assert!(api::annotation_page(db.clone(), None, Some(0), true, 0, 1).is_err());
}

#[test]
fn preview_uses_the_same_unique_rule_matches_as_apply_and_leaves_no_change() {
    let lib = Library::new();
    let db = &lib.db;
    let first = lib.add("Lake I", &["One"]);
    let second = lib.add("Lake II", &["One"]);
    let category = api::create_category(db.clone(), "Lakes".into(), Some(first))
        .expect("test create category");
    for value in ["lake", "La"] {
        api::category_rule_save(
            db.clone(),
            CategoryRuleRecord {
                id: String::new(),
                category_id: category,
                kind: CategoryRuleKind::TitleContains,
                value: value.into(),
                enabled: true,
                updated_at_ms: 0,
            },
        )
        .expect("test category rule save");
    }
    assert_eq!(
        api::category_rule_page(db.clone(), 1, 1).expect("test category rule page")[0].value,
        "La"
    );
    api::release_idle_library(db.clone());
    let before = std::fs::read(db).expect("test read");
    let preview = api::preview_category_rules(db.clone()).expect("test preview category rules");
    assert_eq!((preview.assigned, preview.rules_evaluated), (1, 2));
    assert_eq!(std::fs::read(db).expect("test read"), before);
    assert!(
        !api::category_page(db.clone(), Some(second), 0, 1).expect("test category page")[0].checked
    );
    assert_eq!(
        api::apply_category_rules(db.clone()).expect("test apply category rules"),
        preview
    );
    assert_eq!(
        api::preview_category_rules(db.clone())
            .expect("test preview category rules")
            .assigned,
        0
    );
    assert!(
        api::category_page(db.clone(), Some(second), 0, 1).expect("test category page")[0].checked
    );
    assert!(
        api::change_shelf_categories(db.clone(), vec![first, 999], vec![], vec![category]).is_err()
    );
    assert!(
        api::category_page(db.clone(), Some(first), 0, 1).expect("test category page")[0].checked
    );
}

#[test]
fn rule_previews_count_missing_memberships_across_sql_batches() {
    let lib = Library::new();
    let db = &lib.db;
    let first = lib.add("Lake", &["A"]);
    let category = api::create_category(db.clone(), "Lakes".into(), Some(first))
        .expect("test create category");
    api::category_rule_save(
        db.clone(),
        CategoryRuleRecord {
            id: String::new(),
            category_id: category,
            kind: CategoryRuleKind::MinChapters,
            value: "1".into(),
            enabled: true,
            updated_at_ms: 0,
        },
    )
    .expect("test category rule save");
    api::release_idle_library(db.clone());
    let conn = rusqlite::Connection::open(db).expect("test open");
    conn.execute_batch(
        "WITH RECURSIVE n(i) AS (VALUES(2) UNION ALL SELECT i+1 FROM n WHERE i<402)
         INSERT INTO books(id,digest,title,author,chapter_count)
         SELECT i,zeroblob(28)||printf('%04d',i),'Test '||i,'River',1 FROM n;
         INSERT INTO chapters(book_id,ordinal,title,body) SELECT id,0,'One','Test' FROM books WHERE id<>1;"
    ).expect("test execute batch");
    drop(conn);
    let preview = api::preview_category_rules(db.clone()).expect("test preview category rules");
    assert_eq!(preview.assigned, 401);
    assert_eq!(
        api::apply_category_rules(db.clone()).expect("test apply category rules"),
        preview
    );
    assert_eq!(
        api::preview_category_rules(db.clone())
            .expect("test preview category rules")
            .assigned,
        0
    );
}

#[test]
fn shelf_accepts_the_same_combined_title_and_author_budget_as_epub() {
    for delta in [0, 1] {
        let lib = Library::new();
        let title = "a".repeat(16 * 1024 - "River".len() + delta);
        lib.add(&title, &["Opening"]);
        let page = api::shelf_window(lib.db.clone(), shelf(), 0);
        if delta == 0 {
            assert_eq!(page.expect("at budget").items[0].title, title);
        } else {
            assert_eq!(page.expect_err("over budget"), "collection.limit");
        }
    }
}

#[test]
fn oversized_headings_are_rejected_without_fetching_chapter_text() {
    let lib = Library::new();
    let id = lib.add("Bounded", &[&"A".repeat(8193)]);
    assert_eq!(
        api::chapter_page(lib.db.clone(), chapters(Some(id)))
            .expect_err("reject invalid chapter page"),
        "collection.limit"
    );
}

#[test]
fn invalid_requests_and_read_only_previews_never_create_or_upgrade_a_library() {
    let lib = Library::new();
    let db = &lib.db;
    assert!(api::preview_category_rules(db.clone()).is_err());
    assert!(api::category_page(db.clone(), None, 0, 129).is_err());
    assert!(api::category_rule_page(db.clone(), 0, 0).is_err());
    assert!(api::annotation_page(db.clone(), None, None, false, 0, 129).is_err());
    assert!(api::quote_page(db.clone(), Some("x".repeat(16_385)), false, 0, 1).is_err());
    let mut q = chapters(Some(1));
    q.limit = 129;
    assert!(api::chapter_page(db.clone(), q).is_err());
    let mut q = shelf();
    q.limit = 129;
    assert!(api::shelf_window(db.clone(), q, 0).is_err());
    assert!(!std::path::Path::new(db).exists());
    let conn = rusqlite::Connection::open(db).expect("test open");
    conn.execute_batch("CREATE TABLE old(data); PRAGMA user_version=1;")
        .expect("test execute batch");
    drop(conn);
    let before = std::fs::read(db).expect("test read");
    assert!(api::preview_category_rules(db.clone()).is_err());
    assert_eq!(std::fs::read(db).expect("test read"), before);
}

#[test]
fn older_listening_position_needs_the_current_available_chapter() {
    let library = Library::new();
    let id = library.add("Voyage", &["First", "Repeat", "Repeat", "Last"]);
    let matches = |index, title: &str| {
        api::speech_legacy_matches(library.db.clone(), id, index, title.into()).expect("match")
    };
    assert_eq!(matches(0, "Voyage · First"), 1);
    assert_eq!(matches(3, "Voyage · First"), 0);
    assert_eq!(matches(4, "Voyage · Last"), 0);
    assert_eq!(matches(0, "Renamed · First"), 0);
    assert_eq!(matches(0, "Voyage · first"), 0);
    assert_eq!(matches(1, "Voyage · Repeat"), 2);
    assert_eq!(matches(2, "Voyage · Repeat"), 2);
    let conn = rusqlite::Connection::open(&library.db).expect("fixture");
    conn.execute(
        "UPDATE chapters SET available=0 WHERE book_id=? AND ordinal=1",
        [id],
    )
    .expect("removed copy");
    assert_eq!(matches(1, "Voyage · Repeat"), 0);
    assert_eq!(matches(2, "Voyage · Repeat"), 2);
    conn.execute("UPDATE books SET link_revision=1 WHERE id=?", [id])
        .expect("replaced source");
    assert_eq!(matches(0, "Voyage · First"), 0);
    conn.execute("UPDATE books SET link_revision=0 WHERE id=?", [id])
        .expect("reset fixture");
    assert_eq!(matches(0, "Voyage · First"), 1);
    conn.execute("DELETE FROM books WHERE id=?", [id])
        .expect("deleted book");
    assert_eq!(matches(0, "Voyage · First"), 0);
}

#[test]
fn older_listening_position_cannot_identify_a_truncated_heading() {
    let library = Library::new();
    let heading = "🌊".repeat(125);
    let id = library.add("ABC", &[&heading]);
    let matches = |title: String| {
        api::speech_legacy_matches(library.db.clone(), id, 0, title).expect("match")
    };
    let title = format!("ABC · {heading}");
    assert_eq!(title.encode_utf16().count(), 256);
    assert_eq!(matches(title.clone()), 0);
    assert_eq!(matches(format!("{title}X")), 0);
    assert_eq!(matches("x".repeat(1 << 20)), 0);
    let missing = library._dir.path().join("missing.sqlite3");
    let error = api::speech_legacy_matches(missing.display().to_string(), id, 0, title[..3].into())
        .expect_err("missing database");
    assert_eq!(error, "speech.storage");
    assert!(!missing.exists());
}
