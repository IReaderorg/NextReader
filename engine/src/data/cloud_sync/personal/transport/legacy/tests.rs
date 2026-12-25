use super::*;

fn row(id: &str, time: i64) -> Row {
    let data = json!([{
        "user_id":"account","book_id":id,"book_url":format!("/books/{id}"),
        "source_id":-9,"title":id,"last_read":time,"favorite":false,
        "genres":"Fantasy,Adventure","chapter_body":"not portable","email":"private"
    }]);
    page(200, &serde_json::to_vec(&data).expect("fixture"), true)
        .expect("page")
        .pop()
        .expect("row")
}

#[test]
fn fallback_is_stable_and_only_projects_book_metadata() {
    let mut books = Books::default();
    books.push("account", row("z", 300)).expect("z");
    books.push("account", row("a", 220)).expect("a");
    let result = books.finish().expect("document");
    assert!(result.version.is_none());
    let document = result.document;
    assert_eq!(document["timestamp"], 300);
    assert_eq!(document["deviceId"], "supabase-remote");
    assert_eq!(
        document["books"][0],
        json!({
            "globalId":"-9|/books/a","sourceId":-9,"key":"/books/a","title":"a",
            "author":"","description":"","genres":["Fantasy","Adventure"],"status":0,
            "coverUrl":"","favorite":false,"lastModified":220,"categories":[],
            "downloadedChapterCount":0
        })
    );
    assert_eq!(document["progress"], json!([]));
    assert_eq!(document["tombstones"], json!([]));
}

#[test]
fn only_absent_optional_table_on_first_page_is_empty() {
    let missing = br#"{"code":"PGRST205"}"#;
    assert!(
        page(404, missing, true)
            .expect("no optional table")
            .is_empty()
    );
    assert!(page(404, missing, false).is_err());
    assert!(page(404, b"{}", true).is_err());
    assert!(page(401, missing, true).is_err());
    assert!(page(403, missing, true).is_err());
    assert!(page(500, b"[]", true).is_err());
    let mut books = Books::default();
    assert_eq!(
        books
            .push("other", row("a", 1))
            .expect_err("reject invalid request to accept legacy book"),
        ACCOUNT
    );
    assert_eq!(
        books
            .push("account", row("a", -1))
            .expect_err("reject invalid request to accept legacy book"),
        INVALID
    );
    books.push("account", row("a", 1)).expect("first");
    assert_eq!(
        books
            .push("account", row("a", 2))
            .expect_err("reject invalid request to accept legacy book"),
        CONFLICT
    );
}
