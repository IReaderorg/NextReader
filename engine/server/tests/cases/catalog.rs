//! Library projections and guarded refreshes through the real loopback RPC transport.
use super::{TestServer, queue_book, rpc_err, rpc_ok, translation_book};
use serde_json::json;

#[test]
fn chapter_image_reads_are_revision_bound_without_creating_data_or_progress() {
    let server = TestServer::start();
    let addr = server.addr();
    let id = rpc_ok(
        addr,
        "save_book",
        json!({"title":"Test","author":"Fixture","chapters":[{"title":"Local","text":"Plain chapter"}]}),
    )["id"].clone();
    let read = || rpc_ok(addr, "read_prepared_chapter", json!({"id":id,"index":0}));
    let before = read();
    assert!(before.get("images").is_none());
    let fetch = |revision: &str| {
        rpc_err(
            addr,
            "read_chapter_image",
            json!({
                "db":"ignored", "id":id, "index":0, "sequence":0, "revision":revision
            }),
        )
    };
    assert_eq!(fetch("private input"), "collection.invalid");
    assert_eq!(fetch(&"4".repeat(64)), "collection.unavailable");
    assert_eq!(read(), before);
}

#[test]
fn prepared_reads_pin_progress_and_reject_an_older_reader_after_another_client_saves() {
    let server = TestServer::start();
    let addr = server.addr();
    let book = rpc_ok(
        addr,
        "save_book",
        json!({
            "title":"Test","author":"Fixture","chapters":[
                {"title":"First","text":"Private opening."},{"title":"Last","text":"Private closing."}
            ]
        }),
    );
    let id = &book["id"];
    let chapter = rpc_ok(addr, "read_prepared_chapter", json!({"id":id,"index":0}));
    let original = &chapter["position"];
    assert_eq!(original["chapter"], 0);
    assert_eq!(original["lastRead"], 0.0);
    assert_eq!(
        original["revision"]
            .as_str()
            .expect("opaque revision")
            .len(),
        64
    );
    assert_eq!(rpc_ok(addr, "reader_position", json!({"id":id})), *original);
    // The existing v1 client can still save a position.
    rpc_ok(
        addr,
        "set_position",
        json!({"id":id,"index":1,"progress":0.625}),
    );
    let save = |revision: &serde_json::Value| {
        json!({
            "db":"ignored", "id":id, "index":0, "progress":1.0, "expectedRevision":revision
        })
    };
    let stale = rpc_ok(addr, "set_position_checked", save(&original["revision"]));
    assert_eq!(stale["saved"], false);
    assert_eq!(stale["current"]["chapter"], 1);
    assert_eq!(stale["current"]["progress"], 0.625);
    for field in ["title", "author", "text", "digest", "url", "operationId"] {
        assert!(stale["current"].get(field).is_none());
    }
    let saved = rpc_ok(
        addr,
        "set_position_checked",
        save(&stale["current"]["revision"]),
    );
    assert_eq!(saved["saved"], true);
    assert_eq!(saved["current"]["progress"], 1.0);
    assert_eq!(
        saved["current"],
        rpc_ok(addr, "reader_position", json!({"id":id}))
    );
    assert_eq!(
        rpc_err(addr, "set_position_checked", save(&json!("private detail"))),
        "collection.invalid"
    );
    let mut invalid = save(&saved["current"]["revision"]);
    invalid["index"] = json!(2);
    assert_eq!(
        rpc_err(addr, "set_position_checked", invalid.clone()),
        "collection.invalid"
    );
    invalid["expectedRevision"] = original["revision"].clone();
    let stale = rpc_ok(addr, "set_position_checked", invalid);
    assert_eq!(stale["saved"], false);
    assert_eq!(stale["current"], saved["current"]);
}

#[test]
fn shelf_and_chapter_pages_keep_source_ordinals_and_read_utf8_without_a_visit() {
    let server = TestServer::start();
    let addr = server.addr();
    translation_book(addr);
    let book = rpc_ok(
        addr,
        "save_book",
        json!({"title":"Low tide","author":"A. River","chapters":[
            {"title":"Zulu","text":"Private opening."},
            {"title":"Alpha","text":"A🌊B Voyage"}
        ]}),
    );
    let id = &book["id"];
    let shelf = |limit| {
        json!({"offset":1, "query":{
            "order":"title","ascending":true,"filters":[],"category":0,"search":" L ",
            "showAll":true,"showSmart":true,"hideCategorized":false,"limit":limit
        }})
    };
    let window = rpc_ok(addr, "shelf_window", shelf(1));
    assert_eq!(window["total"], 2);
    // Saving keeps the original response shape. Shelf reads additionally
    // expose catalog metadata and the next chapter's original ordinal.
    assert!(book.get("shelf").is_none());
    let fetched = &window["items"][0]["shelf"]["fetchedAt"];
    assert!(fetched.as_f64().is_some_and(|time| time > 0.0));
    let mut expected = book.clone();
    expected["shelf"] = json!({
        "isLocal":true,"sourceId":null,"sourceLanguage":null,
        "publicationStatus":0,"lastUpdated":0.0,"fetchedAt":fetched,"nextChapter":1
    });
    assert_eq!(window["items"], json!([expected]));
    assert_eq!(
        rpc_ok(addr, "shelf_page", json!({"ids":[id]})),
        window["items"]
    );
    let snapshot = rpc_ok(addr, "shelf_query", json!({"query":shelf(2)["query"]}));
    assert_eq!(snapshot["items"][1], expected);
    assert!(window.get("ids").is_none());
    assert_eq!(
        rpc_err(addr, "shelf_window", shelf(129)),
        "collection.limit"
    );

    let mut query = json!({"bookId":id,"order":"title","descending":false,
        "filters":[],"offset":0,"limit":1});
    let page = rpc_ok(addr, "chapter_page", json!({"query":query}));
    assert_eq!(page["total"], 2);
    assert_eq!(
        page["items"],
        json!([{"bookId":id,"index":1,"title":"Alpha",
        "bookmarked":false,"wasRead":false,"available":true}])
    );
    query["limit"] = json!(129);
    assert_eq!(
        rpc_err(addr, "chapter_page", json!({"query":query})),
        "collection.limit"
    );
    rpc_ok(addr, "bookmark", json!({"id":id,"index":1,"value":true}));
    query = json!({"order":"source","descending":false,"offset":0,"limit":1,
        "filters":[{"filter":"bookmarked","include":true}]});
    let marks = rpc_ok(addr, "chapter_page", json!({"query":query}));
    assert_eq!(marks["total"], 1);
    assert_eq!(marks["items"][0]["bookId"], *id);
    assert_eq!(marks["items"][0]["index"], 1);
    assert_eq!(marks["items"][0]["bookmarked"], true);

    let read = |offset, limit| json!({"bookId":id,"index":1,"offset":offset,"limit":limit});
    let first = rpc_ok(addr, "chapter_text", read(0, 4));
    assert_eq!(first["text"], "A");
    assert_eq!(first["nextOffset"], 1);
    let second = rpc_ok(addr, "chapter_text", read(1, 4));
    assert_eq!(second["text"], "🌊");
    assert_eq!(second["nextOffset"], 5);
    assert_eq!(
        rpc_err(addr, "chapter_text", read(2, 4)),
        "collection.invalid"
    );
    assert_eq!(
        rpc_err(addr, "chapter_text", read(0, 65_537)),
        "collection.limit"
    );
    assert_eq!(
        rpc_ok(
            addr,
            "library_activity",
            json!({"history":true,"offset":0,"limit":1})
        ),
        json!([])
    );
}

#[test]
fn library_activity_query_filters_by_category_before_paging_and_validates_inputs() {
    let server = TestServer::start();
    let addr = server.addr();
    let save = |title: &str, chs: &[&str]| {
        let chapters: Vec<_> = chs
            .iter()
            .map(|c| json!({"title": c, "text": "body"}))
            .collect();
        let value = rpc_ok(
            addr,
            "save_book",
            json!({"title": title, "author": "", "chapters": chapters}),
        );
        value["id"].as_u64().expect("book id")
    };
    let book_a = save("Older", &["A1"]);
    let book_b = save("Uncat", &["B1"]);
    let book_c = save("Newer", &["C1", "C2"]);
    let cat_a = rpc_ok(
        addr,
        "create_category",
        json!({"name": "CatA", "bookId": book_a}),
    )
    .as_u64()
    .expect("cat A");
    let cat_empty = rpc_ok(
        addr,
        "create_category",
        json!({"name": "Empty", "bookId": null}),
    )
    .as_u64()
    .expect("cat empty");
    let cat_c = rpc_ok(
        addr,
        "create_category",
        json!({"name": "CatC", "bookId": book_c}),
    )
    .as_u64()
    .expect("cat C");
    assert_ne!(cat_c, cat_a);

    // Unfiltered page 1 contains only Newer's chapters.
    let all_p1 = rpc_ok(
        addr,
        "library_activity_query",
        json!({"query":{"history":false,"offset":0,"limit":2,"scope":"all","categoryId":null}}),
    );
    assert!(
        all_p1
            .as_array()
            .expect("array")
            .iter()
            .all(|row| row["bookId"] == book_c)
    );

    // Category filter runs before LIMIT so Older appears on page 1.
    let filtered = rpc_ok(
        addr,
        "library_activity_query",
        json!({"query":{"history":false,"offset":0,"limit":2,"scope":"category","categoryId":cat_a}}),
    );
    let rows = filtered.as_array().expect("array");
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0]["bookId"], book_a);

    let uncat = rpc_ok(
        addr,
        "library_activity_query",
        json!({"query":{"history":false,"offset":0,"limit":2,"scope":"uncategorized","categoryId":null}}),
    );
    let rows = uncat.as_array().expect("array");
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0]["bookId"], book_b);

    let empty = rpc_ok(
        addr,
        "library_activity_query",
        json!({"query":{"history":false,"offset":0,"limit":2,"scope":"category","categoryId":cat_empty}}),
    );
    assert_eq!(empty, json!([]));

    for bad in [
        json!({"history":false,"offset":0,"limit":0,"scope":"all","categoryId":null}),
        json!({"history":false,"offset":0,"limit":2,"scope":"all","categoryId":cat_a}),
        json!({"history":false,"offset":0,"limit":2,"scope":"uncategorized","categoryId":cat_a}),
        json!({"history":false,"offset":0,"limit":2,"scope":"category","categoryId":null}),
        json!({"history":false,"offset":0,"limit":2,"scope":"category","categoryId":0}),
    ] {
        assert_eq!(
            rpc_err(addr, "library_activity_query", json!({"query": bad})),
            "collection.invalid"
        );
    }

    // clear_updates empties Updates without altering Date Fetched, History, or later chapters.
    rpc_ok(
        addr,
        "set_position",
        json!({"id": book_a, "index": 0, "progress": 0.5}),
    );
    let shelf_before = rpc_ok(addr, "shelf_page", json!({"ids": [book_a]}));
    let fetched_before = shelf_before[0]["shelf"]["fetchedAt"].clone();
    rpc_ok(addr, "clear_updates", json!({}));
    assert_eq!(
        rpc_ok(
            addr,
            "library_activity",
            json!({"history": false, "offset": 0, "limit": 10})
        ),
        json!([])
    );
    assert_eq!(
        rpc_ok(
            addr,
            "library_activity_query",
            json!({"query":{"history":false,"offset":0,"limit":10,"scope":"category","categoryId":cat_a}})
        ),
        json!([])
    );
    assert_eq!(
        rpc_ok(addr, "shelf_page", json!({"ids": [book_a]}))[0]["shelf"]["fetchedAt"],
        fetched_before
    );
    assert_eq!(
        rpc_ok(
            addr,
            "library_activity",
            json!({"history": true, "offset": 0, "limit": 10})
        )
        .as_array()
        .expect("history array")
        .len(),
        1
    );
    std::thread::sleep(std::time::Duration::from_millis(15));
    let book_d = save("Later", &["D1"]);
    let later = rpc_ok(
        addr,
        "library_activity",
        json!({"history": false, "offset": 0, "limit": 10}),
    );
    assert_eq!(later.as_array().expect("updates array").len(), 1);
    assert_eq!(later[0]["bookId"], book_d);

    // History search, groupByNovel, date bounds, and remove_history_entry over RPC.
    rpc_ok(
        addr,
        "set_position",
        json!({"id": book_c, "index": 0, "progress": 0.3}),
    );
    std::thread::sleep(std::time::Duration::from_millis(12));
    rpc_ok(
        addr,
        "set_position",
        json!({"id": book_c, "index": 1, "progress": 0.6}),
    );
    std::thread::sleep(std::time::Duration::from_millis(12));
    rpc_ok(
        addr,
        "set_position",
        json!({"id": book_d, "index": 0, "progress": 0.8}),
    );
    let grouped = rpc_ok(
        addr,
        "library_activity_query",
        json!({"query":{"history":true,"offset":0,"limit":2,"scope":"all","categoryId":null,"groupByNovel":true}}),
    );
    let grouped_rows = grouped.as_array().expect("grouped array");
    assert_eq!(grouped_rows.len(), 2);
    assert_eq!(grouped_rows[0]["bookId"], book_d);
    assert_eq!(grouped_rows[1]["bookId"], book_c);
    assert_eq!(grouped_rows[1]["index"], 1);

    let searched = rpc_ok(
        addr,
        "library_activity_query",
        json!({"query":{"history":true,"offset":0,"limit":1,"scope":"all","categoryId":null,"search":"a1"}}),
    );
    assert_eq!(searched[0]["bookId"], book_a);
    assert_eq!(searched[0]["index"], 0);

    assert_eq!(
        rpc_err(
            addr,
            "library_activity_query",
            json!({"query":{"history":true,"offset":0,"limit":5,"scope":"all","categoryId":null,"since":500.0,"until":100.0}}),
        ),
        "collection.invalid"
    );
    assert_eq!(
        rpc_err(addr, "remove_history_entry", json!({"id": 0, "index": 0})),
        "collection.invalid"
    );
    rpc_ok(
        addr,
        "remove_history_entry",
        json!({"id": book_c, "index": 1}),
    );
    let after_remove = rpc_ok(
        addr,
        "library_activity",
        json!({"history": true, "offset": 0, "limit": 10}),
    );
    assert!(
        after_remove
            .as_array()
            .expect("after remove")
            .iter()
            .any(|row| row["bookId"] == book_c && row["index"] == 0)
    );
    assert!(
        after_remove
            .as_array()
            .expect("after remove")
            .iter()
            .all(|row| !(row["bookId"] == book_c && row["index"] == 1))
    );
}

#[test]
fn quote_and_annotation_pages_require_explicit_permission_for_private_text() {
    let server = TestServer::start();
    let addr = server.addr();
    let id = translation_book(addr);
    let mark = rpc_ok(
        addr,
        "create_annotation",
        json!({"draft":{
            "bookId":id,"index":0,"startUtf16":4,"endUtf16":8,
            "quote":"last","note":"Private note","color":2
        }}),
    );
    let quote = rpc_ok(
        addr,
        "quote_save",
        json!({"entry":{
            "id":"","createdAtMs":0,"updatedAtMs":0,"style":"ocean",
            "text":"Private %_ quote","author":"Private author",
            "bookTitle":"Private book","chapterTitle":"Private chapter"
        }}),
    );
    let annotations = rpc_ok(
        addr,
        "annotation_page",
        json!({"offset":0,"limit":1,"includeText":false}),
    );
    assert_eq!(annotations[0]["id"], mark["id"]);
    assert_eq!(annotations[0]["hasNote"], true);
    for field in ["quote", "note"] {
        assert!(annotations[0].get(field).is_none());
    }
    let quotes = rpc_ok(
        addr,
        "quote_page",
        json!({
            "query":"%_","includeText":false,"offset":0,"limit":1
        }),
    );
    assert_eq!(quotes[0]["id"], quote["id"]);
    for field in ["text", "author", "bookTitle", "chapterTitle"] {
        assert!(quotes[0].get(field).is_none());
    }
    for method in ["quote_page", "annotation_page"] {
        let missing = json!({"offset":0,"limit":1});
        assert!(rpc_err(addr, method, missing).contains("includeText"));
        let invalid = json!({"offset":0,"limit":129,"includeText":true});
        assert_eq!(rpc_err(addr, method, invalid), "collection.limit");
    }
    let details = rpc_ok(
        addr,
        "annotation_page",
        json!({
            "bookId":id,"index":0,"offset":0,"limit":1,"includeText":true
        }),
    );
    assert_eq!(details[0]["quote"], "last");
    assert_eq!(details[0]["note"], "Private note");
    let details = rpc_ok(
        addr,
        "quote_page",
        json!({
            "offset":0,"limit":1,"includeText":true
        }),
    );
    assert_eq!(details, json!([quote]));
    assert_eq!(
        rpc_err(
            addr,
            "annotation_page",
            json!({
                "index":0,"offset":0,"limit":1,"includeText":true
            })
        ),
        "collection.invalid"
    );
}

#[test]
fn category_rule_pages_and_preview_show_assignments_only_after_apply() {
    let server = TestServer::start();
    let addr = server.addr();
    let id = translation_book(addr);
    let category = rpc_ok(addr, "create_category", json!({"name":"Port"}));
    let rule = rpc_ok(
        addr,
        "category_rule_save",
        json!({"entry":{
            "id":"","categoryId":category,"kind":"titleContains",
            "value":"LIGHT","enabled":true,"updatedAtMs":0
        }}),
    );
    let rules = |offset| {
        rpc_ok(
            addr,
            "category_rule_page",
            json!({"offset":offset,"limit":1}),
        )
    };
    assert_eq!(rules(0), json!([rule]));
    assert_eq!(rules(1), json!([]));
    let page = || {
        rpc_ok(
            addr,
            "category_page",
            json!({"bookId":id,"offset":0,"limit":1}),
        )
    };
    let preview = || rpc_ok(addr, "preview_category_rules", json!({}));
    let expected = preview();
    assert_eq!(expected, json!({"assigned":1,"rulesEvaluated":1}));
    assert_eq!(page()[0]["checked"], false);
    assert_eq!(rpc_ok(addr, "apply_category_rules", json!({})), expected);
    assert_eq!(page()[0]["checked"], true);
    assert_eq!(preview()["assigned"], 0);
    for method in ["category_page", "category_rule_page"] {
        assert_eq!(
            rpc_err(addr, method, json!({"offset":0,"limit":0})),
            "collection.invalid"
        );
        assert_eq!(
            rpc_err(addr, method, json!({"offset":0,"limit":129})),
            "collection.limit"
        );
    }
}

#[test]
fn refresh_targets_preserve_order_skip_local_books_and_exclude_chapter_maps() {
    let server = TestServer::start();
    let addr = server.addr();
    let first = queue_book(addr, "reader:first", "https://example.org/chapter/first");
    let local = translation_book(addr);
    let second = queue_book(addr, "reader:other", "https://example.org/chapter/second");
    let targets = rpc_ok(
        addr,
        "refresh_targets",
        json!({"bookIds":[second,local,first]}),
    );
    let expected = |id, source| {
        json!({"bookId":id,"revision":0,"sourceId":source,
        "bookUrl":"https://example.org/book/river","title":"River","author":"M. Vale"})
    };
    assert_eq!(
        targets,
        json!([
            expected(second, "reader:other"),
            expected(first, "reader:first")
        ])
    );
    for ids in [
        json!([]),
        json!([0]),
        json!([local, local]),
        json!((1..=129).collect::<Vec<_>>()),
    ] {
        assert_eq!(
            rpc_err(addr, "refresh_targets", json!({"bookIds":ids})),
            "refresh.invalid"
        );
    }
}

#[test]
fn counted_refresh_rejects_stale_results_after_replacement_and_counts_only_new_rows() {
    let server = TestServer::start();
    let addr = server.addr();
    let url = "https://example.org/chapter/first";
    let id = queue_book(addr, "reader:first", url);
    rpc_ok(
        addr,
        "store_download",
        json!({"id":id,"url":url,"text":"Offline chapter."}),
    );
    let targets = || rpc_ok(addr, "refresh_targets", json!({"bookIds":[id]}));
    let old = targets();
    let mut details = json!({
        "sourceId":"reader:other","bookUrl":"https://other.example/book",
        "title":"River","author":"M. Vale","synopsis":"Private synopsis",
        "chapters":[{"title":"Summer","url":"https://other.example/summer"}]
    });
    let draft = json!({"bookId":id,"target":details,"choices":[]});
    let plan = rpc_ok(addr, "preview_migration", json!({"draft":draft}));
    rpc_ok(
        addr,
        "apply_migration",
        json!({"draft":draft,"token":plan["token"]}),
    );
    let current = targets();
    let revision = &current[0]["revision"];
    assert_ne!(*revision, old[0]["revision"]);
    assert_eq!(current[0]["sourceId"], "reader:other");
    details["chapters"]
        .as_array_mut()
        .expect("chapters")
        .push(json!({"title":"Autumn","url":"https://other.example/autumn"}));
    let method = "refresh_linked_book_counted";
    let refresh =
        |revision: &serde_json::Value| json!({"bookId":id,"revision":revision,"details":details});
    assert_eq!(
        rpc_err(addr, method, refresh(&old[0]["revision"])),
        "refresh.stale"
    );
    let mut wrong = refresh(revision);
    wrong["details"]["sourceId"] = json!("reader:first");
    assert_eq!(rpc_err(addr, method, wrong), "refresh.stale");
    for added in [1, 0] {
        let result = rpc_ok(addr, method, refresh(revision));
        assert_eq!(result["added"], added);
        assert_eq!(result["book"]["id"], id);
        assert_eq!(result["book"]["chapterCount"], 3);
    }
    let state = rpc_ok(addr, "linked_state", json!({"bookId":id}));
    assert_eq!(state["ordinals"], json!([1, 2]));
    let saved = rpc_ok(
        addr,
        "chapter_text",
        json!({"bookId":id,"index":0,"offset":0,"limit":64}),
    );
    assert_eq!(saved["text"], "Offline chapter.");
}

#[test]
fn catalog_link_uses_the_server_library_and_returns_one_current_mapping() {
    let server = TestServer::start();
    let addr = server.addr();
    let id = queue_book(addr, "reader:first", "https://example.org/chapter/first");
    let other = queue_book(addr, "reader:other", "https://example.org/chapter/first");
    rpc_ok(
        addr,
        "mark_as_read",
        json!({"id":id,"index":0,"value":true}),
    );
    rpc_ok(
        addr,
        "store_download",
        json!({"id":id,"url":"https://example.org/chapter/next","text":"Local."}),
    );
    rpc_ok(
        addr,
        "set_position",
        json!({"id":id,"index":1,"progress":0.625}),
    );
    let books = rpc_ok(addr, "list_books", json!({}));
    let lookup = |source: &str, chapter: Option<&str>| {
        rpc_ok(
            addr,
            "linked_catalog",
            json!({"db":"ignored","sourceId":source,"bookUrl":"https://EXAMPLE.ORG:443/book/river","chapterUrl":chapter}),
        )
    };
    let link = lookup("reader:first", Some("https://example.org/chapter/next"));
    assert_eq!(link["book"]["id"], id);
    assert_eq!(link["read"], 1);
    assert_eq!(link["book"]["progress"], 0.625);
    assert_eq!(link["revision"], 0);
    assert_eq!(link["ordinal"], 1);
    for field in ["url", "sourceId", "chapters", "text", "synopsis"] {
        assert!(link.get(field).is_none());
    }
    assert!(lookup("unknown", None).is_null());
    assert_eq!(lookup("reader:other", None)["book"]["id"], other);
    assert!(lookup("reader:first", Some("https://example.org/chapter/new"))["ordinal"].is_null());
    assert_eq!(rpc_ok(addr, "list_books", json!({})), books);
    assert_eq!(
        rpc_err(
            addr,
            "linked_catalog",
            json!({"sourceId":"bad source","bookUrl":"fixture-key"})
        ),
        "catalog.invalid"
    );
}

#[test]
fn catalog_add_returns_null_on_conflict_without_overwriting_local_titles() {
    let server = TestServer::start();
    let addr = server.addr();
    let input = |title: &str| {
        json!({"details":{
            "sourceId":"reader:first","bookUrl":"https://example.org/book/river",
            "title":title,"author":"M. Vale","synopsis":"Fixture",
            "chapters":[{"title":title,"url":"https://example.org/chapter/first"}]
        }})
    };
    let book = rpc_ok(addr, "add_source_book", input("First"));
    assert_eq!(book["title"], "First");
    assert!(rpc_ok(addr, "add_source_book", input("Changed")).is_null());
    let saved = rpc_ok(addr, "linked_book", json!({"id":book["id"]}));
    assert_eq!(saved["title"], "First");
    assert_eq!(saved["chapters"][0]["title"], "First");
}
