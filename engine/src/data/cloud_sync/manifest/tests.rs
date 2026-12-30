use super::*;
use crate::{api, domain::Chapter};

fn fixture() -> (tempfile::TempDir, Connection, u32) {
    let dir = tempfile::tempdir().expect("temporary library directory");
    let db = dir.path().join("manifest.db").display().to_string();
    let id = api::save_book(
        db.clone(),
        "Synthetic title".into(),
        "Example author".into(),
        vec![
            Chapter {
                title: "Opening".into(),
                text: "Original text".into(),
            },
            Chapter {
                title: "Ending".into(),
                text: "Second text".into(),
            },
        ],
    )
    .expect("save book")
    .id;
    let conn = Connection::open(db).expect("open fixture library");
    conn.execute(
        "UPDATE books SET chapter=0,progress=0.25,last_read=42 WHERE id=?1",
        [id],
    )
    .expect("change fixture rows");
    (dir, conn, id)
}

fn link(conn: &Connection, id: u32, source: &str, url: &str, first: &str) {
    conn.execute(
        "INSERT INTO linked_books(book_id,source_id,book_url,synopsis) VALUES(?1,?2,?3,'Summary')",
        params![id, source, url],
    )
    .expect("change fixture rows");
    conn.execute(
        "INSERT INTO linked_chapters(book_id,ordinal,chapter_url) VALUES(?1,0,?2),(?1,1,?3)",
        params![id, first, "https://reader.example/ending"],
    )
    .expect("change fixture rows");
}

fn position(conn: &Connection, id: u32) -> (u32, f64, i64) {
    conn.query_row(
        "SELECT chapter,progress,CAST(round(last_read*1000) AS INTEGER) FROM books WHERE id=?1",
        [id],
        |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
    )
    .expect("read fixture row")
}

fn import(
    conn: &mut Connection,
    value: &Value,
    options: &PersonalSelection,
) -> Result<u32, String> {
    let tx = conn.transaction().expect("begin transaction");
    let count = apply(&tx, value, options)?;
    tx.commit().expect("commit fixture transaction");
    Ok(count)
}

#[test]
fn progress_only_excludes_titles_text_and_unselected_metadata() {
    let (_dir, conn, id) = fixture();
    let prefs = PersonalSelection {
        books: false,
        chapters: false,
        ..Default::default()
    };
    let value = project(&conn, &prefs).expect("project sync manifest");
    assert_eq!(value.as_object().expect("JSON object").len(), 2);
    assert!(value["readingStats"].is_object());
    assert_eq!(
        value["progress"][0]["bookGlobalId"],
        book_key(&conn, id).expect("get stable book identity")
    );
    assert_eq!(value["progress"][0]["lastRead"], 42_000);
    assert_eq!(value["progress"][0]["progress"], 0.25);
    let encoded = value.to_string();
    for phrase in [
        "Synthetic title",
        "Example author",
        "Opening",
        "Original text",
        "Second text",
    ] {
        assert!(!encoded.contains(phrase));
    }
    let full = project(
        &conn,
        &PersonalSelection {
            content: true,
            ..Default::default()
        },
    )
    .expect("project sync manifest");
    assert!(!full.to_string().contains("Original text"));
    assert_eq!(
        full["chapters"][0]["globalId"],
        value["progress"][0]["chapterGlobalId"]
    );
}

#[test]
fn credential_bearing_urls_and_unmapped_installations_use_stable_opaque_keys() {
    for (source, book, chapter) in [
        (
            "7",
            "https://reader.example/book?signature=private",
            "https://reader.example/ch?token=private",
        ),
        (
            "7",
            "https://user:private@reader.example/book",
            "https://reader.example/ch",
        ),
        (
            "custom.reader",
            "https://reader.example/private",
            "https://reader.example/chapters/private",
        ),
    ] {
        let (_dir, conn, id) = fixture();
        link(&conn, id, source, book, chapter);
        let prefs = PersonalSelection::default();
        let data = project(&conn, &prefs).expect("project sync manifest");
        let key = book_key(&conn, id).expect("get stable book identity");
        assert!(key.starts_with("0|nr1-"));
        assert_eq!(data["books"][0]["globalId"], key);
        assert_eq!(data["books"][0]["sourceId"], 0);
        assert!(!data.to_string().contains("private"));
        assert!(!data.to_string().contains("reader.example"));
        conn.execute("UPDATE books SET title='Renamed' WHERE id=?1", [id])
            .expect("change fixture rows");
        assert_eq!(book_key(&conn, id).expect("get stable book identity"), key);
        assert_eq!(
            project(&conn, &prefs).expect("project sync manifest")["chapters"],
            data["chapters"]
        );
    }
}

#[test]
fn linked_identity_and_exact_chapter_required_even_if_book_title_matches() {
    let (_dir, mut conn, id) = fixture();
    link(
        &conn,
        id,
        "7",
        "https://reader.example/book",
        "https://reader.example/opening",
    );
    let prefs = PersonalSelection::default();
    let local = project(&conn, &prefs).expect("project sync manifest");
    assert_eq!(
        book_key(&conn, id).expect("get stable book identity"),
        "7|https://reader.example/book"
    );
    assert_eq!(
        local["chapters"][0]["globalId"],
        "7|https://reader.example/opening"
    );
    let mut wrong = local.clone();
    wrong["chapters"][0]["read"] = json!(true);
    wrong["chapters"][0]["bookGlobalId"] = json!("7|https://reader.example/other");
    wrong["progress"][0]["lastRead"] = json!(51_000);
    wrong["progress"][0]["chapterGlobalId"] = json!("7|https://reader.example/other");
    wrong["progress"][0]["chapterKey"] = json!("https://reader.example/other");
    assert_eq!(
        import(&mut conn, &wrong, &prefs).expect("import sync manifest"),
        0
    );
    assert_eq!(position(&conn, id), (0, 0.25, 42_000));
    let mut mismatch = local;
    mismatch["books"][0]["sourceId"] = json!(9);
    assert_eq!(
        import(&mut conn, &mismatch, &prefs)
            .expect_err("reject invalid request to import sync manifest"),
        CONFLICT
    );
    assert_eq!(position(&conn, id), (0, 0.25, 42_000));
}

#[test]
fn pending_and_failed_progress_hold_the_local_position_until_the_queue_is_released() {
    use crate::data::cloud_sync;

    let (_dir, mut conn, id) = fixture();
    let db = conn.path().expect("fixture path").to_owned();
    let initial = cloud_sync::load(&db, "test".into()).expect("local device");
    let queued = cloud_sync::enqueue_snapshot(&db, initial.revision).expect("queue current page");
    assert_eq!(queued.queue.len(), 1);
    let prefs = PersonalSelection::default();
    let mut remote = project(&conn, &prefs).expect("project local edition");
    remote["chapters"][0]["bookmark"] = json!(true);
    remote["progress"][0]["lastRead"] = json!(60_000);
    remote["progress"][0]["progress"] = json!(0.9);

    for failed in [false, true] {
        if failed {
            conn.execute(
                "UPDATE cloud_changes SET attempts=1,failure='network' WHERE book_id=?",
                [id],
            )
            .expect("retain failed upload");
        }
        let before = cloud_sync::status(&db).expect("pending selection");
        assert_eq!(
            import(&mut conn, &remote, &prefs).expect_err("pending local write"),
            CONFLICT
        );
        assert_eq!(position(&conn, id), (0, 0.25, 42_000));
        assert_eq!(
            project(&conn, &prefs).expect("rollback")["chapters"][0]["bookmark"],
            false
        );
        let after = cloud_sync::status(&db).expect("inspect retry");
        assert_eq!(after.queue, before.queue);
        assert_eq!(after.revision, before.revision);
    }
    cloud_sync::reset(&db, queued.revision).expect("explicitly clear queued sync");
    assert_eq!(import(&mut conn, &remote, &prefs).expect("retry"), 2);
    assert_eq!(position(&conn, id), (0, 0.9, 60_000));
    assert_eq!(import(&mut conn, &remote, &prefs).expect("repeat"), 0);
}

#[test]
fn old_manifest_progress_uses_newest_available_chapter_and_is_repeatable() {
    let (_dir, mut conn, id) = fixture();
    let prefs = PersonalSelection::default();
    let local = project(&conn, &prefs).expect("project sync manifest");
    let key = &local["books"][0]["globalId"];
    let remote = json!({
        "progress":[
            {"bookGlobalId":key,"chapterKey":local["chapters"][1]["key"],"progress":0.5,"lastRead":60_000},
            {"bookGlobalId":key,"chapterKey":local["chapters"][0]["key"],"progress":0.9,"lastRead":48_000}
        ],
        "readingStats":{"minutes":9999,"streak":80,"chapters":404}
    });
    let off = PersonalSelection {
        progress: false,
        ..prefs
    };
    assert_eq!(
        import(&mut conn, &remote, &off).expect("import sync manifest"),
        0
    );
    assert_eq!(position(&conn, id), (0, 0.25, 42_000));
    assert_eq!(
        import(&mut conn, &remote, &prefs).expect("import sync manifest"),
        1
    );
    assert_eq!(position(&conn, id), (1, 0.5, 60_000));
    assert_eq!(
        import(&mut conn, &remote, &prefs).expect("import sync manifest"),
        0
    );
    let repeat = project(&conn, &prefs).expect("project sync manifest");
    assert_eq!(repeat["readingStats"]["minutes"], 0);
}

#[test]
fn additive_flags_and_memberships_preserve_local_content_and_skip_unsupported_pages() {
    let (_dir, mut conn, id) = fixture();
    link(
        &conn,
        id,
        "7",
        "https://reader.example/book",
        "https://reader.example/opening",
    );
    conn.execute("INSERT INTO categories(name) VALUES('Local shelf')", [])
        .expect("change fixture rows");
    conn.execute(
        "UPDATE chapters SET bookmarked=1 WHERE book_id=?1 AND ordinal=0",
        [id],
    )
    .expect("change fixture rows");
    conn.execute(
        "UPDATE chapters SET body='',available=0 WHERE book_id=?1 AND ordinal=1",
        [id],
    )
    .expect("change fixture rows");
    let prefs = PersonalSelection::default();
    let content = PersonalSelection {
        content: true,
        ..prefs
    };
    let mut remote = project(&conn, &prefs).expect("project sync manifest");
    assert!(!remote.to_string().contains("Original text"));
    let rich = project(&conn, &content).expect("project sync manifest");
    let exported: Value = serde_json::from_str(
        rich["chapters"][0]["content"]
            .as_str()
            .expect("JSON string"),
    )
    .expect("decode JSON");
    assert_eq!(
        exported,
        json!([{"type":"ireader.core.source.model.Text","text":"Original text"}])
    );
    remote["books"][0]["categories"] = json!(["Local shelf", "Missing"]);
    remote["chapters"][0]["read"] = json!(true);
    remote["chapters"][0]["bookmark"] = json!(false);
    remote["chapters"][0]["content"] =
        json!(json!([{"type":TEXT,"text":"Replacement"}]).to_string());
    remote["chapters"][1]["content"] =
        json!(json!([{"type":TEXT,"text":"A"},{"type":TEXT,"text":"B"}]).to_string());
    assert_eq!(
        import(&mut conn, &remote, &prefs).expect("import sync manifest"),
        2
    );
    let after = project(&conn, &prefs).expect("project sync manifest");
    assert_eq!(after["books"][0]["categories"], json!(["Local shelf"]));
    assert_eq!(after["chapters"][0]["read"], true);
    assert_eq!(after["chapters"][0]["bookmark"], true);
    let mut image = remote.clone();
    image["chapters"][1]["content"] =
        json!(json!([
        {"type":"ireader.core.source.model.ImageUrl","url":"https://reader.example/untrusted"}
    ]).to_string());
    assert_eq!(
        import(&mut conn, &image, &content).expect("import sync manifest"),
        0
    );
    assert_eq!(
        import(&mut conn, &remote, &content).expect("import sync manifest"),
        1
    );
    assert_eq!(
        import(&mut conn, &remote, &content).expect("import sync manifest"),
        0
    );
    let bodies: Vec<String> = conn
        .prepare("SELECT body FROM chapters WHERE book_id=?1 ORDER BY ordinal")
        .expect("prepare query")
        .query_map([id], |row| row.get(0))
        .expect("read query rows")
        .collect::<rusqlite::Result<_>>()
        .expect("collect fixture rows");
    assert_eq!(bodies, ["Original text", "A\n\nB"]);
}

#[test]
fn late_conflict_rolls_back_flags_and_tombstones_prevent_changes() {
    let (_dir, mut conn, id) = fixture();
    let prefs = PersonalSelection::default();
    let mut remote = project(&conn, &prefs).expect("project sync manifest");
    remote["chapters"][0]["bookmark"] = json!(true);
    remote["chapters"][1]["key"] = json!("not-the-linked-key");
    assert_eq!(
        import(&mut conn, &remote, &prefs)
            .expect_err("reject invalid request to import sync manifest"),
        CONFLICT
    );
    assert_eq!(
        project(&conn, &prefs).expect("project sync manifest")["chapters"][0]["bookmark"],
        false
    );
    remote["tombstones"] = json!([{"itemType":"BOOK","globalId":book_key(&conn,id).expect("get stable book identity"),"deletedAt":700}]);
    assert_eq!(
        import(&mut conn, &remote, &prefs).expect("import sync manifest"),
        0
    );
    assert_eq!(position(&conn, id), (0, 0.25, 42_000));
}

#[test]
fn malformed_versions_and_oversized_manifests_do_not_mutate_books() {
    let (_dir, mut conn, id) = fixture();
    let prefs = PersonalSelection::default();
    for bad in [json!({"version":2}), json!({"books":{}}), json!([])] {
        assert_eq!(
            import(&mut conn, &bad, &prefs)
                .expect_err("reject invalid request to import sync manifest"),
            INVALID
        );
    }
    let oversized = json!({"chapters":vec![Value::Null;10_001]});
    assert_eq!(
        import(&mut conn, &oversized, &prefs)
            .expect_err("reject invalid request to import sync manifest"),
        LIMIT
    );
    let large_field = Value::String("x".repeat(BYTES));
    assert_eq!(
        import(&mut conn, &large_field, &prefs)
            .expect_err("reject invalid request to import sync manifest"),
        LIMIT
    );
    assert_eq!(position(&conn, id), (0, 0.25, 42_000));
}
