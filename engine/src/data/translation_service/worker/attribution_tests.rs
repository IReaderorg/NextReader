use super::{Connection, TranslationRecord, engine_id, translations};

#[test]
fn labels_match_ireader_without_disclosing_custom_endpoints() {
    assert_eq!(engine_id("openAi"), "openai (chatgpt)");
    assert_eq!(engine_id("ollama"), "ollama (local llm)");
    assert_eq!(engine_id("huggingFace"), "ai translation (no api key)");
    assert_ne!(engine_id("openAiCompatible"), engine_id("openAi"));
    assert_eq!(engine_id("https://custom.invalid"), "nextreader unknown");
}

#[test]
fn attribution_tracks_the_saved_revision_even_for_identical_replacements() {
    let mut db = Connection::open_in_memory().unwrap();
    db.execute_batch(
        "PRAGMA foreign_keys=ON;
         CREATE TABLE chapters(book_id INTEGER, ordinal INTEGER, PRIMARY KEY(book_id, ordinal));
         INSERT INTO chapters VALUES(7,3);",
    )
    .unwrap();
    db.execute_batch(include_str!("../../translations.sql")).unwrap();
    db.execute_batch(include_str!("../attribution.sql")).unwrap();
    let entry = TranslationRecord {
        book_id: 7,
        chapter_index: 3,
        title: "Chapter".into(),
        source_lang: "en".into(),
        target_lang: "es".into(),
        source_hash: "synthetic".into(),
        text: "Hola".into(),
        updated_at_ms: 10,
    };
    assert!(translations::store(&db, &entry, true).unwrap());
    let assign = "INSERT INTO translation_attribution VALUES(7,3,'google gemini','job',1)";
    db.execute(assign, []).unwrap();
    let attributed = |conn: &Connection| {
        conn.query_row("SELECT count(*) FROM translation_attribution", [], |row| {
            row.get::<_, u32>(0)
        }).unwrap()
    };
    assert!(!translations::store(&db, &entry, false).unwrap());
    assert_eq!(attributed(&db), 1);
    let tx = db.transaction().unwrap();
    assert!(translations::store(&tx, &entry, true).unwrap());
    assert_eq!(attributed(&tx), 0);
    tx.rollback().unwrap();
    assert_eq!(attributed(&db), 1);
    assert!(translations::store(&db, &entry, true).unwrap());
    assert_eq!(attributed(&db), 0);
    db.execute(assign, []).unwrap();
    db.execute("DELETE FROM saved_translations WHERE book_id=7", []).unwrap();
    assert_eq!(attributed(&db), 0);
}
