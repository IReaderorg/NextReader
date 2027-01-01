use super::*;
use omnira_source_sdk::protocol::{ChapterItem, ChapterPage};

mod recovery;

#[test]
fn linked_illustrated_work_and_chapter_reopen_with_their_original_guest_keys() {
    use super::super::illustrated::work_key;
    use crate::api;
    use crate::domain::linked::LinkedDetails;

    let tmp = tempfile::tempdir().expect("tempdir");
    let db = tmp
        .path()
        .join("library.db")
        .to_str()
        .expect("db path")
        .to_owned();
    let origins = vec!["https://reader.example.org".to_string()];
    let book = format!("{}/.omnira/illustrated/v1/demo-series", origins[0]);
    let chapter = format!("{book}/chapter/1");
    let source = "demo.illustrated".to_string();
    let details = LinkedDetails {
        source_id: source.clone(),
        book_url: book.clone(),
        title: "Demo".into(),
        author: String::new(),
        synopsis: String::new(),
        genres: None,
        publication_status: None,
        chapters: vec![LinkedChapter {
            url: chapter.clone(),
            title: "One".into(),
            uploaded_at_ms: None,
        }],
    };
    api::add_source_book(db.clone(), details)
        .expect("add source book")
        .expect("saved book");
    api::release_idle_library(db.clone());
    let link = api::linked_catalog(db, source, book.clone(), Some(chapter.clone()))
        .expect("linked catalog")
        .expect("linked book");
    assert_eq!(link.ordinal, Some(0));
    assert_eq!(
        work_key(&book, &origins).expect("book work key"),
        "demo-series"
    );
    assert_eq!(
        work_key(&chapter, &origins).expect("chapter work key"),
        "demo-series/chapter/1"
    );
    assert!(work_key("file:///etc/passwd", &["https://other.example.org".into()]).is_err());
}

#[test]
fn publication_labels_preserve_known_states_and_ignore_other_source_text() {
    for (label, code) in [
        ("Ongoing", 1),
        (" completed ", 2),
        ("Licensed", 3),
        ("Publishing Finished", 4),
        ("Cancelled", 5),
        ("Hiatus", 6),
        ("On hiatus", 6),
    ] {
        assert_eq!(publication_status(Some(label)), Some(code));
    }
    for label in [
        None,
        Some(""),
        Some("not completed"),
        Some("unlicensed"),
        Some("Unknown"),
    ] {
        assert_eq!(publication_status(label), None);
    }
}

fn row(key: &str, title: &str) -> ChapterItem {
    ChapterItem {
        key: key.into(),
        title: title.into(),
        number: None,
        date_upload: None,
    }
}

#[test]
fn first_occurrence_wins_across_pages_even_with_an_empty_middle_page() {
    let chapters = collect_pages(|page| {
        let chapters = match page {
            1 => vec![row("a", "One"), row("a", "Ignore")],
            2 => vec![],
            3 => vec![row("a", "Changed"), row("b", "Two")],
            _ => panic!("read past terminal page"),
        };
        Ok(ChapterPage {
            chapters,
            has_next_page: page < 3,
        })
    })
    .expect("complete catalog");
    assert_eq!(chapters.len(), 2);
    assert_eq!(
        (chapters[0].url.as_str(), chapters[0].title.as_str()),
        ("a", "One")
    );
    assert_eq!(chapters[1].url, "b");
}

#[test]
fn an_incomplete_later_page_rejects_the_entire_catalog() {
    for interactive in [false, true] {
        let result = collect_pages(|page| match page {
            1 => Ok(ChapterPage {
                chapters: vec![row("first", "First")],
                has_next_page: true,
            }),
            2 => Err(execution_error("page.incomplete", &[], interactive)),
            _ => panic!("read past incomplete page"),
        });
        assert_eq!(result.expect_err("partial catalog"), INVALID);
    }
}

#[test]
fn last_page_must_be_terminal() {
    for continues in [true, false] {
        let mut pages = 0;
        let result = collect_pages(|number| {
            assert_eq!(number, pages + 1);
            pages += 1;
            Ok(ChapterPage {
                chapters: vec![row(&number.to_string(), "Title")],
                has_next_page: number < MAX_PAGES || continues,
            })
        });
        assert_eq!(pages, MAX_PAGES);
        if continues {
            assert_eq!(result.expect_err("never truncate"), LIMIT);
        } else {
            assert_eq!(result.expect("all pages").len(), MAX_PAGES as usize);
        }
    }
}

#[test]
fn chapter_count_individual_fields_and_aggregate_text_are_bounded() {
    let run = |entries| {
        let mut once = Some(entries);
        collect_pages(|_| {
            Ok(ChapterPage {
                chapters: once.take().expect("single page"),
                has_next_page: false,
            })
        })
    };
    assert_eq!(
        run((0..=MAX_CHAPTERS)
            .map(|id| row(&id.to_string(), "Title"))
            .collect())
        .expect_err("count"),
        LIMIT
    );
    assert_eq!(
        run(vec![row("k", &"t".repeat(2049))]).expect_err("heading"),
        LIMIT
    );
    assert_eq!(
        run(vec![row(&"x".repeat(4097), "Title")]).expect_err("key"),
        LIMIT
    );
    assert_eq!(run(vec![row("", "Title")]).expect_err("empty key"), INVALID);
    let title = "t".repeat(2048);
    assert_eq!(
        run((0..MAX_CHAPTERS)
            .map(|id| row(&id.to_string(), &title))
            .collect())
        .expect_err("total input"),
        LIMIT
    );
}

#[test]
fn only_an_approved_gui_challenge_can_contain_an_origin() {
    use omnira_source_host::webview::WEBVIEW_REQUIRED_MARKER;
    let origins = vec!["https://fixture.example.test".to_owned()];
    let marker = format!(
        r#"{WEBVIEW_REQUIRED_MARKER}{{"url":"https://fixture.example.test/check","timeout_ms":5000}}"#
    );
    let error = format!("sensitive-example {marker}");
    let visible = execution_error(&error, &origins, true);
    assert!(visible.starts_with(WEBVIEW_REQUIRED_MARKER));
    assert!(!visible.contains("sensitive-example"));
    assert_eq!(execution_error(&error, &origins, false), VERIFICATION);
    assert_eq!(execution_error(&error, &[], true), UNAVAILABLE);
    assert_eq!(
        execution_error("sensitive-example", &origins, true),
        UNAVAILABLE
    );
}
