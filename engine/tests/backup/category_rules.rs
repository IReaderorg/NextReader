use super::{MAGIC, encode_frames, export, fixture, restore, seed};
use nextreader_engine::{
    api,
    data::{
        category_rules as stored,
        restore::{RestoreNotice, RestoreNoticeKind},
    },
    domain::category_rules::MAX_RULES,
};
use prost::Message;
use rusqlite::{Connection, params};

// An independent wire fixture catches accidental field-number changes.
#[derive(Message)]
struct Header {
    #[prost(uint32, tag = "2")]
    collections: u32,
    #[prost(uint32, tag = "7")]
    rules: u32,
}

#[derive(Message)]
struct Collection {
    #[prost(uint32, tag = "1")]
    id: u32,
    #[prost(string, tag = "2")]
    name: String,
}

#[derive(Message)]
struct Rule {
    #[prost(string, tag = "1")]
    id: String,
    #[prost(uint32, tag = "2")]
    category_id: u32,
    #[prost(string, tag = "3")]
    kind: String,
    #[prost(string, tag = "4")]
    value: String,
    #[prost(bool, tag = "5")]
    enabled: bool,
    #[prost(int64, tag = "6")]
    updated_at_ms: i64,
}

fn sample(id: &str) -> Rule {
    Rule {
        id: id.into(),
        category_id: 41,
        kind: "titleContains".into(),
        value: "sea".into(),
        enabled: true,
        updated_at_ms: 20,
    }
}

fn frame(buf: &mut Vec<u8>, item: &impl Message) {
    buf.extend((item.encoded_len() as u32).to_le_bytes());
    item.encode(buf).expect("frame");
}

fn raw(rules: &[Rule]) -> Vec<u8> {
    let mut buf = Vec::new();
    frame(
        &mut buf,
        &Header {
            collections: 1,
            rules: rules.len() as u32,
        },
    );
    frame(
        &mut buf,
        &Collection {
            id: 41,
            name: "Harbor".into(),
        },
    );
    for rule in rules {
        frame(&mut buf, rule);
    }
    buf
}

fn v9(buf: &[u8]) -> Vec<u8> {
    let mut data = encode_frames(buf);
    data[MAGIC.len() - 1] = 9;
    data
}

#[test]
fn preview_validates_standalone_category_rules_without_creating_a_database() {
    let (_tmp, _, path, target) = fixture();
    std::fs::write(&path, v9(&raw(&[sample("one")]))).expect("portable rule");
    let preview = restore(&target, &path, false).expect("preview v9");
    assert_eq!((preview.added, preview.duplicates), (0, 0));
    assert!(preview.warnings.contains(&RestoreNotice {
        kind: RestoreNoticeKind::CategoryRules,
        count: 1
    }));
    assert!(!std::path::Path::new(&target).exists());
}

#[test]
fn rejects_unknown_rule_kinds_orphans_duplicate_ids_bad_counts_and_invalid_values() {
    let (_tmp, _, path, target) = fixture();
    let mut excessive = Vec::new();
    frame(
        &mut excessive,
        &Header {
            collections: 1,
            rules: MAX_RULES as u32 + 1,
        },
    );
    let mut downgraded = v9(&raw(&[sample("one")]));
    downgraded[MAGIC.len() - 1] = 8;
    for data in [
        v9(&raw(&[Rule {
            category_id: 42,
            ..sample("one")
        }])),
        v9(&raw(&[sample("one"), sample("one")])),
        v9(&raw(&[Rule {
            kind: "unsupported".into(),
            ..sample("one")
        }])),
        v9(&raw(&[Rule {
            updated_at_ms: -1,
            ..sample("one")
        }])),
        v9(&raw(&[Rule {
            value: " ".into(),
            ..sample("one")
        }])),
        v9(&raw(&[Rule {
            value: "a".repeat(1025),
            ..sample("one")
        }])),
        v9(&raw(&[Rule {
            kind: "minChapters".into(),
            value: "0".into(),
            ..sample("one")
        }])),
        v9(&raw(&[Rule {
            value: "a".repeat(4097),
            ..sample("one")
        }])),
        v9(&raw(&[])),
        v9(&excessive),
        downgraded,
    ] {
        std::fs::write(&path, data).expect("damaged fixture");
        for apply in [false, true] {
            assert!(restore(&target, &path, apply).is_err());
            assert!(!std::path::Path::new(&target).exists());
        }
    }
}

#[test]
fn portable_rules_remap_by_name_preserve_order_and_never_assign_implicitly() {
    let (_tmp, db, path, target) = fixture();
    let mut disabled = sample("first");
    disabled.enabled = false;
    disabled.value = "漁".repeat(1024);
    let rules = [
        disabled,
        Rule {
            kind: "favoritesOnly".into(),
            value: "".into(),
            ..sample("favorite")
        },
        Rule {
            kind: "authorContains".into(),
            value: "Rivers".into(),
            ..sample("author")
        },
        Rule {
            kind: "downloadedOnly".into(),
            value: "".into(),
            ..sample("download")
        },
        Rule {
            kind: "finishedOnly".into(),
            value: "".into(),
            ..sample("finished")
        },
        Rule {
            kind: "minChapters".into(),
            value: "1".into(),
            ..sample("chapters")
        },
    ];
    std::fs::write(&path, v9(&raw(&rules))).expect("fixture");
    restore(&db, &path, true).expect("seed rule archive");
    seed(&db, "The ship sailed.");
    let original = stored::overview(&db, None).expect("source").rules;
    assert_eq!(original.len(), rules.len());
    let archive = export(&db).expect("v9");
    assert_eq!(archive[MAGIC.len() - 1], 9);
    std::fs::write(&path, archive).expect("save v9");
    let private = api::create_category(target.clone(), "Private".into(), None).expect("private");
    let harbor = api::create_category(target.clone(), "Harbor".into(), None).expect("existing");
    assert_eq!(private, original[0].category_id);
    for apply in [false, true, true] {
        let report = restore(&target, &path, apply).expect("merge");
        assert!(report.warnings.contains(&RestoreNotice {
            kind: RestoreNoticeKind::CategoryRules,
            count: rules.len() as u32
        }));
        let restored = stored::overview(&target, None).expect("existing categories");
        assert_eq!(restored.categories.len(), 2);
        assert!(restored.categories.iter().all(|c| c.member_count == 0));
        if !apply {
            assert!(restored.rules.is_empty());
            continue;
        }
        assert_eq!(restored.rules.len(), original.len());
        for (mut rule, before) in restored.rules.into_iter().zip(&original) {
            assert_eq!(rule.category_id, harbor);
            rule.category_id = before.category_id;
            assert_eq!(rule, *before);
        }
    }
    api::delete_category(target.clone(), harbor).expect("cascade");
    assert_eq!(export(&target).expect("v1")[MAGIC.len() - 1], 1);
}

#[test]
fn rule_merge_respects_revisions_and_does_not_move_a_local_id_to_a_different_category() {
    let (_tmp, _, path, target) = fixture();
    let private = api::create_category(target.clone(), "Private".into(), None).expect("private");
    let harbor = api::create_category(target.clone(), "Harbor".into(), None).expect("harbor");
    let conn = Connection::open(&target).expect("target");
    conn.execute(
        "INSERT INTO category_rules(id,category_id,kind,value,enabled,updated_at_ms)
        VALUES('equal',?1,'titleContains','local',0,20),
              ('newer',?1,'titleContains','local',0,21),
              ('older',?1,'titleContains','local',0,19),
              ('different',?2,'titleContains','local',0,19)",
        params![harbor, private],
    )
    .expect("locals");
    let archive = v9(&raw(&[
        sample("equal"),
        sample("newer"),
        sample("older"),
        sample("different"),
    ]));
    std::fs::write(&path, archive).expect("save");
    for _ in 0..2 {
        restore(&target, &path, true).expect("restore");
        let rules = stored::overview(&target, None).expect("read").rules;
        assert_eq!(rules.len(), 4);
        assert_eq!(rules[0].value, "local");
        assert_eq!(rules[1].value, "local");
        assert_eq!(rules[2].value, "sea");
        assert!(rules[2].enabled);
        assert_eq!(rules[3].category_id, private);
        assert_eq!(rules[3].value, "local");
    }
}

#[test]
fn failed_rule_write_rolls_back_the_entire_library_and_can_retry() {
    let (_tmp, db, path, target) = fixture();
    std::fs::write(&path, v9(&raw(&[sample("one"), sample("two")]))).expect("fixture");
    restore(&db, &path, true).expect("seed");
    seed(&db, "Sea voyage.");
    let conn = Connection::open(&db).expect("open");
    conn.execute("INSERT INTO saved_quotes(id,text,book_title,author,chapter_title,style,created_at_ms,updated_at_ms)
        VALUES('q1','Light','Sea','','','ocean',20,20)",[]).expect("quote");
    std::fs::write(&path, export(&db).expect("mixed backup")).expect("save");
    api::list_books(target.clone()).expect("empty");
    let target_conn = Connection::open(&target).expect("open destination");
    target_conn
        .execute_batch(
            "CREATE TRIGGER fail_rule BEFORE INSERT ON category_rules
            WHEN NEW.id='two' BEGIN SELECT RAISE(ABORT,'injected'); END;",
        )
        .expect("interruption");
    let report = restore(&target, &path, false).expect("preview");
    assert_eq!((report.added, report.quotes), (1, 1));
    assert!(restore(&target, &path, true).is_err());
    assert!(
        api::list_books(target.clone())
            .expect("still empty")
            .is_empty()
    );
    assert!(
        api::categories(target.clone())
            .expect("still empty")
            .is_empty()
    );
    assert!(
        stored::overview(&target, None)
            .expect("empty rules")
            .rules
            .is_empty()
    );
    assert_eq!(api::quote_count(target.clone()).expect("quotes"), 0);
    target_conn
        .execute_batch("DROP TRIGGER fail_rule;")
        .expect("retry");
    restore(&target, &path, true).expect("complete");
    assert_eq!(api::list_books(target.clone()).expect("restored").len(), 1);
    assert_eq!(
        stored::overview(&target, None)
            .expect("restored")
            .rules
            .len(),
        2
    );
    assert_eq!(api::quote_count(target.clone()).expect("restored"), 1);
    assert_eq!(
        target_conn
            .query_row(
                "SELECT count(*) FROM feature_imports WHERE name='categoryRules.v1'",
                [],
                |r| r.get::<_, u32>(0)
            )
            .expect("retired"),
        1
    );
}

#[test]
fn rechecks_distinct_rule_limit_after_preview_and_allows_updates_at_capacity() {
    let (_tmp, _, path, target) = fixture();
    let harbor = api::create_category(target.clone(), "Harbor".into(), None).expect("existing");
    let conn = Connection::open(&target).expect("target");
    conn.execute(
        "WITH RECURSIVE counter(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM counter WHERE n<?1)
        INSERT INTO category_rules(id,category_id,kind,value,enabled,updated_at_ms)
        SELECT 'r'||n,?2,'titleContains','local',1,1 FROM counter",
        params![MAX_RULES as u32 - 1, harbor],
    )
    .expect("nearly full");
    std::fs::write(&path, v9(&raw(&[sample("r1"), sample("new")]))).expect("save");
    restore(&target, &path, false).expect("update and insert fit");
    conn.execute(
        "INSERT INTO category_rules(id,category_id,kind,value,enabled,updated_at_ms)
        VALUES('last',?1,'titleContains','local',1,1)",
        [harbor],
    )
    .expect("fill final slot");
    for apply in [false, true] {
        assert!(restore(&target, &path, apply).is_err());
        assert_eq!(
            stored::overview(&target, None).expect("unchanged").rules[0].value,
            "local"
        );
    }
    std::fs::write(&path, v9(&raw(&[sample("r1")]))).expect("save");
    restore(&target, &path, true).expect("update existing ID at capacity");
    let after = stored::overview(&target, None).expect("read");
    assert_eq!(after.rules.len(), MAX_RULES);
    assert_eq!(after.rules[0].value, "sea");
}

#[test]
fn v9_preview_keeps_v15_intact_then_apply_preserves_both_local_and_archived_rules() {
    use nextreader_engine::data::sqlite::{SCHEMA_VERSION, evict_path};
    let (_tmp, _, path, target) = fixture();
    let local = api::create_category(target.clone(), "Local".into(), None).expect("library");
    evict_path(&target);
    let conn = Connection::open(&target).expect("database");
    conn.execute_batch("DROP TABLE category_rules; PRAGMA user_version=15;")
        .expect("old library");
    let previous = serde_json::json!([{"id":"legacy","categoryId":local,"kind":"favoritesOnly"}]);
    conn.execute(
        "INSERT INTO app_kv(key,value_type,value_json)
        VALUES('flutter.categoryRules.v1','String',?1)",
        [serde_json::to_string(&previous.to_string()).expect("old setting")],
    )
    .expect("seed local rules");
    std::fs::write(&path, v9(&raw(&[sample("incoming")]))).expect("save");
    let scalar = |sql| {
        conn.query_row(sql, [], |r| r.get::<_, u32>(0))
            .expect("scalar")
    };
    let preview = restore(&target, &path, false).expect("preview on old database");
    assert_eq!(scalar("PRAGMA user_version"), 15);
    assert_eq!(scalar("SELECT count(*) FROM categories"), 1);
    assert_eq!(scalar("SELECT count(*) FROM app_kv"), 1);
    assert_eq!(
        scalar("SELECT count(*) FROM sqlite_schema WHERE name='category_rules'"),
        0
    );
    let applied = restore(&target, &path, true).expect("upgrade then restore");
    assert_eq!(applied.warnings, preview.warnings);
    assert_eq!(scalar("PRAGMA user_version"), SCHEMA_VERSION);
    assert_eq!(scalar("SELECT count(*) FROM app_kv"), 0);
    let result = stored::overview(&target, None).expect("after merge");
    assert_eq!(result.rules.len(), 2);
    assert_eq!(result.rules[0].id, "legacy");
    assert_eq!(result.rules[0].category_id, local);
    assert_eq!(result.rules[1].id, "incoming");
    assert_ne!(result.rules[1].category_id, local);
}
