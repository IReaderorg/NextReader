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
