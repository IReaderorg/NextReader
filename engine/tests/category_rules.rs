use nextreader_engine::{
    api,
    data::category_rules::{apply, delete, overview, save},
    domain::{
        Chapter,
        category_rules::{CategoryRuleKind, CategoryRuleRecord, RuleApplication},
    },
};
fn database() -> (tempfile::TempDir, String) {
    let dir = tempfile::tempdir().expect("library");
    let db = dir.path().join("library.sqlite3").display().to_string();
    (dir, db)
}

fn book(db: &str, title: &str, author: &str, count: usize) -> u32 {
    api::save_book(
        db.to_owned(),
        title.into(),
        author.into(),
        (0..count)
            .map(|i| Chapter {
                title: format!("Chapter {i}"),
                text: format!("From {title} {i}"),
            })
            .collect(),
    )
    .expect("book")
    .id
}

fn category(db: &str, name: &str) -> u32 {
    api::create_category(db.to_owned(), name.into(), None).expect("category")
}

fn draft(category_id: u32, kind: CategoryRuleKind, value: &str) -> CategoryRuleRecord {
    CategoryRuleRecord {
        id: String::new(),
        category_id,
        kind,
        value: value.into(),
        enabled: true,
        updated_at_ms: 0,
    }
}

#[test]
fn rules_are_explicit_aggregate_matching_once_and_leave_manual_members_alone() {
    use CategoryRuleKind::*;
    let (_dir, db) = database();
    let first = book(&db, "Échos_100%", "Álvaro", 3);
    let other = book(&db, "Echoes", "Sam", 1);
    let cat = category(&db, "Favorites");
    api::set_membership(db.clone(), cat, other, true).expect("manual");
    let saved = save(&db, draft(cat, TitleContains, "  ÉCHOS_100% ")).expect("title rule");
    save(&db, draft(cat, AuthorContains, "álv")).expect("author rule");
    save(&db, draft(cat, MinChapters, "3")).expect("threshold");
    let before = overview(&db, Some(first)).expect("overview");
    assert_eq!(before.rules.len(), 3);
    assert_eq!(before.categories[0].member_count, 1);
    assert!(!before.categories[0].checked);
    assert_eq!(before.smart.uncategorized, 1);
    assert_eq!(
        apply(&db).expect("apply"),
        RuleApplication {
            assigned: 1,
            rules_evaluated: 3
        }
    );
    assert_eq!(apply(&db).expect("repeat").assigned, 0);
    let after = overview(&db, Some(first)).expect("checked");
    assert_eq!(after.categories[0].member_count, 2);
    assert!(after.categories[0].checked);
    assert_eq!(after.smart.uncategorized, 0);
    delete(&db, &saved.id, saved.updated_at_ms).expect("delete rule");
    assert_eq!(
        api::category_books(db, cat).expect("members"),
        vec![first, other]
    );
}

#[test]
fn validates_keywords_thresholds_and_bounded_input_for_the_editor() {
    use CategoryRuleKind::*;
    let (_dir, db) = database();
    let category_id = category(&db, "Goals");
    let make = |kind, value: &str| save(&db, draft(category_id, kind, value));
    for (kind, value, error) in [
        (TitleContains, " \u{feff}\t ", "categoryRule.keyword"),
        (AuthorContains, "", "categoryRule.keyword"),
        (MinChapters, "0", "categoryRule.threshold"),
        (MinChapters, "-7", "categoryRule.threshold"),
        (MinChapters, "1.5", "categoryRule.threshold"),
        (MinChapters, "يا", "categoryRule.threshold"),
        (MinChapters, "0x", "categoryRule.threshold"),
        (TitleContains, "new\nline", "categoryRule.value"),
    ] {
        assert_eq!(make(kind, value).expect_err("invalid field"), error);
    }
    assert_eq!(
        make(AuthorContains, &"📚".repeat(513)).expect_err("UTF-16 cap"),
        "categoryRule.value"
    );
    make(AuthorContains, &"📚".repeat(512)).expect("exact UTF-16 cap");
    for value in ["۰۲", "٢", "+2", "0x2"] {
        make(MinChapters, value).expect("positive threshold");
    }
    book(&db, "Book", "Author", 1);
    assert_eq!(apply(&db).expect("below threshold").assigned, 0);
    book(&db, "Tale", "Author", 2);
    assert_eq!(apply(&db).expect("at threshold").assigned, 1);
    assert!(save(&db, draft(category_id + 1, FavoritesOnly, "")).is_err());
}

#[test]
fn editing_is_revision_checked_and_deleting_a_category_cascades() {
    use CategoryRuleKind::*;
    let (_dir, db) = database();
    let a = category(&db, "A");
    let b = category(&db, "B");
    let saved = save(&db, draft(a, AuthorContains, "  M.  ")).expect("save");
    assert!(!saved.id.is_empty());
    assert_eq!(saved.value, "M.");
    let mut change = saved.clone();
    change.category_id = b;
    assert!(save(&db, change).is_err());
    let mut change = saved.clone();
    change.kind = DownloadedOnly;
    change.enabled = false;
    let newest = save(&db, change).expect("newer edit");
    assert_eq!(newest.id, saved.id);
    assert!(newest.updated_at_ms > saved.updated_at_ms);
    assert_eq!(
        save(&db, saved.clone()).expect_err("stale edit"),
        "categoryRule.conflict"
    );
    assert_eq!(
        delete(&db, &saved.id, saved.updated_at_ms).expect_err("stale delete"),
        "categoryRule.conflict"
    );
    assert_eq!(apply(&db).expect("disabled"), RuleApplication::default());
    assert_eq!(overview(&db, None).expect("list").rules, vec![newest]);
    api::delete_category(db.clone(), a).expect("cascade");
    assert!(overview(&db, None).expect("list").rules.is_empty());
    assert!(save(&db, saved).is_err());
}

#[test]
fn rule_progress_and_smart_read_flags_are_independent() {
    use CategoryRuleKind::*;
    let (_dir, db) = database();
    let finished = category(&db, "Finished");
    let liked = category(&db, "Favorites");
    let local = category(&db, "Offline");
    let done = book(&db, "Read", "A", 2);
    let flagged = book(&db, "Flagged", "B", 1);
    let neither = book(&db, "New", "C", 1);
    api::set_position(db.clone(), done, 1, 1.0).expect("end");
    api::mark_as_read(db.clone(), done, 0, false).expect("unread");
    api::mark_as_read(db.clone(), done, 1, true).expect("read");
    api::mark_as_read(db.clone(), flagged, 0, true).expect("read by flag");
    api::set_favorite(db.clone(), neither, true).expect("favorite");
    save(&db, draft(finished, FinishedOnly, "")).expect("finished");
    save(&db, draft(liked, FavoritesOnly, "")).expect("favorite");
    save(&db, draft(local, DownloadedOnly, "")).expect("offline");
    assert_eq!(apply(&db).expect("apply").assigned, 5);
    assert_eq!(
        api::category_books(db.clone(), finished).expect("progress"),
        vec![done]
    );
    assert_eq!(
        api::category_books(db.clone(), liked).expect("liked"),
        vec![neither]
    );
    let smart = overview(&db, None).expect("smart").smart;
    assert_eq!(smart.finished, 1);
    assert_eq!(smart.unread, 2);
    assert_eq!(smart.in_progress, 1);
    assert_eq!(smart.favorites, 1);
    assert_eq!(smart.downloaded, 3);
    assert_eq!(smart.uncategorized, 0);
}

fn snapshot(key: &str, rows: serde_json::Value) -> nextreader_engine::data::kv::KvEntry {
    nextreader_engine::data::kv::KvEntry {
        key: key.into(),
        value_type: "String".into(),
        value_json: serde_json::to_string(&rows.to_string()).expect("legacy JSON"),
    }
}

#[test]
fn legacy_preferences_keep_valid_siblings_in_order_and_quarantine_unknown_content() {
    use nextreader_engine::data::kv::{self, LegacySource};
    use serde_json::json;
    let (_dir, db) = database();
    let cat = category(&db, "Imported");
    let input = snapshot(
        "flutter.categoryRules.v1",
        json!([
            {"id":"z","categoryId":cat,"kind":"titleContains","value":"Ü"},
            {"id":"x","categoryId":cat,"kind":"other"},
            {"id":"b","categoryId":cat+100,"kind":"favoritesOnly"},
            {"id":"n","categoryId":cat,"kind":"titleContains","value":"   "},
            {"id":"m","categoryId":cat,"kind":"minChapters","value":"4","enabled":false},
            {"id":"z","categoryId":cat,"kind":"favoritesOnly"},
            null,
            {"id":"a","categoryId":cat,"kind":"downloadedOnly"}
        ]),
    );
    kv::import_legacy(&db, LegacySource::Native, vec![input.clone()]).expect("import");
    let all = overview(&db, None).expect("snapshot").rules;
    assert_eq!(
        all.iter().map(|r| r.id.as_str()).collect::<Vec<_>>(),
        ["z", "m", "a"]
    );
    assert_eq!(all[0].kind, CategoryRuleKind::TitleContains);
    assert!(!all[1].enabled);
    let conn = rusqlite::Connection::open(&db).expect("database");
    let retained: String = conn
        .query_row(
            "SELECT recovery_json FROM feature_imports WHERE name='categoryRules.v1'",
            [],
            |row| row.get(0),
        )
        .expect("recovery");
    assert_eq!(retained, input.value_json);
    for rule in all {
        delete(&db, &rule.id, rule.updated_at_ms).expect("delete");
    }
    kv::import_legacy(&db, LegacySource::Server, vec![input]).expect("late snapshot");
    assert!(overview(&db, None).expect("no replay").rules.is_empty());
}

#[test]
fn upgrade_of_original_and_prefixed_keys_is_retryable_on_late_sql_failure() {
    use nextreader_engine::data::sqlite::evict_path;
    use serde_json::json;
    let (_dir, db) = database();
    let cat = category(&db, "Upgrade");
    evict_path(&db);
    let conn = rusqlite::Connection::open(&db).expect("database");
    conn.execute_batch(
        "PRAGMA user_version=15;
         CREATE TRIGGER simulate_failure BEFORE INSERT ON category_rules WHEN new.id='second'
           BEGIN SELECT RAISE(ABORT,'interrupted'); END;",
    )
    .expect("old DB");
    for (key, id) in [
        ("flutter.categoryRules.v1", "first"),
        ("categoryRules.v1", "second"),
    ] {
        let entry = snapshot(
            key,
            json!([{"id":id,"categoryId":cat,"kind":"favoritesOnly"}]),
        );
        conn.execute(
            "INSERT INTO app_kv(key,value_type,value_json) VALUES(?1,?2,?3)",
            rusqlite::params![entry.key, entry.value_type, entry.value_json],
        )
        .expect("preference");
    }
    assert!(overview(&db, None).is_err());
    let count = |sql: &str| {
        conn.query_row(sql, [], |r| r.get::<_, u32>(0))
            .expect("count")
    };
    assert_eq!(count("PRAGMA user_version"), 15);
    assert_eq!(count("SELECT count(*) FROM category_rules"), 0);
    assert_eq!(count("SELECT count(*) FROM app_kv"), 2);
    assert_eq!(
        count("SELECT count(*) FROM feature_imports WHERE name='categoryRules.v1'"),
        0
    );
    conn.execute_batch("DROP TRIGGER simulate_failure")
        .expect("repair");
    assert_eq!(overview(&db, None).expect("retry").rules.len(), 2);
    assert_eq!(count("SELECT count(*) FROM app_kv"), 0);
    evict_path(&db);
    assert_eq!(overview(&db, None).expect("restart").rules.len(), 2);
}

#[test]
fn a_late_membership_failure_rolls_back_every_assignment_and_retry_is_atomic() {
    let (_dir, db) = database();
    let cat = category(&db, "Atomic");
    book(&db, "One", "A", 1);
    let second = book(&db, "Two", "B", 1);
    save(&db, draft(cat, CategoryRuleKind::DownloadedOnly, "")).expect("rule");
    let conn = rusqlite::Connection::open(&db).expect("database");
    conn.execute_batch(&format!(
        "CREATE TRIGGER interrupt BEFORE INSERT ON membership WHEN new.book_id={second}
        BEGIN SELECT RAISE(ABORT,'interrupted'); END;"
    ))
    .expect("simulate");
    assert!(apply(&db).is_err());
    assert!(
        api::category_books(db.clone(), cat)
            .expect("rollback")
            .is_empty()
    );
    conn.execute_batch("DROP TRIGGER interrupt")
        .expect("repair");
    let total = std::thread::scope(|scope| {
        let native = scope.spawn(|| apply(&db).expect("apply native").assigned);
        let web = scope.spawn(|| apply(&db).expect("apply web").assigned);
        [native.join().expect("native"), web.join().expect("web")]
    });
    assert!(total == [2, 0] || total == [0, 2]);
}

#[test]
fn ten_thousand_books_use_real_membership_counts_even_when_the_backup_limit_is_reached() {
    use std::time::Instant;
    let (_dir, db) = database();
    let cat = category(&db, "Ten thousand");
    save(&db, draft(cat, CategoryRuleKind::TitleContains, "%_É")).expect("needle");
    let conn = rusqlite::Connection::open(&db).expect("database");
    conn.execute_batch("
        WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<10000)
        INSERT INTO books(id,digest,title,author,chapter_count) SELECT i,randomblob(32),printf('Book %d',i)||CASE WHEN i%2=0 THEN '%_é' ELSE 'other' END,'Author',1 FROM n;
        INSERT INTO chapters(book_id,ordinal,title,body) SELECT id,0,'First','Prose' FROM books;
    ").expect("books");
    let start = Instant::now();
    let batch = apply(&db).expect("apply");
    assert_eq!(batch.assigned, 5000);
    let after = overview(&db, None).expect("overview");
    assert_eq!(after.categories[0].member_count, 5000);
    assert_eq!(after.smart.uncategorized, 5000);
    eprintln!(
        "10k books: first apply and overview in {:?}",
        start.elapsed()
    );
    conn.execute_batch("
        WITH RECURSIVE n(i) AS (VALUES(2) UNION ALL SELECT i+1 FROM n WHERE i<26)
        INSERT INTO categories(id,name) SELECT i,printf('Shelf %d',i) FROM n;
        INSERT INTO membership(book_id,category_id)
          SELECT b.id,c.id FROM books b CROSS JOIN categories c WHERE c.id>1 AND (c.id<26 OR b.id<=4999);
    ").expect("249999 memberships");
    save(&db, draft(cat, CategoryRuleKind::DownloadedOnly, "")).expect("match the rest");
    assert_eq!(
        apply(&db).expect_err("capacity"),
        "categoryRule.membershipLimit"
    );
    assert_eq!(
        api::category_books(db.clone(), cat)
            .expect("rolled back")
            .len(),
        5000
    );
    conn.execute_batch(
        "INSERT INTO membership(book_id,category_id) SELECT id,1 FROM books WHERE id%2=1;",
    )
    .expect("existing over-limit library");
    assert_eq!(apply(&db).expect("idempotent").assigned, 0);
}

#[test]
fn an_oversized_collection_migrates_up_to_the_cap_and_existing_rules_remain_editable() {
    use nextreader_engine::{
        data::kv::{self, LegacySource},
        domain::category_rules::MAX_RULES,
    };
    use serde_json::{Value, json};
    let (_dir, db) = database();
    let cat = category(&db, "Overflow");
    let rows = Value::Array(
        (0..=MAX_RULES)
            .map(|i| {
                json!({
                    "id":format!("r{i}"),"kind":"titleContains","value":"arbitrary",
                    "categoryId":cat,"enabled":true
                })
            })
            .collect(),
    );
    let input = snapshot("categoryRules.v1", rows);
    assert!(input.value_json.len() > kv::MAX_VALUE_JSON_BYTES);
    kv::import_legacy(&db, LegacySource::Server, vec![input.clone()]).expect("legacy collection");
    let imported = overview(&db, None).expect("read").rules;
    assert_eq!(imported.len(), MAX_RULES);
    let conn = rusqlite::Connection::open(&db).expect("database");
    let retained: String = conn
        .query_row(
            "SELECT recovery_json FROM feature_imports WHERE name='categoryRules.v1'",
            [],
            |row| row.get(0),
        )
        .expect("overflow recovery");
    assert_eq!(retained, input.value_json);
    assert_eq!(
        save(&db, draft(cat, CategoryRuleKind::FavoritesOnly, "")).expect_err("cap"),
        "categoryRule.full"
    );
    let mut changed = imported[0].clone();
    changed.enabled = false;
    let changed = save(&db, changed).expect("edit without extra slot");
    assert!(!changed.enabled);
    delete(&db, &changed.id, changed.updated_at_ms).expect("delete");
    save(&db, draft(cat, CategoryRuleKind::FavoritesOnly, "")).expect("refill");
}
