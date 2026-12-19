use nextreader_engine::{
    api,
    data::health::scan,
    domain::linked::{LinkedChapter, LinkedDetails},
};
use rusqlite::{Connection, params};

fn fixture(count: u32) -> (tempfile::TempDir, String, u32) {
    let dir = tempfile::tempdir().expect("isolated library");
    let db = dir.path().join("library.db").display().to_string();
    let details = LinkedDetails {
        source_id: "health-test".into(),
        book_url: "https://books.example/book".into(),
        title: "Harbor".into(),
        author: "E. Rivers".into(),
        synopsis: String::new(),
        chapters: (0..count)
            .map(|index| LinkedChapter {
                title: format!("Chapter {}", index + 1),
                url: format!("https://books.example/book/{index}"),
            })
            .collect(),
    };
    let id = api::link_source_book(db.clone(), details)
        .expect("link test book")
        .id;
    (dir, db, id)
}

fn seed(db: &str, id: u32, bodies: &[&str]) {
    let mut conn = Connection::open(db).expect("open test library");
    let tx = conn.transaction().expect("transaction");
    for (index, body) in bodies.iter().enumerate() {
        tx.execute(
            "UPDATE chapters SET body=?,available=1 WHERE book_id=? AND ordinal=?",
            params![body, id, index as u32],
        )
        .expect("seed offline chapter");
    }
    tx.commit().expect("persist");
}

#[test]
fn scans_only_offline_text_and_reports_compact_repairable_findings() {
    let (_dir, db, id) = fixture(3);
    let empty = scan(&db, id, 0).expect("before downloading");
    assert_eq!(
        (
            empty.total_chapters,
            empty.missing_offline,
            empty.scanned_chapters
        ),
        (3, 3, 0)
    );
    assert!(empty.issues.is_empty() && empty.next_index.is_none());
    for (index, text) in [
        (
            0,
            "The harbor mist lifted slowly over the breakwater as the morning ferries sounded their horns across the dark winter water and Elena climbed the narrow stone steps.",
        ),
        (1, "404 Not Found"),
    ] {
        api::store_download(
            db.clone(),
            id,
            format!("https://books.example/book/{index}"),
            text.into(),
        )
        .expect("download");
    }
    let page = api::chapter_health(db.clone(), id, 0).expect("scan");
    assert_eq!(
        serde_json::to_value(&page).expect("wire"),
        serde_json::json!({
            "totalChapters":3,"missingOffline":1,"scannedChapters":2,"nextIndex":null,
            "issues":[{"index":1,"kind":"errorPage","title":"Chapter 2",
                "detail":"Looks like an HTTP or verification error page","canRepair":true}]
        })
    );
    assert!(api::read_chapter(db.clone(), id, 2).is_err());
    assert_eq!(
        api::list_books(db.clone()).expect("read library")[0].unread,
        3
    );
    assert!(scan(&db, id + 1, 0).is_err());
    assert_eq!(
        scan(&db, id, 3).expect("terminal cursor").scanned_chapters,
        0
    );
}

#[test]
fn real_local_import_reports_known_error_and_html_markers_without_offering_repairs() {
    let dir = tempfile::tempdir().expect("isolated local library");
    let db = dir.path().join("library.db").display().to_string();
    let path = dir.path().join("Local.txt");
    let problems = [
        "404 Not Found",
        "502 Bad Gateway",
        "503 Service Unavailable",
        "504 Gateway Timeout",
        "ACCESS DENIED",
        "Just a moment...",
        "Checking your browser",
        "Enable JavaScript and cookies",
        "Cloudflare Ray ID",
        "Attention Required! | Cloudflare",
        "<!doctype html>",
        "<html>",
        "<HEAD>",
        "<body>",
        "<script>",
        "<\u{feff}style>",
        "<\u{3000}div>",
        "<iframe>",
    ];
    let content = problems
        .iter()
        .enumerate()
        .map(|(index, body)| format!("Chapter {index}\n{body}\n"))
        .collect::<String>();
    std::fs::write(&path, content).expect("local novel");
    let book = api::import_file(db.clone(), path.display().to_string()).expect("import");
    let page = scan(&db, book.id, 0).expect("local scan");
    assert_eq!(page.scanned_chapters as usize, problems.len());
    assert_eq!(page.missing_offline, 0);
    assert_eq!(page.issues.len(), problems.len());
    for (index, issue) in page.issues.iter().enumerate() {
        assert_eq!(issue.index, index as u32);
        assert_eq!(issue.title, format!("Chapter {index}"));
        assert_eq!(issue.kind, if index < 10 { "errorPage" } else { "garbled" });
        assert!(!issue.can_repair);
        assert_eq!(
            api::read_chapter(db.clone(), book.id, issue.index)
                .expect("unchanged")
                .text,
            problems[index]
        );
    }
}

#[test]
fn issue_priority_and_unreadable_chapters_match_the_reader() {
    let (_dir, db, id) = fixture(9);
    seed(
        &db,
        id,
        &[
            "  \n\u{feff}\u{0085}\u{3000}",
            "Just a moment... Enable JavaScript and cookies to continue. <div>",
            "<!DOCTYPE html><html><body>broken</body></html>",
            "������ broken encoding <script>",
            "Too short.",
            "<  iFrAmE漢字",
            "must not leak",
            "<division> is plain text. It is not a div tag and should not trigger HTML detection.",
            "Reading an ordinary chapter without errors or HTML should preserve the original text.",
        ],
    );
    let sql = Connection::open(&db).expect("open");
    sql.execute(
        "DELETE FROM linked_chapters WHERE book_id=? AND ordinal IN (2,6)",
        [id],
    )
    .expect("local-only chapters");
    sql.execute(
        "UPDATE chapters SET body=CAST(x'FF' AS TEXT) WHERE book_id=? AND ordinal=6",
        [id],
    )
    .expect("damaged body");
    let page = scan(&db, id, 0).expect("scan");
    assert_eq!(page.scanned_chapters, 9);
    let issues = page
        .issues
        .iter()
        .map(|item| (item.index, item.kind.as_str(), item.can_repair))
        .collect::<Vec<_>>();
    assert_eq!(
        issues,
        [
            (0, "empty", true),
            (1, "errorPage", true),
            (2, "garbled", false),
            (3, "garbled", true),
            (4, "tooShort", true),
            (5, "garbled", true),
            (6, "empty", false)
        ]
    );
    assert_eq!(page.issues[0].detail, "Chapter has no readable text");
    assert_eq!(page.issues[2].detail, "Contains unparsed HTML markup");
    assert_eq!(
        page.issues[3].detail,
        "Contains 6 corrupted replacement characters"
    );
    assert_eq!(page.issues[4].detail, "2 words (9 characters)");
    assert_eq!(page.issues[6].detail, "Could not read offline chapter data");
}

#[test]
fn preserves_utf16_thresholds_for_short_errors_and_replacement_characters() {
    let (_dir, db, id) = fixture(9);
    let short = "🌊".repeat(29);
    let full = "🌊".repeat(30);
    let error = format!("access denied{}", "🌊".repeat(1193));
    let garbled = format!("�����{}a", "🌊".repeat(122));
    seed(
        &db,
        id,
        &[
            &short,
            &full,
            &"a ".repeat(20),
            &"a ".repeat(19),
            &error,
            &format!("{error}x"),
            &garbled,
            &format!("{garbled}x"),
            "🌊\u{feff}🐚\u{3000}abc",
        ],
    );
    let page = scan(&db, id, 0).expect("scan");
    assert_eq!(
        page.issues
            .iter()
            .map(|issue| issue.index)
            .collect::<Vec<_>>(),
        [0, 3, 4, 6, 8]
    );
    assert_eq!(page.issues[0].detail, "1 words (58 characters)");
    assert_eq!(page.issues[1].detail, "19 words (19 characters)");
    assert_eq!(page.issues[2].kind, "errorPage");
    assert_eq!(page.issues[3].kind, "garbled");
    assert_eq!(page.issues[4].detail, "3 words (7 characters)");
}

#[test]
fn page_cursor_skips_missing_entries_without_losing_or_repeating_issues() {
    let (_dir, db, id) = fixture(68);
    let sql = Connection::open(&db).expect("open");
    sql.execute("UPDATE chapters SET available=1, body='short' WHERE book_id=? AND ordinal NOT IN (6,65,67)",[id]).expect("downloads");
    let first = scan(&db, id, 0).expect("first");
    assert_eq!(
        (
            first.total_chapters,
            first.missing_offline,
            first.scanned_chapters
        ),
        (68, 3, 64)
    );
    assert_eq!(first.next_index, Some(66));
    assert_eq!(first.issues.len(), 64);
    assert_eq!(first.issues.last().expect("last in first page").index, 64);
    let last = scan(&db, id, first.next_index.expect("next")).expect("resume");
    assert_eq!(
        (
            last.total_chapters,
            last.missing_offline,
            last.scanned_chapters
        ),
        (68, 3, 1)
    );
    assert_eq!(last.issues[0].index, 66);
    assert_eq!(last.next_index, None);
    let exact = scan(&db, id, 1).expect("exactly one full page left");
    assert_eq!(exact.scanned_chapters, 64);
    assert_eq!(exact.next_index, None);
}

#[test]
fn byte_budget_returns_a_cursor_and_a_single_large_chapter_still_advances() {
    let (_dir, db, id) = fixture(4);
    seed(
        &db,
        id,
        &[
            &"a".repeat(1024 * 1024),
            &"b".repeat(1024 * 1024 + 1),
            &"c".repeat(2 * 1024 * 1024 + 1),
            "short",
        ],
    );
    for start in 0..3 {
        let page = scan(&db, id, start).expect("bounded scan");
        assert_eq!(page.scanned_chapters, 1);
        assert_eq!(page.next_index, Some(start + 1));
        assert!(page.issues.is_empty());
    }
    assert_eq!(scan(&db, id, 3).expect("final").issues[0].index, 3);
}
