use super::*;
use crate::{
    data::{reading_rules, sqlite::SqliteLibrary},
    domain::{
        Chapter, Manuscript, import_book,
        reading_rules::{RuleKind, TermType, TextRule},
    },
};

fn rule(source: &str, book_id: Option<u32>) -> TextRule {
    TextRule {
        id: String::new(),
        kind: RuleKind::Glossary,
        source: source.into(),
        target: "Sea".into(),
        enabled: true,
        match_case: false,
        is_regex: false,
        book_id,
        term_type: TermType::Place,
        note: "Shore".into(),
    }
}
fn add_rule(db: &str, rule: TextRule) -> i64 {
    let revision = reading_rules::revision(db).expect("current rules");
    reading_rules::put(db, rule, revision)
        .expect("add rule")
        .revision
}
fn config(db: &str) -> i64 {
    sync_config::load(db, None).expect("settings").revision
}
fn upload(db: &str, revision: i64) -> Result<i64> {
    sync_reading_glossary(db, revision, config(db), AUTH.into())
}
fn book(db: &str) -> u32 {
    import_book(
        &mut SqliteLibrary::open(db).expect("library"),
        Manuscript {
            title: "Private title".into(),
            author: "author".into(),
            cover: None,
            chapters: vec![Chapter {
                title: "Opening".into(),
                text: "Never transmit chapter text".into(),
            }],
        },
    )
    .expect("book")
    .id
}

#[test]
fn approved_export_uses_authoritative_titles_and_includes_disabled_private_terms() {
    let lib = signed();
    let db = &lib.db;
    let book = book(db);
    add_rule(db, rule(" 海 ", None));
    add_rule(
        db,
        TextRule {
            kind: RuleKind::Replacement,
            ..rule("replacement", None)
        },
    );
    let rev = add_rule(
        db,
        TextRule {
            enabled: false,
            note: String::new(),
            term_type: TermType::Character,
            ..rule("海", Some(book))
        },
    );
    let (result, requests) = provider(AUTH, vec![json("")], || upload(db, rev));
    assert_eq!(result, Ok(2));
    assert_eq!(requests.len(), 1);
    let req = &requests[0];
    assert!(req.line.starts_with("POST /rest/v1/glossary_entries?"));
    bearer(req, SESSION);
    assert_eq!(query(req)["on_conflict"], "user_id,book_key,source_term");
    assert_eq!(
        req.headers["prefer"],
        "resolution=merge-duplicates,return=minimal"
    );
    assert_eq!(
        body(req),
        value!([
          {"user_id":USER,"book_key":"global","book_title":"Global","source_term":"海","target_term":"Sea","term_type":"place","notes":"Shore","is_public":false},
          {"user_id":USER,"book_key":format!("book-{book}"),"book_title":"Private title","source_term":"海","target_term":"Sea","term_type":"character","notes":"","is_public":false}
        ])
    );
    assert_eq!(reading_rules::revision(db).expect("preserved"), rev);
}

#[test]
fn empty_stale_duplicates_and_invalid_late_terms_stop_before_refresh_or_writes() {
    let lib = project();
    let db = &lib.db;
    save(db, Some(&session(AUTH, 1)));
    let config = config(db);
    let rev = reading_rules::revision(db).expect("empty");
    let ((), _) = provider(AUTH, vec![], || {
        assert_eq!(upload(db, rev), Ok(0));
        let current = add_rule(db, rule("海", None));
        assert_eq!(upload(db, rev).expect_err("rules changed"), STALE);
        assert_eq!(
            sync_reading_glossary(db, current, config + 1, AUTH.into())
                .expect_err("config changed"),
            STALE
        );
        for url in ["", OTHER, "https://auth.example/"] {
            assert_eq!(
                sync_reading_glossary(db, current, config, url.into()).expect_err("mismatch"),
                ORIGIN
            );
        }
        let last = add_rule(db, rule(" 海 ", None));
        assert_eq!(
            upload(db, last).expect_err("duplicate key"),
            "community.conflict"
        );
        reading_rules::reset(db, last).expect("reset");
        for i in 0..50 {
            add_rule(db, rule(&format!("valid-{i}"), None));
        }
        let last = add_rule(
            db,
            TextRule {
                note: "invalid\0value".into(),
                ..rule("later", None)
            },
        );
        assert_eq!(upload(db, last).expect_err("invalid note"), LIMIT);
    });
}

#[test]
fn batch_failures_report_partial_and_safe_retry_preserves_every_local_entry() {
    let lib = signed();
    let db = &lib.db;
    for i in 0..51 {
        add_rule(db, rule(&format!("item-{i}"), None));
    }
    let before = reading_rules::load(db).expect("before");
    let rev = before.revision;
    let (result, _) = provider(AUTH, vec![reply(429)], || upload(db, rev));
    assert_eq!(result.expect_err("first batch rejected"), BUSY);
    let (result, attempt) = provider(AUTH, vec![json(""), reply(503)], || upload(db, rev));
    assert_eq!(result.expect_err("second batch failed"), PARTIAL);
    assert_eq!(body(&attempt[0]).as_array().expect("batch").len(), 50);
    assert_eq!(body(&attempt[1]).as_array().expect("last").len(), 1);
    let (result, retry) = provider(AUTH, vec![json(""), json("")], || upload(db, rev));
    assert_eq!(result, Ok(51));
    assert_eq!(body(&attempt[0]), body(&retry[0]));
    let after = reading_rules::load(db).expect("preserved");
    assert_eq!(after.revision, rev);
    assert_eq!(after.rules, before.rules);
    let copy = db.clone();
    let (result, _) = provider_with(
        AUTH,
        vec![json("")],
        move || {
            add_rule(&copy, rule("edited", None));
        },
        || upload(db, rev),
    );
    assert_eq!(result.expect_err("edited while sending"), PARTIAL);
    assert_eq!(reading_rules::load(db).expect("edits").rules.len(), 52);
}

#[test]
fn a_book_renamed_during_session_refresh_is_never_uploaded_under_an_old_approval() {
    let lib = project();
    save(&lib.db, Some(&session(AUTH, 1)));
    let id = book(&lib.db);
    let revision = add_rule(&lib.db, rule("sea", Some(id)));
    let db = lib.db.clone();
    let (result, requests) = provider_with(
        AUTH,
        vec![grant()],
        move || {
            SqliteLibrary::open(&db)
                .expect("connection")
                .connection()
                .execute(
                    "UPDATE books SET title='New private title' WHERE id=?1",
                    [id],
                )
                .expect("rename");
        },
        || upload(&lib.db, revision),
    );
    assert_eq!(result.expect_err("renamed"), STALE);
    assert_eq!(
        reading_rules::revision(&lib.db).expect("same revision"),
        revision
    );
    assert!(requests[0].line.contains("grant_type=refresh_token"));
}

#[test]
fn changing_the_approved_project_during_an_accepted_write_reports_partial() {
    let lib = signed();
    let revision = add_rule(&lib.db, rule("海", None));
    let db = lib.db.clone();
    let settings = config(&db);
    let (result, _) = provider_with(
        AUTH,
        vec![json("")],
        move || {
            sync_config::project(&db, settings, OTHER.into(), Some("new-key".into()))
                .expect("change project");
        },
        || upload(&lib.db, revision),
    );
    assert_eq!(result.expect_err("accepted before project change"), PARTIAL);
}
