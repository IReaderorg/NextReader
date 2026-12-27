use super::*;
use crate::data::sqlite::SqliteLibrary;

fn fixture() -> (tempfile::TempDir, SqliteLibrary) {
    let dir = tempfile::tempdir().expect("temporary library directory");
    let db = dir.path().join("recover.db").display().to_string();
    let store = SqliteLibrary::open(&db).expect("open fixture library");
    (dir, store)
}

fn document() -> Value {
    let book = "7|https://reader.example/book";
    let key = "https://reader.example/one";
    json!({
        "version":1,
        "books":[{"sourceId":7,"globalId":book,"key":"https://reader.example/book",
                  "title":"Synthetic title","author":"Test author","categories":["Sample"],
                  "coverUrl":"https://reader.example/art?token=private"}],
        "chapters":[
            {"globalId":"7|https://reader.example/two","bookGlobalId":book,
             "key":"https://reader.example/two","name":"Two","sourceOrder":2},
            {"globalId":"7|https://reader.example/one","bookGlobalId":book,
             "key":key,"name":"One","sourceOrder":1,"bookmark":true,"read":true,
             "content":json!([{"type":TEXT,"text":"Offline chapter"}]).to_string()}
        ],
        "progress":[{"bookGlobalId":book,"chapterKey":key,"progress":0.5,"lastRead":60000}]
    })
}

fn commit(
    conn: &mut Connection,
    value: &Value,
    options: &PersonalSelection,
) -> Result<RecoveryPlan, String> {
    let tx = conn.transaction().expect("begin transaction");
    let report = plan(&tx, value, options, true)?;
    tx.commit().expect("commit fixture transaction");
    Ok(report)
}

#[test]
fn recovery_scopes_tombstones_to_their_record_type() {
    for content in [false, true] {
        let (_dir, mut store) = fixture();
        let conn = store.connection();
        let options = PersonalSelection {
            content,
            ..Default::default()
        };
        let mut value = document();
        value["tombstones"] = json!([
            {"itemType":"CHAPTER","globalId":"7|https://reader.example/book"},
            {"itemType":"BOOK","globalId":"7|https://reader.example/one"},
            {"itemType":"CHAPTER","globalId":"7|https://reader.example/two"}
        ]);
        let preview = plan(conn, &value, &options, false).expect("preview recovery");
        assert_eq!((preview.added, preview.pending), (1, 0));
        let mut expanded = value.clone();
        expanded["tombstones"]
            .as_array_mut()
            .expect("markers")
            .pop();
        let additional = plan(conn, &expanded, &options, false).expect("preview both chapters");
        assert_ne!(preview.fingerprint, additional.fingerprint);
        commit(conn, &value, &options).expect("recover live rows");
        let projected = project(conn, &options).expect("project recovered rows");
        assert_eq!(
            projected["chapters"]
                .as_array()
                .expect("chapter rows")
                .len(),
            1
        );
        assert_eq!(
            projected["chapters"][0]["globalId"],
            value["chapters"][1]["globalId"]
        );
        assert_eq!(projected["chapters"][0]["bookmark"], true);
        let saved: (u32, f64, f64) = conn
            .query_row("SELECT chapter,progress,last_read FROM books", [], |row| {
                Ok((row.get(0)?, row.get(1)?, row.get(2)?))
            })
            .expect("persisted reading position");
        assert_eq!(saved, (0, 0.5, 60.0));
        if content {
            assert_eq!(projected["progress"][0]["lastRead"], 60000);
            assert_eq!(
                projected["progress"][0]["chapterGlobalId"],
                value["chapters"][1]["globalId"]
            );
        } else {
            // Metadata-only recovery preserves the position locally. Do not
            // publish progress until its chapter is available on this device.
            assert_eq!(projected["progress"], json!([]));
        }
    }
}

#[test]
fn preview_then_recover_keeps_ireader_identity_without_activating_sources() {
    let (_dir, mut store) = fixture();
    let conn = store.connection();
    let options = PersonalSelection {
        content: true,
        ..Default::default()
    };
    let value = document();
    let preview = plan(conn, &value, &options, false).expect("plan favorite recovery");
    assert_eq!(
        (preview.added, preview.pending, preview.unavailable),
        (1, 0, 1)
    );
    assert_eq!(preview.titles, ["Synthetic title"]);
    assert_eq!(
        conn.query_row("SELECT count(*) FROM books", [], |r| r.get::<_, u32>(0))
            .expect("read fixture row"),
        0
    );
    let imported = commit(conn, &value, &options).expect("commit fixture transaction");
    assert_eq!(preview.fingerprint, imported.fingerprint);
    let (book, cover): (u32, String) = conn
        .query_row("SELECT book_id,cover_url FROM legacy_books", [], |r| {
            Ok((r.get(0)?, r.get(1)?))
        })
        .expect("read fixture row");
    assert!(cover.is_empty());
    assert_eq!(
        book_key(conn, book).expect("get stable book identity"),
        "7|https://reader.example/book"
    );
    assert_eq!(
        conn.query_row("SELECT count(*) FROM linked_books", [], |r| r
            .get::<_, u32>(0))
            .expect("read fixture row"),
        0
    );
    assert_eq!(
        conn.query_row("SELECT body FROM chapters WHERE ordinal=0", [], |r| r
            .get::<_, String>(0))
            .expect("read fixture row"),
        "Offline chapter"
    );
    let projection = project(conn, &options).expect("project sync manifest");
    assert_eq!(
        projection["books"][0]["globalId"],
        value["books"][0]["globalId"]
    );
    assert_eq!(
        projection["chapters"][0]["globalId"],
        value["chapters"][1]["globalId"]
    );
    assert_eq!(projection["chapters"][0]["bookmark"], true);
    assert_eq!(projection["progress"][0]["lastRead"], 60000);
    assert!(!projection.to_string().contains("private"));
    assert!(!projection.to_string().contains("Offline chapter"));
    let repeat = commit(conn, &value, &options).expect("commit fixture transaction");
    assert_eq!((repeat.added, repeat.pending, repeat.duplicates), (0, 0, 1));
}

#[test]
fn metadata_only_stays_pending_and_cannot_be_promoted_by_a_second_recovery() {
    let (_dir, mut store) = fixture();
    let conn = store.connection();
    let options = PersonalSelection {
        chapters: false,
        ..Default::default()
    };
    let value = document();
    let preview = plan(conn, &value, &options, false).expect("plan favorite recovery");
    let shelved =
        plan(conn, &value, &PersonalSelection::default(), false).expect("plan favorite recovery");
    assert_ne!(preview.fingerprint, shelved.fingerprint);
    let first = commit(conn, &value, &options).expect("commit fixture transaction");
    assert_eq!((first.added, first.pending), (0, 1));
    let repeat =
        commit(conn, &value, &PersonalSelection::default()).expect("commit fixture transaction");
    assert_eq!((repeat.added, repeat.pending, repeat.duplicates), (0, 0, 1));
    assert!(
        conn.query_row("SELECT book_id IS NULL FROM legacy_books", [], |r| r
            .get::<_, bool>(0))
            .expect("read fixture row")
    );
}

#[test]
fn opt_out_omits_text_progress_flags_and_a_rollback_leaves_no_library_row() {
    let (_dir, mut store) = fixture();
    let conn = store.connection();
    let options = PersonalSelection {
        progress: false,
        ..Default::default()
    };
    let value = document();
    let tx = conn.transaction().expect("begin transaction");
    let result = plan(&tx, &value, &options, true).expect("plan favorite recovery");
    assert_eq!(result.unavailable, 2);
    assert_eq!(
        tx.query_row(
            "SELECT count(*) FROM chapters WHERE bookmarked OR was_read OR available OR body<>''",
            [],
            |r| r.get::<_, u32>(0)
        )
        .expect("read fixture row"),
        0
    );
    assert_eq!(
        tx.query_row("SELECT last_read FROM books", [], |r| r.get::<_, f64>(0))
            .expect("read fixture row"),
        0.0
    );
    tx.rollback().expect("roll back fixture transaction");
    assert_eq!(
        plan(conn, &value, &options, false)
            .expect("plan favorite recovery")
            .added,
        1
    );
}

#[test]
fn ignores_unsafe_local_deleted_nonfavorite_and_already_linked_records() {
    let (_dir, mut store) = fixture();
    let conn = store.connection();
    let mut value = document();
    let prefs = PersonalSelection::default();
    let disabled = PersonalSelection {
        books: false,
        ..prefs
    };
    assert!(matches!(plan(conn,&value,&disabled,false),Err(e) if e == INVALID));
    for (source, key) in [
        (0, "nr1-local"),
        (-200, "https://reader.example/file"),
        (7, "/relative"),
        (7, "https://reader.example/private?token=fake"),
        (7, "https://user:pass@reader.example/book"),
    ] {
        value["books"][0] = json!({"globalId":format!("{source}|{key}"),"sourceId":source,
            "key":key,"title":"Unsupported"});
        let result = plan(conn, &value, &prefs, false).expect("plan favorite recovery");
        assert_eq!((result.added, result.pending), (0, 0));
    }
    value = document();
    value["books"][0]["favorite"] = json!(false);
    assert_eq!(
        plan(conn, &value, &prefs, false)
            .expect("plan favorite recovery")
            .added,
        0
    );
    value = document();
    value["tombstones"] = json!([{"itemType":"BOOK","globalId":"7|https://reader.example/book"}]);
    assert_eq!(
        plan(conn, &value, &prefs, false)
            .expect("plan favorite recovery")
            .added,
        0
    );
    conn.execute_batch(
        "INSERT INTO books(digest,title,author,chapter_count) VALUES(zeroblob(32),'Local','Someone',1);
         INSERT INTO linked_books(book_id,source_id,book_url,synopsis)
             VALUES(last_insert_rowid(),'7','https://reader.example/book','');"
    ).expect("prepare test data");
    assert_eq!(
        commit(conn, &document(), &prefs)
            .expect("commit fixture transaction")
            .duplicates,
        1
    );
    assert_eq!(
        conn.query_row("SELECT title FROM books", [], |r| r.get::<_, String>(0))
            .expect("read fixture row"),
        "Local"
    );
}
