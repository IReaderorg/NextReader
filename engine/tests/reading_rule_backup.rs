use nextreader_engine::{
    api,
    data::restore::RestoreNoticeKind,
    domain::{
        Chapter,
        reading_preferences::ReadingServer,
        reading_rules::{RuleKind, TermType, TextRule},
    },
};

fn book(db: &str, title: &str) -> u32 {
    api::save_book(
        db.into(),
        title.into(),
        "Ana".into(),
        vec![Chapter {
            title: "Port".into(),
            text: "The last ferry.".into(),
        }],
    )
    .expect("book")
    .id
}
fn rules(db: &str) -> Vec<TextRule> {
    api::reading_preferences(db.into())
        .expect("preferences")
        .rules
}
fn put(db: &str, book_id: Option<u32>, source: &str, target: &str) {
    let revision = api::reading_preferences(db.into()).expect("prefs").revision;
    api::reading_rule_put(
        db.into(),
        TextRule {
            id: String::new(),
            kind: RuleKind::Replacement,
            source: source.into(),
            target: target.into(),
            book_id,
            term_type: TermType::Custom,
            match_case: false,
            is_regex: false,
            enabled: true,
            note: "Note".into(),
        },
        revision,
    )
    .expect("rule");
}
#[test]
fn portable_rules_follow_the_book_and_local_terms_win_on_repeat_restore() {
    let dir = tempfile::tempdir().expect("directory");
    let file = |name: &str| dir.path().join(name).display().to_string();
    let original = file("source.sqlite3");
    let db = file("target.sqlite3");
    let backup = file("portable.nrb");
    let id = book(&original, "Harbour");
    put(&original, None, "last", "final");
    put(&original, Some(id), "ferry", "boat");
    let revision = api::reading_preferences(original.clone())
        .expect("prefs")
        .revision;
    api::reading_server_set(
        original.clone(),
        Some(ReadingServer {
            endpoint: "https://example.org/translate".into(),
            source: "auto".into(),
            target: "fr".into(),
            provider: "libreTranslate".into(),
            model: String::new(),
            prompt: "Device local".into(),
            tuning: None,
        }),
        revision,
    )
    .expect("server");
    let data = api::backup_library(original.clone()).expect("backup");
    assert!(data.starts_with(b"NextReader\x1a\x0a"));
    std::fs::write(&backup, &data).expect("archive");
    let first = book(&db, "Another book");
    assert_eq!(id, first);
    put(&db, None, "LAST", "latest");
    let preview = api::restore_backup(db.clone(), backup.clone(), false).expect("preview");
    assert!(
        preview
            .warnings
            .iter()
            .any(|w| w.kind == RestoreNoticeKind::ReadingRules && w.count == 2)
    );
    assert_eq!(rules(&db).len(), 1);
    assert_eq!(api::list_books(db.clone()).expect("list").len(), 1);
    for _ in 0..2 {
        api::restore_backup(db.clone(), backup.clone(), true).expect("restore");
        let prefs = api::reading_preferences(db.clone()).expect("restored prefs");
        assert!(prefs.server.is_none());
        assert_eq!(prefs.rules.len(), 2);
        assert_eq!(prefs.rules[0].target, "latest");
        assert_eq!(prefs.rules[1].note, "Note");
        let other = prefs.rules[1].book_id.expect("remapped");
        assert_ne!(other, first);
        assert_eq!(
            api::read_chapter(db.clone(), other, 0).expect("book").text,
            "The last ferry."
        );
        assert_eq!(
            api::read_prepared_chapter(db.clone(), other, 0)
                .expect("prepared")
                .display
                .as_deref(),
            Some("The latest boat.")
        );
        assert_eq!(
            api::read_prepared_chapter(db.clone(), first, 0)
                .expect("unrelated")
                .display
                .as_deref(),
            Some("The latest ferry.")
        );
    }
}
#[test]
fn a_global_glossary_needs_no_books_and_a_corrupt_trailer_rolls_back() {
    let dir = tempfile::tempdir().expect("directory");
    let file = |name: &str| dir.path().join(name).display().to_string();
    let db = file("global.sqlite3");
    let dest = file("fresh.sqlite3");
    let path = file("terms.nrb");
    let revision = api::reading_preferences(db.clone())
        .expect("empty")
        .revision;
    api::reading_rule_put(
        db.clone(),
        TextRule {
            id: String::new(),
            kind: RuleKind::Glossary,
            source: "Moon".into(),
            target: "Luna".into(),
            book_id: None,
            term_type: TermType::Place,
            match_case: false,
            is_regex: false,
            enabled: true,
            note: "Keep".into(),
        },
        revision,
    )
    .expect("term");
    let data = api::backup_library(db.clone()).expect("backup");
    std::fs::write(&path, &data[..data.len() - 3]).expect("truncated file");
    assert!(api::restore_backup(dest.clone(), path.clone(), true).is_err());
    assert!(!std::path::Path::new(&dest).exists());
    std::fs::write(&path, &data).expect("whole file");
    api::restore_backup(dest.clone(), path.clone(), false).expect("preview");
    assert!(!std::path::Path::new(&dest).exists());
    api::restore_backup(dest.clone(), path, true).expect("restore");
    assert_eq!(rules(&dest), rules(&db));
}

#[test]
fn two_rule_scopes_cannot_claim_the_same_book_in_preview_or_restore() {
    use std::io::{Read, Write};
    let dir = tempfile::tempdir().expect("directory");
    let file = |name: &str| dir.path().join(name).display().to_string();
    let origin = file("library.db");
    let first = book(&origin, "Luna");
    let second = book(&origin, "Star");
    put(&origin, Some(first), "ferry", "boat");
    put(&origin, Some(second), "ferry", "ship");
    let archive = api::backup_library(origin).expect("backup");
    let (magic, body) = archive.split_at(b"NextReader\x1a\x0a".len());
    let mut bytes = Vec::new();
    flate2::read::GzDecoder::new(body)
        .read_to_end(&mut bytes)
        .expect("decode");
    let mut frames = Vec::new();
    let mut at = 0;
    while at < bytes.len() {
        let length = u32::from_le_bytes(bytes[at..at + 4].try_into().expect("length")) as usize;
        frames.push(at..at + 4 + length);
        at += 4 + length;
    }
    let frame = |needle: &[u8]| {
        frames
            .iter()
            .find(|r| {
                bytes[(*r).clone()]
                    .windows(needle.len())
                    .any(|s| s == needle)
            })
            .expect("book frame")
            .clone()
    };
    let one = frame(b"Luna");
    let two = frame(b"Star");
    let duplicate = bytes[one].to_vec();
    bytes.splice(two, duplicate);
    let mut zip = flate2::write::GzEncoder::new(magic.to_vec(), flate2::Compression::fast());
    zip.write_all(&bytes).expect("compress");
    let path = file("duplicate.nrb");
    std::fs::write(&path, zip.finish().expect("gzip")).expect("archive");
    for apply in [false, true] {
        let dest = file("dest.db");
        assert!(
            api::restore_backup(dest.clone(), path.clone(), apply).is_err(),
            "ambiguous scopes in apply={apply}"
        );
        assert!(!std::path::Path::new(&dest).exists());
    }
}

#[test]
fn remembered_models_survive_reopen_but_never_follow_a_book_to_another_library() {
    let dir = tempfile::tempdir().expect("directory");
    let file = |name: &str| dir.path().join(name).display().to_string();
    let db = file("original.sqlite3");
    book(&db, "Island");
    let choice = |provider: &str, endpoint: &str, model: &str| ReadingServer {
        provider: provider.into(),
        endpoint: endpoint.into(),
        source: "auto".into(),
        target: "fr".into(),
        model: model.into(),
        prompt: "Do not move this prompt".into(),
        tuning: None,
    };
    let before = api::reading_preferences(db.clone()).expect("initial preferences");
    let a = choice("openAi", "https://api.openai.com", "first");
    let b = choice(
        "gemini",
        "https://generativelanguage.googleapis.com",
        "second",
    );
    let first = api::reading_server_set(db.clone(), Some(a.clone()), before.revision)
        .expect("first choice");
    assert!(api::reading_server_set(db.clone(), Some(b.clone()), before.revision).is_err());
    let saved = api::reading_server_set(db.clone(), Some(b), first.revision).expect("switch");
    assert_eq!(saved.saved_models.len(), 2);
    let next = ReadingServer {
        model: "updated".into(),
        ..a
    };
    api::reading_server_set(db.clone(), Some(next), saved.revision).expect("replace one");
    let prefs = api::reading_preferences(db.clone()).expect("reopen");
    assert_eq!(prefs.saved_models.len(), 2);
    assert!(
        prefs
            .saved_models
            .iter()
            .any(|v| v.provider == "openAi" && v.model == "updated")
    );
    assert!(
        prefs
            .saved_models
            .iter()
            .any(|v| v.provider == "gemini" && v.model == "second")
    );
    let choices = serde_json::to_string(&prefs.saved_models).expect("choice contract");
    assert!(!choices.contains("prompt"));
    let backup = file("private.nrb");
    std::fs::write(&backup, api::backup_library(db.clone()).expect("backup")).expect("file");
    let other = file("other.sqlite3");
    api::restore_backup(other.clone(), backup, true).expect("restore");
    let restored = api::reading_preferences(other).expect("restored");
    assert!(restored.server.is_none());
    assert!(restored.saved_models.is_empty());
    let removed = api::reading_server_set(db, None, prefs.revision).expect("forget settings");
    assert!(removed.server.is_none());
    assert!(removed.saved_models.is_empty());
}
