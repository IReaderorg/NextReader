use super::*;
use Tracker::{AniList, Kitsu, MyAnimeList};

fn legacy(tracker: Tracker) -> String {
    value!({"provider":tracker.key(),"token":TOKEN,"id":"8","name":"Secret reader",
        "books":[{"book":BOOK,"id":"21","title":"Private text","total":10,"auto":true,
            "reading":{"chapter":2,"status":"reading","score":6}}]})
    .to_string()
}

#[test]
fn replacing_the_edition_invalidates_both_approvals_before_provider_access() {
    let (_dir, db) = library();
    assert!(import(&db, MyAnimeList, legacy(MyAnimeList)).expect("import"));
    let mut change_request = request(&db, MyAnimeList, TrackingAction::Send);
    let revision = change_request.revision.clone();
    let item = review_progress(&db, MyAnimeList, &revision, vec![BOOK])
        .expect("review")
        .pop()
        .expect("one title");
    assert!(item.state == TrackingProgressState::Ready);
    change_request.review_key = item.book.review_key.clone();
    change_request.reading = item.advance();
    Connection::open(&db)
        .expect("edition change")
        .execute(
            "UPDATE books SET link_revision=link_revision+1 WHERE id=?1",
            [BOOK],
        )
        .expect("same title and progress, different source");
    let (_, calls) = provider(MAL, vec![], || {
        assert_eq!(change(&db, change_request), Err("tracking.stale".into()));
        assert_eq!(
            send_progress(&db, MyAnimeList, &revision, item),
            Err("tracking.stale".into())
        );
    });
    assert!(calls.is_empty());
}

#[test]
fn automatic_approval_checks_the_edition_in_the_account_commit() {
    let (_dir, db) = library();
    assert!(import(&db, MyAnimeList, legacy(MyAnimeList)).expect("import"));
    automatic(&db, MyAnimeList, false).expect("disable");
    let mut enable = request(&db, MyAnimeList, TrackingAction::Automatic);
    enable.enabled = Some(true);
    enable.review_key = review_progress(&db, MyAnimeList, &enable.revision, vec![BOOK])
        .expect("review")
        .pop()
        .expect("one title")
        .book
        .review_key;
    assert!(enable.review_key.is_some());

    // Inject the interleaving deterministically after the preflight read.
    let sql = Connection::open(&db).expect("library");
    sql.execute_batch(
        "CREATE TRIGGER change_edition BEFORE UPDATE OF sealed ON tracker_accounts
         BEGIN UPDATE books SET link_revision=link_revision+1; END;",
    )
    .expect("edition change");
    assert_eq!(change(&db, enable.clone()), Err("tracking.stale".into()));
    let kept = info(&db, MyAnimeList);
    assert_eq!(kept.revision, enable.revision);
    assert!(!kept.link.expect("original link").automatic);

    sql.execute_batch("DROP TRIGGER change_edition")
        .expect("remove race");
    change(&db, enable).expect("retry after rollback");
    assert!(info(&db, MyAnimeList).link.expect("linked").automatic);
}

#[test]
fn import_is_private_idempotent_and_disconnect_prevents_reimport() {
    let (dir, db) = library();
    let raw = legacy(AniList);
    let load = || import(&db, AniList, raw.clone()).expect("import");
    assert!(load());
    let saved = info(&db, AniList);
    assert!(saved.connected && !saved.unreadable);
    let link = saved.link.expect("requested link");
    assert!(link.automatic);
    assert_eq!(link.last.expect("progress").score, Some(6));
    let safe = serde_json::to_string(&accounts(&db, None).expect("accounts")).expect("encode");
    assert!(!safe.contains(TOKEN) && !safe.contains("Private text"));
    assert!(!format!("{:?}", sign_in(AniList)).contains(TOKEN));
    let sql = Connection::open(&db).expect("db");
    let bytes: Vec<u8> = sql
        .query_row(
            "SELECT sealed FROM tracker_accounts WHERE provider='aniList'",
            [],
            |row| row.get(0),
        )
        .expect("sealed");
    for secret in [TOKEN, "Secret reader", "Private text"] {
        assert!(!bytes.windows(secret.len()).any(|s| s == secret.as_bytes()));
    }
    drop(sql);
    crate::data::sqlite::evict_path(&db);
    assert!(load());
    assert_eq!(info(&db, AniList).revision, saved.revision);
    let archive = crate::data::backup::export(&db).expect("export");
    let file = dir.dir.path().join("export.nrb");
    std::fs::write(&file, archive).expect("write");
    let (_other_dir, other) = library();
    crate::data::backup::restore(&other, &file.display().to_string(), true).expect("restore");
    assert!(!info(&other, AniList).connected);
    let stale = request(&db, AniList, TrackingAction::Disconnect);
    change(&db, request(&db, AniList, TrackingAction::Unlink)).expect("unlink");
    assert!(!load());
    assert_eq!(change(&db, stale), Err("tracking.stale".into()));
    assert_eq!(info(&db, AniList).count, 0);
    change(&db, request(&db, AniList, TrackingAction::Disconnect)).expect("forget");
    crate::data::sqlite::evict_path(&db);
    assert!(load());
    assert!(!info(&db, AniList).connected);
}

#[test]
fn damaged_or_misbound_snapshots_are_isolated_and_recoverable() {
    let (_dir, db) = library();
    for invalid in [
        "{".to_owned(),
        legacy(Kitsu),
        legacy(AniList).replace("21", "/other"),
        legacy(AniList).replace(TOKEN, "token with spaces"),
        legacy(AniList).replace("Private text", TOKEN),
        "a".repeat(1024 * 1024 + 1),
    ] {
        assert!(!import(&db, AniList, invalid).expect("retain unreadable original"));
        let row = info(&db, AniList);
        assert!(row.unreadable);
        assert_eq!(row.issue, Some(TrackIssue::Storage));
    }
    assert!(import(&db, Kitsu, legacy(Kitsu)).expect("second provider"));
    assert!(import(&db, AniList, legacy(AniList)).expect("retry repaired snapshot"));
    let sql = Connection::open(&db).expect("db");
    sql.execute("UPDATE tracker_accounts SET sealed=(SELECT sealed FROM tracker_accounts WHERE provider='kitsu') WHERE provider='aniList'",[]).expect("misbound");
    assert!(info(&db, AniList).unreadable);
    assert!(info(&db, Kitsu).connected);
    assert!(!import(&db, AniList, legacy(AniList)).expect("leave damaged row"));
    change(&db, request(&db, AniList, TrackingAction::Disconnect)).expect("explicit reset");
    assert!(!info(&db, AniList).unreadable);
    assert!(info(&db, Kitsu).connected);
}

fn legacy_with_missing(id: u32) -> Value {
    let mut prior: Value = serde_json::from_str(&legacy(AniList)).expect("legacy snapshot");
    let mut absent = prior["books"][0].clone();
    absent["book"] = value!(id);
    absent["id"] = value!("22");
    prior["books"]
        .as_array_mut()
        .expect("bindings")
        .push(absent);
    prior
}

fn portable_book(dir: &TestLibrary) -> std::path::PathBuf {
    use crate::{api, data::backup, domain::Chapter};

    let (_source_dir, source) = library();
    api::save_book(
        source.clone(),
        "Unrelated".into(),
        "Fixture".into(),
        vec![Chapter {
            title: "Chapter".into(),
            text: "New edition".into(),
        }],
    )
    .expect("new edition");
    let path = dir.dir.path().join("restore.nrb");
    std::fs::write(&path, backup::export(&source).expect("archive")).expect("write archive");
    path
}

#[test]
fn restoring_an_unrelated_book_cannot_activate_a_future_legacy_link() {
    let (dir, db) = library();
    let prior = legacy_with_missing(BOOK + 1);
    assert!(import(&db, AniList, prior.to_string()).expect("migrate both records"));
    let connected = info(&db, AniList);
    assert_eq!(connected.count, 2);
    assert!(connected.link.expect("original title").automatic);

    let path = portable_book(&dir);
    crate::data::backup::restore(&db, &path.display().to_string(), true).expect("restore");
    crate::data::sqlite::evict_path(&db);
    let id = Connection::open(&db)
        .expect("open restored library")
        .query_row("SELECT id FROM books WHERE title='Unrelated'", [], |r| {
            r.get::<_, u32>(0)
        })
        .expect("restored title");
    assert_eq!(id, BOOK + 1);
    assert!(import(&db, AniList, prior.to_string()).expect("retry vault cleanup after restore"));
    let account = accounts(&db, Some(id))
        .expect("read restored associations")
        .into_iter()
        .find(|a| a.tracker == AniList)
        .expect("AniList");
    assert!(
        account.link.is_none(),
        "a numeric slot alone is not permission to track a new edition"
    );
    assert_eq!(account.revision, connected.revision);
    assert!(info(&db, AniList).link.expect("existing title").automatic);
    let list = linked(&db, AniList, &account.revision).expect("linked books");
    assert_eq!(list.len(), 1);
    assert_eq!(list[0].book_id, BOOK);
    assert!(matches!(
        review_progress(&db, AniList, &account.revision, vec![id]),
        Err(code) if code == "tracking.stale"
    ));
    let mut enable = request(&db, AniList, TrackingAction::Automatic);
    enable.book_id = Some(id);
    enable.enabled = Some(true);
    assert_eq!(change(&db, enable), Err("tracking.stale".into()));
    let (_, requests) = provider(ANILIST, vec![], || {
        record(&db, id, 4, 10, false).expect("read unrelated book")
    });
    assert!(requests.is_empty());

    let sql = Connection::open(&db).expect("library");
    sql.execute("UPDATE books SET favorite=1", [])
        .expect("select both books");
    let (links, _) =
        sync_manifest(&sql, |book| Ok(format!("fixture-{book}"))).expect("export links");
    assert_eq!(links.len(), 1);
    assert_eq!(links[0]["mediaId"], 21);
    assert_eq!(links[0]["bookGlobalId"], format!("fixture-{BOOK}"));

    let mut link = request(&db, AniList, TrackingAction::Link);
    link.book_id = Some(id);
    link.title = Some(TrackerTitle {
        id: "22".into(),
        title: "New work".into(),
        chapters: 1,
    });
    let (result, calls) = provider(
        ANILIST,
        vec![json(r#"{"data":{"Media":{"mediaListEntry":null}}}"#)],
        || change(&db, link),
    );
    result.expect("explicit fresh link");
    assert_eq!(calls.len(), 1);
    authenticated(&calls);
    let fresh = accounts(&db, Some(id))
        .expect("rebound account")
        .into_iter()
        .find(|a| a.tracker == AniList)
        .expect("AniList")
        .link
        .expect("manual association");
    assert_eq!(fresh.title.title, "New work");
    assert!(!fresh.automatic && fresh.last.is_none());
    assert!(!import(&db, AniList, prior.to_string()).expect("never overwrite a newer link"));
}

fn pre_upgrade_snapshot(sql: &Connection, prior: &Value) -> String {
    let revision = "a".repeat(32);
    let sealed =
        crate::data::credentials::seal_tracker(sql, AniList.key(), &revision, &prior.to_string())
            .expect("old sealed snapshot");
    sql.execute(
        "INSERT INTO tracker_accounts(provider,revision,sealed) VALUES(?1,?2,?3)",
        rusqlite::params![AniList.key(), revision, sealed],
    )
    .expect("pre-upgrade account");
    revision
}

#[test]
fn old_sealed_links_are_quarantined_before_the_missing_id_can_be_assigned() {
    use crate::data::sqlite;
    let (_dir, db) = library();
    let sql = Connection::open(&db).expect("library");
    let prior = legacy_with_missing(BOOK + 1);
    let revision = pre_upgrade_snapshot(&sql, &prior);

    let migrated = info(&db, AniList);
    assert!(migrated.link.expect("existing link").automatic);
    assert_eq!(migrated.count, 2);
    assert_ne!(migrated.revision, revision);
    let stored = storage::read(&db, AniList)
        .expect("read migrated account")
        .snapshot
        .expect("authenticated")
        .expect("account");
    let encoded = stored.encode().expect("snapshot");
    assert_eq!(encoded.len(), prior.to_string().len());
    let payload: Value = serde_json::from_str(&encoded).expect("preserved record");
    assert!(payload["token"] == prior["token"]);
    let mut retained = prior["books"][1].clone();
    let old_id = retained
        .as_object_mut()
        .expect("binding")
        .remove("book")
        .expect("legacy ID");
    retained["held"] = old_id;
    assert!(payload["books"][1] == retained);
    assert!(payload["books"][0] == prior["books"][0]);
    assert!(!import(&db, AniList, payload.to_string()).expect("reject internal format from vault"));
    let mut ambiguous = payload;
    ambiguous["books"][1]["book"] = value!(BOOK + 1);
    assert!(snapshot::Snapshot::decode(AniList, &ambiguous.to_string()).is_err());
    sql.execute("INSERT INTO books(digest,title,author,chapter_count) VALUES(randomblob(32),'Other','Fixture',1)", [])
        .expect("later import");
    assert_eq!(sql.last_insert_rowid(), i64::from(BOOK + 1));
    drop(sql);
    sqlite::evict_path(&db);
    assert!(import(&db, AniList, prior.to_string()).expect("idempotent legacy retry"));
    assert_eq!(info(&db, AniList).revision, migrated.revision);
    assert!(
        accounts(&db, Some(BOOK + 1))
            .expect("reopened accounts")
            .into_iter()
            .all(|account| account.link.is_none())
    );
}

#[test]
fn portable_restore_repairs_an_unread_account_only_with_the_committed_book() {
    use crate::data::{restore::PreparedRestore, sqlite};

    let (dir, db) = library();
    let path = portable_book(&dir);
    let sql = Connection::open(&db).expect("library");
    let raw = legacy_with_missing(BOOK + 1);
    let original = pre_upgrade_snapshot(&sql, &raw);
    sql.execute_batch(
        "ALTER TABLE saved_media_activity DROP COLUMN part_digest;
                       PRAGMA user_version=56;",
    )
    .expect("previous library version");
    sqlite::evict_path(&db);
    let sealed = || {
        sql.query_row(
            "SELECT revision,sealed FROM tracker_accounts WHERE provider=?1",
            [AniList.key()],
            |r| Ok((r.get::<_, String>(0)?, r.get::<_, Vec<u8>>(1)?)),
        )
        .expect("read sealed record")
    };
    let before = sealed();
    let version = || {
        sql.pragma_query_value(None, "user_version", |row| row.get::<_, u32>(0))
            .expect("library version")
    };
    let plan = || PreparedRestore::path(&path).expect("read snapshot");
    let preview = plan().preview(&db).expect("preview");
    assert_eq!(preview.report.added, 1);
    assert_eq!(version(), 56);
    assert!(sealed() == before);
    let apply = || {
        plan()
            .confirm(&db, &preview.preview_id)
            .expect("confirm")
            .apply()
    };

    sql.execute_batch(
        "CREATE TRIGGER interrupt_restore AFTER INSERT ON books
        BEGIN SELECT RAISE(ABORT,'interrupted'); END;",
    )
    .expect("interrupt insert");
    assert!(apply().is_err());
    assert!(sealed() == before);
    sql.execute_batch("DROP TRIGGER interrupt_restore")
        .expect("retry");
    assert_eq!(apply().expect("apply after rollback").added, 1);
    assert!(version() > 56);
    assert_ne!(sealed().0, original);
    drop(sql);
    sqlite::evict_path(&db);
    assert!(import(&db, AniList, raw.to_string()).expect("finish legacy cleanup"));
    let current = info(&db, AniList);
    assert!(current.link.expect("original grant").automatic);
    assert_eq!(current.count, 2);
    assert!(
        accounts(&db, Some(BOOK + 1))
            .expect("inserted book")
            .iter()
            .all(|a| a.link.is_none())
    );
}

#[test]
fn restore_cannot_replace_an_unverifiable_sealed_tracker() {
    use crate::data::restore::PreparedRestore;

    let (dir, db) = library();
    let path = portable_book(&dir);
    let sql = Connection::open(&db).expect("library");
    let revision = pre_upgrade_snapshot(&sql, &legacy_with_missing(BOOK + 1));
    sql.execute(
        "UPDATE tracker_accounts SET sealed=x'01' WHERE provider=?1",
        [AniList.key()],
    )
    .expect("damaged credential");
    let restore = || {
        PreparedRestore::path(&path)
            .expect("archive")
            .merge(&db, true)
    };
    assert_eq!(
        restore().expect_err("do not claim an unchecked ID"),
        "profile.storage"
    );
    let unchanged: bool = sql
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM tracker_accounts WHERE revision=?1 AND sealed=x'01')
         AND (SELECT count(*) FROM books)=1",
            [revision],
            |r| r.get(0),
        )
        .expect("original account and library");
    assert!(unchanged);

    change(&db, request(&db, AniList, TrackingAction::Disconnect)).expect("explicit reset");
    assert_eq!(restore().expect("retry after reset").added, 1);
    assert!(!info(&db, AniList).connected);
}

#[test]
fn an_os_vault_arriving_after_legacy_and_portable_restores_uses_the_original_library() {
    use crate::data::{restore::PreparedRestore, sqlite};

    let (dir, db) = library();
    let raw = legacy_with_missing(BOOK + 1).to_string();
    assert!(!import(&db, AniList, "{".into()).expect("defer damaged vault"));
    assert!(import(&db, Kitsu, legacy(Kitsu)).expect("other account"));
    change(&db, request(&db, Kitsu, TrackingAction::Disconnect)).expect("sign out");
    let signed_out = info(&db, Kitsu).revision;

    let path = dir.dir.path().join("legacy.json");
    std::fs::write(
        &path,
        br#"{"books":[{"sourceId":77,"key":"book","title":"Later",
        "chapters":[{"key":"chapter","name":"One"}]}]}"#,
    )
    .expect("legacy archive");
    for archive in [path, portable_book(&dir)] {
        let plan = || PreparedRestore::path(&archive).expect("read archive");
        let preview = plan().preview(&db).expect("review");
        assert_eq!(preview.report.added, 1);
        let approved = plan().confirm(&db, &preview.preview_id).expect("approve");
        assert_eq!(approved.apply().expect("apply").added, 1);
        assert_eq!(plan().merge(&db, true).expect("replay").added, 0);
    }
    sqlite::evict_path(&db);
    let sql = Connection::open(&db).expect("reopen");
    let id: u32 = sql
        .query_row("SELECT id FROM books WHERE title='Later'", [], |r| r.get(0))
        .expect("restored book");
    assert_eq!(id, BOOK + 1);
    let mut unseen = legacy_with_missing(BOOK + 2);
    unseen["provider"] = value!(MyAnimeList.key());
    assert!(import(&db, MyAnimeList, unseen.to_string()).expect("first vault read"));
    assert!(
        info(&db, MyAnimeList)
            .link
            .expect("original book")
            .automatic
    );
    assert!(
        accounts(&db, Some(BOOK + 2))
            .expect("portable title")
            .iter()
            .all(|a| a.link.is_none())
    );
    assert!(import(&db, AniList, raw.clone()).expect("repaired legacy vault"));
    let account = info(&db, AniList);
    assert!(account.link.expect("old grant").automatic);
    assert_eq!(account.count, 2);
    assert!(import(&db, AniList, raw).expect("cleanup retry"));
    assert_eq!(info(&db, AniList).revision, account.revision);
    assert!(import(&db, Kitsu, legacy(Kitsu)).expect("retire disconnected vault"));
    let disconnected = info(&db, Kitsu);
    assert!(!disconnected.connected);
    assert_eq!(disconnected.revision, signed_out);
    assert!(
        accounts(&db, Some(id))
            .expect("restored book")
            .iter()
            .all(|a| a.link.is_none())
    );
    let (_, requests) = provider(ANILIST, vec![], || {
        record(&db, id, 4, 10, false).expect("reading")
    });
    assert!(requests.is_empty());
}

#[test]
fn a_book_created_during_the_import_reservation_cannot_claim_a_legacy_grant() {
    let (_dir, db) = library();
    let sql = Connection::open(&db).expect("library");
    sql.execute_batch(
        "CREATE TRIGGER late_book BEFORE INSERT ON tracker_operations
         BEGIN
            INSERT INTO books(digest,title,author,chapter_count)
            VALUES(randomblob(32),'Later edition','Fixture',1);
         END;",
    )
    .expect("insert after owner capture");
    let raw = legacy_with_missing(BOOK + 1).to_string();
    assert!(import(&db, AniList, raw.clone()).expect("migrate without adopting the new book"));
    sql.execute_batch("DROP TRIGGER late_book")
        .expect("restore normal operations");
    let next: u32 = sql
        .query_row(
            "SELECT id FROM books WHERE title='Later edition'",
            [],
            |r| r.get(0),
        )
        .expect("inserted ID");
    assert_eq!(next, BOOK + 1);
    let current = info(&db, AniList);
    assert!(current.link.expect("existing book").automatic);
    assert!(import(&db, AniList, raw).expect("repeat migration after insertion"));
    assert_eq!(info(&db, AniList).revision, current.revision);
    assert!(
        accounts(&db, Some(next))
            .expect("later edition")
            .iter()
            .all(|account| account.link.is_none())
    );
}

#[test]
fn an_edition_change_during_legacy_import_rolls_back_without_consuming_the_vault() {
    let (_dir, db) = library();
    let sql = Connection::open(&db).expect("library");
    sql.execute_batch(
        "CREATE TRIGGER replace_edition BEFORE INSERT ON tracker_accounts
        BEGIN UPDATE books SET digest=randomblob(32); END;",
    )
    .expect("simulate replacement");
    let prior = legacy_with_missing(u32::MAX);
    assert_eq!(
        import(&db, AniList, prior.to_string()),
        Err("tracking.stale".into())
    );
    assert!(!info(&db, AniList).connected);
    sql.execute_batch("DROP TRIGGER replace_edition")
        .expect("retry without race");
    assert!(import(&db, AniList, prior.to_string()).expect("retry migration"));
    assert!(info(&db, AniList).link.expect("original edition").automatic);
    let last: u32 = sql
        .query_row(
            "SELECT seq FROM sqlite_sequence WHERE name='books'",
            [],
            |r| r.get(0),
        )
        .expect("book sequence");
    assert_eq!(last, BOOK);
}

#[test]
fn large_legacy_migration_and_rollback_preserve_the_old_account() {
    let (_dir, db) = library();
    let mut snapshot: Value = serde_json::from_str(&legacy(AniList)).expect("fixture");
    let mut row = snapshot["books"][0].clone();
    row["title"] = value!("星".repeat(300));
    snapshot["books"] = Value::Array(
        (1..=2000)
            .map(|book| {
                let mut item = row.clone();
                item["book"] = value!(book);
                item
            })
            .collect(),
    );
    let raw = snapshot.to_string();
    assert!(raw.len() > 1_000_000);
    assert!(import(&db, AniList, raw).expect("large"));
    let initial = info(&db, AniList);
    assert_eq!(initial.count, 2000);
    let sql = Connection::open(&db).expect("db");
    sql.execute_batch("CREATE TRIGGER stop_disconnect BEFORE UPDATE OF sealed ON tracker_accounts BEGIN SELECT RAISE(ABORT,'private'); END;").expect("failure");
    assert_eq!(
        change(&db, request(&db, AniList, TrackingAction::Disconnect)),
        Err("tracking.storage".into())
    );
    let after = info(&db, AniList);
    assert_eq!(after.revision, initial.revision);
    assert_eq!(after.count, initial.count);
}

#[test]
fn automatic_failures_stay_local_to_the_account_and_do_not_block_reading() {
    let (_dir, db) = library();
    assert!(import(&db, MyAnimeList, legacy(MyAnimeList)).expect("import"));
    let (result, requests) = provider(
        MAL,
        vec![Reply(401, TOKEN.as_bytes().to_vec(), None)],
        || record(&db, BOOK, 3, 10, false),
    );
    assert_eq!(result, Ok(()));
    assert_eq!(requests.len(), 1);
    assert_eq!(info(&db, MyAnimeList).issue, Some(TrackIssue::Credentials));
    assert_eq!(info(&db, AniList).issue, None);
    automatic(&db, MyAnimeList, false).expect("disable");
    assert_eq!(info(&db, MyAnimeList).issue, None);
    assert!(record("", BOOK, 3, 10, true).is_ok());
}

#[test]
fn withdrawing_automatic_consent_during_lookup_blocks_only_the_automatic_push() {
    let current =
        r#"{"id":21,"my_list_status":{"status":"reading","num_chapters_read":2,"score":6}}"#;
    for (enabled, wifi) in [(false, false), (true, true)] {
        let (_dir, db) = library();
        assert!(import(&db, MyAnimeList, legacy(MyAnimeList)).expect("import"));
        let old = sync_policy(&db, "load", false, 0, false).expect("policy");
        let other = db.clone();
        let mut first = true;
        let (_, requests) = provider_with(
            MAL,
            vec![
                json(current),
                json(current),
                json(r#"{"status":"reading","num_chapters_read":4}"#),
            ],
            move || {
                if first {
                    first = false;
                    sync_reviewed(&other, "save", &old, enabled, 0, wifi).expect("limit changed");
                }
            },
            || {
                record_network(&db, BOOK, 3, 10, false, false).expect("automatic");
                let account = info(&db, MyAnimeList);
                assert_eq!(account.issue, None);
                let link = account.link.expect("linked");
                assert!(link.automatic);
                assert_eq!(link.last.expect("unchanged").chapter, 2);
                let policy = sync_policy(&db, "load", false, 0, false).expect("policy");
                assert_eq!((policy.enabled, policy.wifi), (enabled, wifi));
                assert!(policy.history.is_empty());
                send(&db, MyAnimeList, 4, ReadingStatus::Reading, None).expect("manual");
            },
        );
        assert!(requests[0].line.starts_with("GET /v2/manga/21?"));
        assert!(requests[1].line.starts_with("GET /v2/manga/21?"));
        assert!(
            requests[2]
                .line
                .starts_with("PATCH /v2/manga/21/my_list_status ")
        );
        assert_eq!(form(&requests[2])["num_chapters_read"], "4");
    }
}

#[test]
fn rechecking_automatic_consent_does_not_reserve_the_interval_again() {
    let (_dir, db) = library();
    assert!(import(&db, MyAnimeList, legacy(MyAnimeList)).expect("import"));
    sync_policy(&db, "save", true, 15, true).expect("wifi only");
    let current =
        r#"{"id":21,"my_list_status":{"status":"reading","num_chapters_read":2,"score":6}}"#;
    let (_, requests) = provider(
        MAL,
        vec![
            json(current),
            json(r#"{"status":"reading","num_chapters_read":3}"#),
        ],
        || {
            record_network(&db, BOOK, 3, 10, false, true).expect("eligible");
            record_network(&db, BOOK, 4, 10, false, true).expect("within interval");
        },
    );
    assert_eq!(form(&requests[1])["num_chapters_read"], "3");
    let policy = sync_policy(&db, "load", false, 0, false).expect("history");
    assert_eq!(policy.history.len(), 1);
    assert!(policy.history[0].automatic && policy.history[0].success);
}

#[test]
fn errors_are_stable_and_never_echo_provider_content_or_follow_redirects() {
    let (_dir, db) = library();
    for (status, code) in [
        (400, "rejected"),
        (401, "credentials"),
        (403, "credentials"),
        (404, "unavailable"),
        (409, "rejected"),
        (422, "rejected"),
        (429, "busy"),
        (500, "unavailable"),
        (307, "unavailable"),
        (200, "invalidResponse"),
    ] {
        let reply = Reply(
            status,
            TOKEN.as_bytes().to_vec(),
            Some("/unexpected".into()),
        );
        let (actual, r) = provider(ANILIST, vec![reply], || connect(&db, sign_in(AniList)));
        assert_eq!(actual, Err(format!("tracking.{code}")));
        assert_eq!(r.len(), 1);
    }
    let (actual, _) = provider(
        ANILIST,
        vec![json(r#"{"errors":[{"message":"private"}]}"#)],
        || connect(&db, sign_in(AniList)),
    );
    assert_eq!(actual, Err("tracking.rejected".into()));
    let reflected =
        value!({"data":{"Viewer":{"id":12,"name":format!("Bearer {TOKEN}")}}}).to_string();
    let (actual, _) = provider(ANILIST, vec![json(&reflected)], || {
        connect(&db, sign_in(AniList))
    });
    assert_eq!(actual, Err("tracking.invalidResponse".into()));
}

#[test]
fn stale_and_malformed_commands_never_initiate_remote_writes() {
    let (_dir, db) = library();
    assert!(import(&db, AniList, legacy(AniList)).expect("seed"));
    let mut input = request(&db, AniList, TrackingAction::Send);
    let old = input.revision.clone();
    assert_eq!(change(&db, input.clone()), Err("tracking.rejected".into()));
    input.reading = Some(Reading {
        chapter: 0,
        status: ReadingStatus::Reading,
        score: Some(11),
    });
    assert_eq!(change(&db, input.clone()), Err("tracking.rejected".into()));
    input.reading.as_mut().expect("reading").score = None;
    automatic(&db, AniList, false).expect("disable");
    assert_eq!(change(&db, input), Err("tracking.stale".into()));
    assert_eq!(
        search(&db, AniList, &old, "entry"),
        Err("tracking.stale".into())
    );
    assert_eq!(
        search(
            &db,
            AniList,
            &info(&db, AniList).revision,
            &"😀".repeat(101)
        ),
        Err("tracking.rejected".into())
    );
}

#[test]
fn competing_changes_fail_cleanly_and_expired_reservations_cannot_push() {
    let (_dir, db) = library();
    assert!(import(&db, MyAnimeList, legacy(MyAnimeList)).expect("import"));
    let other = db.clone();
    let current =
        r#"{"id":21,"my_list_status":{"status":"reading","num_chapters_read":2,"score":6}}"#;
    let (result, requests) = provider_with(
        MAL,
        vec![json(current)],
        move || {
            let disconnect = request(&other, MyAnimeList, TrackingAction::Disconnect);
            assert_eq!(change(&other, disconnect), Err("tracking.busy".into()));
            Connection::open(&other).expect("db").execute(
            "UPDATE tracker_operations SET deadline=unixepoch()-1 WHERE provider='myAnimeList'",[]
        ).expect("simulate worker interruption");
            automatic(&other, MyAnimeList, false).expect("recover after interrupted reservation");
        },
        || send(&db, MyAnimeList, 3, ReadingStatus::Reading, None),
    );
    assert_eq!(result, Err("tracking.stale".into()));
    assert_eq!(requests.len(), 1);
    let link = info(&db, MyAnimeList).link.expect("linked");
    assert!(!link.automatic);
    assert_eq!(link.last.expect("progress").chapter, 2);
}
