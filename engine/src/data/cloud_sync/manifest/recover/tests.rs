use super::*;
use crate::data::sqlite::SqliteLibrary;

fn fixture() -> (tempfile::TempDir,SqliteLibrary) {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("recover.db").display().to_string();
    let store = SqliteLibrary::open(&db).unwrap();
    (dir,store)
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

fn commit(conn:&mut Connection, value:&Value, options:&PersonalSelection) -> Result<RecoveryPlan,String> {
    let tx = conn.transaction().unwrap();
    let report = plan(&tx,value,options,true)?;
    tx.commit().unwrap();
    Ok(report)
}

#[test]
fn preview_then_recover_keeps_ireader_identity_without_activating_sources() {
    let (_dir,mut store) = fixture();
    let conn = store.connection();
    let options = PersonalSelection {content:true,..Default::default()};
    let value = document();
    let preview = plan(conn,&value,&options,false).unwrap();
    assert_eq!((preview.added,preview.pending,preview.unavailable),(1,0,1));
    assert_eq!(preview.titles,["Synthetic title"]);
    assert_eq!(conn.query_row("SELECT count(*) FROM books",[],|r| r.get::<_,u32>(0)).unwrap(),0);
    let imported = commit(conn,&value,&options).unwrap();
    assert_eq!(preview.fingerprint,imported.fingerprint);
    let (book,cover): (u32,String) = conn.query_row(
        "SELECT book_id,cover_url FROM legacy_books",[],|r| Ok((r.get(0)?,r.get(1)?))
    ).unwrap();
    assert!(cover.is_empty());
    assert_eq!(book_key(conn,book).unwrap(),"7|https://reader.example/book");
    assert_eq!(conn.query_row(
        "SELECT count(*) FROM linked_books",[],|r| r.get::<_,u32>(0)
    ).unwrap(),0);
    assert_eq!(conn.query_row(
        "SELECT body FROM chapters WHERE ordinal=0",[],|r| r.get::<_,String>(0)
    ).unwrap(),"Offline chapter");
    let projection = project(conn,&options).unwrap();
    assert_eq!(projection["books"][0]["globalId"],value["books"][0]["globalId"]);
    assert_eq!(projection["chapters"][0]["globalId"],value["chapters"][1]["globalId"]);
    assert_eq!(projection["chapters"][0]["bookmark"],true);
    assert_eq!(projection["progress"][0]["lastRead"],60000);
    assert!(!projection.to_string().contains("private"));
    assert!(!projection.to_string().contains("Offline chapter"));
    let repeat = commit(conn,&value,&options).unwrap();
    assert_eq!((repeat.added,repeat.pending,repeat.duplicates),(0,0,1));
}

#[test]
fn metadata_only_stays_pending_and_cannot_be_promoted_by_a_second_recovery() {
    let (_dir,mut store) = fixture();
    let conn = store.connection();
    let options = PersonalSelection {chapters:false,..Default::default()};
    let value = document();
    let preview = plan(conn,&value,&options,false).unwrap();
    let shelved = plan(conn,&value,&PersonalSelection::default(),false).unwrap();
    assert_ne!(preview.fingerprint,shelved.fingerprint);
    let first = commit(conn,&value,&options).unwrap();
    assert_eq!((first.added,first.pending),(0,1));
    let repeat = commit(conn,&value,&PersonalSelection::default()).unwrap();
    assert_eq!((repeat.added,repeat.pending,repeat.duplicates),(0,0,1));
    assert!(conn.query_row("SELECT book_id IS NULL FROM legacy_books",[],|r| r.get::<_,bool>(0)).unwrap());
}

#[test]
fn opt_out_omits_text_progress_flags_and_a_rollback_leaves_no_library_row() {
    let (_dir,mut store) = fixture();
    let conn = store.connection();
    let options = PersonalSelection {progress:false,..Default::default()};
    let value = document();
    let tx = conn.transaction().unwrap();
    let result = plan(&tx,&value,&options,true).unwrap();
    assert_eq!(result.unavailable,2);
    assert_eq!(tx.query_row(
        "SELECT count(*) FROM chapters WHERE bookmarked OR was_read OR available OR body<>''",
        [],|r| r.get::<_,u32>(0)
    ).unwrap(),0);
    assert_eq!(tx.query_row("SELECT last_read FROM books",[],|r| r.get::<_,f64>(0)).unwrap(),0.0);
    tx.rollback().unwrap();
    assert_eq!(plan(conn,&value,&options,false).unwrap().added,1);
}

#[test]
fn ignores_unsafe_local_deleted_nonfavorite_and_already_linked_records() {
    let (_dir,mut store) = fixture();
    let conn = store.connection();
    let mut value = document();
    let prefs = PersonalSelection::default();
    let disabled = PersonalSelection {books:false,..prefs};
    assert!(matches!(plan(conn,&value,&disabled,false),Err(e) if e == INVALID));
    for (source,key) in [
        (0,"nr1-local"),(-200,"https://reader.example/file"),(7,"/relative"),
        (7,"https://reader.example/private?token=fake"),(7,"https://user:pass@reader.example/book"),
    ] {
        value["books"][0] = json!({"globalId":format!("{source}|{key}"),"sourceId":source,
            "key":key,"title":"Unsupported"});
        let result = plan(conn,&value,&prefs,false).unwrap();
        assert_eq!((result.added,result.pending),(0,0));
    }
    value = document();
    value["books"][0]["favorite"] = json!(false);
    assert_eq!(plan(conn,&value,&prefs,false).unwrap().added,0);
    value = document();
    value["tombstones"] = json!([{"itemType":"BOOK","globalId":"7|https://reader.example/book"}]);
    assert_eq!(plan(conn,&value,&prefs,false).unwrap().added,0);
    conn.execute_batch(
        "INSERT INTO books(digest,title,author,chapter_count) VALUES(zeroblob(32),'Local','Someone',1);
         INSERT INTO linked_books(book_id,source_id,book_url,synopsis)
             VALUES(last_insert_rowid(),'7','https://reader.example/book','');"
    ).unwrap();
    assert_eq!(commit(conn,&document(),&prefs).unwrap().duplicates,1);
    assert_eq!(conn.query_row("SELECT title FROM books",[],|r| r.get::<_,String>(0)).unwrap(),"Local");
}
