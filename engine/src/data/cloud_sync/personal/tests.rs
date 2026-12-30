use super::*;

fn combine(remote: &Value, local: Value) -> Result<Value, String> {
    merge::combine(remote, local, None, None).map(|(value, _)| value)
}

#[test]
fn old_profile_defaults_keep_content_and_automation_private() {
    let dir = tempfile::tempdir().expect("temporary library directory");
    let db = dir.path().join("personal.db").display().to_string();
    let initial = status(&db).expect("read sync status");
    assert!(!initial.connected);
    let prefs = initial.selection;
    assert!(prefs.books && prefs.chapters && prefs.progress);
    assert!(!prefs.content && !prefs.launch && !prefs.changes && !prefs.tracking && !prefs.reader);
    assert!(
        !PersonalSelection {
            chapters: false,
            content: true,
            ..prefs
        }
        .valid()
    );
    assert!(
        !PersonalSelection {
            books: false,
            chapters: false,
            progress: false,
            ..prefs
        }
        .valid()
    );
    let origin = "https://fixture.supabase.co";
    for key in ["sb_secret_fake", "service_role"] {
        assert!(matches!(
            configure(&db, initial.revision, origin.into(), key.into(), None),
            Err(error) if error == INVALID
        ));
    }
    let public = "sb_publishable_test_fixture";
    let next = configure(&db, initial.revision, origin.into(), public.into(), None)
        .expect("configure test account");
    assert!(
        !serde_json::to_string(&next)
            .expect("encode JSON")
            .contains(public)
    );
    assert!(matches!(export(&db, initial.revision), Err(error) if error == CHANGED));
    let exported: Value =
        serde_json::from_str(&export(&db, next.revision).expect("export test settings"))
            .expect("decode JSON");
    assert_eq!(exported, json!({"url":origin, "key":public, "version":1}));
    assert!(matches!(
        select(&db, next.revision, prefs, "https://other.supabase.co".into()),
        Err(error) if error == CHANGED
    ));
    assert!(matches!(
        select(&db, next.revision, PersonalSelection { launch:true, ..prefs }, next.url),
        Err(error) if error == ACCOUNT
    ));
    assert_eq!(
        status(&db).expect("read sync status").revision,
        next.revision
    );
}

#[cfg(not(target_os = "windows"))]
fn unlock_fixture(db: &str) -> String {
    use credentials::device;
    let slot = device::slot(db).expect("private test vault");
    device::unlock(db, device::create(db).expect("new test key")).expect("unlock");
    slot
}

#[test]
fn drive_sign_out_invalidates_a_fetched_manifest_before_local_apply() {
    use crate::data::{cloud_sync, drive};

    let (_dir, db, _) = super::super::tests::library();
    #[cfg(not(target_os = "windows"))]
    let slot = unlock_fixture(&db);
    let revision = cloud_sync::revision(&db).expect("cloud state");
    let grant = drive::save_token(&db, "synthetic-access", None, revision).expect("test grant");
    let initial = status(&db).expect("personal state");
    let chosen = activate(&db, initial.revision, PersonalProvider::Drive).expect("select Drive");
    let lease = Lease::enter(&db).expect("start sync");
    let local = transaction(&db, Deferred, |conn| read(conn, Some(chosen.revision)))
        .expect("capture grant");
    let commit_guard = || transaction(&db, Immediate, |conn| guard(conn, &local, None, &lease));
    commit_guard().expect("same grant");
    let signed_out = drive::disconnect(&db, grant.revision).expect("disconnect Drive");
    assert_eq!(status(&db).expect("settings").revision, chosen.revision);
    assert_eq!(commit_guard().expect_err("disconnected grant"), CHANGED);
    drive::save_token(&db, "another-grant", None, signed_out.revision).expect("new grant");
    assert_eq!(commit_guard().expect_err("replacement grant"), CHANGED);
    #[cfg(not(target_os = "windows"))]
    credentials::device::release_slot(&slot);
}

#[test]
fn tracker_connected_during_fetch_cannot_inherit_unreviewed_links() {
    use crate::data::service_fixture::{self, provider, provider_with};
    use crate::domain::tracking::Tracker;

    let (_dir, db, book) = super::super::tests::library();
    #[cfg(not(target_os = "windows"))]
    let slot = unlock_fixture(&db);
    let origin = "https://fixture.supabase.co";
    let session: ProjectSession = serde_json::from_value(json!({
        "projectUrl":origin,"accessToken":"fixture-only","userId":"synthetic"
    }))
    .expect("synthetic session");
    let first = status(&db).expect("initial state");
    let (signed, key) = transaction(&db, Immediate, |conn| {
        conn.execute("UPDATE books SET favorite=1 WHERE id=?1", [book])
            .expect("favorite");
        let signed = replace(
            conn,
            first.revision,
            origin,
            "sb_publishable_test_fixture",
            None,
            Some(&session),
        )?;
        Ok((signed, manifest::book_key(conn, book)?))
    })
    .expect("prepare sync");
    let prefs = PersonalSelection {
        books: false,
        chapters: false,
        progress: false,
        tracking: true,
        ..PersonalSelection::default()
    };
    let state = select(&db, signed.revision, prefs, origin.into()).expect("enable tracking sync");
    let response = json!([{"updated_at":1,"manifest":{"version":1,"tracking":[{
        "bookGlobalId":key,"siteId":2,"mediaId":21,"title":"Fixture title"
    }]}}])
    .to_string();
    let sync = || {
        run(
            &db,
            state.revision,
            origin.into(),
            PersonalTrigger::Manual,
            false,
            None,
        )
    };
    let tracker = Tracker::AniList;
    let other = db.clone();
    let (outcome, requests) = provider_with(
        origin,
        vec![service_fixture::json(&response)],
        move || {
            let account = json!({"provider":"aniList","token":"synthetic-tracker-session",
                "id":"8","name":"Reader","books":[]});
            assert!(
                tracking::import(&other, tracker, account.to_string()).expect("connect tracker")
            );
        },
        sync,
    );
    assert!(matches!(outcome, Err(code) if code == CHANGED));
    assert_eq!(requests.len(), 1);
    let account = || {
        tracking::accounts(&db, Some(book))
            .expect("read tracker")
            .into_iter()
            .find(|a| a.tracker == tracker)
            .expect("AniList")
    };
    let current = account();
    assert!(current.connected && current.link.is_none());
    assert_eq!(
        status(&db).expect("no acknowledgement").revision,
        state.revision
    );
    let (retry, _) = provider(origin, vec![service_fixture::json(&response)], sync);
    assert_eq!(retry.expect("fresh sync").applied, 1);
    let link = account().link.expect("reviewable imported link");
    assert!(!link.automatic && link.last.is_none());
    #[cfg(not(target_os = "windows"))]
    credentials::device::release_slot(&slot);
}

#[test]
fn preserves_unknown_fields_and_merges_membership_and_chapter_flags_once() {
    let remote = json!({
        "version":1, "future":{"flags":[3,4]},
        "books":[{"globalId":"7|b","sourceId":7,"key":"b","title":"Other device",
                  "categories":["Shared"],"extra":42}],
        "categories":[{"categoryId":1,"name":"Shared","order":4}],
        "chapters":[{"globalId":"7|c","bookGlobalId":"7|b","key":"c","name":"First",
                     "read":true,"content":"retained","lastPageRead":13,"translator":"Other"}],
        "readerSettings":{"unsupported":true},
        "tracking":[{"siteId":5,"mediaId":12,"bookGlobalId":"7|b","score":4}]
    });
    let local = json!({
        "books":[{"globalId":"7|b","sourceId":7,"key":"b","title":"Local",
                  "categories":["New","Shared"],"favorite":true}],
        "categories":[{"categoryId":1,"name":"New"}],
        "chapters":[{"globalId":"7|c","bookGlobalId":"7|b","key":"c","name":"Another",
                     "read":false,"bookmark":true,"content":"different","lastPageRead":2}]
    });
    let once = combine(&remote, local.clone()).expect("merge sync records");
    let mut expected = remote;
    expected["books"][0]["categories"] = json!(["Shared", "New"]);
    expected["books"][0]["favorite"] = json!(true);
    expected["categories"]
        .as_array_mut()
        .expect("mutable JSON array")
        .push(json!({"categoryId":2,"name":"New"}));
    expected["chapters"][0]["bookmark"] = json!(true);
    assert_eq!(once, expected);
    assert_eq!(combine(&once, local).expect("merge sync records"), once);
}

#[test]
fn histories_match_by_book_and_chapter_including_legacy_key_only_rows() {
    let remote = json!({"progress":[
        {"bookGlobalId":"7|b","chapterKey":"a","lastRead":100,"timeRead":600,"progress":0.2},
        {"bookGlobalId":"7|b","chapterGlobalId":"7|z","chapterKey":"z","lastRead":300,
         "progress":0.7,"custom":true}
    ]});
    let local = json!({"progress":[
        {"bookGlobalId":"7|b","chapterGlobalId":"7|a","chapterKey":"a","lastRead":200,"progress":0.5},
        {"bookGlobalId":"7|b","chapterGlobalId":"7|z","chapterKey":"z","lastRead":250,"progress":0.9}
    ]});
    let merged = combine(&remote, local.clone()).expect("merge sync records");
    assert_eq!(merged["progress"].as_array().expect("JSON array").len(), 2);
    assert_eq!(merged["progress"][0]["timeRead"], 600);
    assert_eq!(merged["progress"][0]["progress"], 0.5);
    assert_eq!(merged["progress"][1], remote["progress"][1]);
    assert_eq!(combine(&merged, local).expect("merge sync records"), merged);
}

#[test]
fn conflicting_identities_duplicate_rows_and_invalid_lists_are_rejected() {
    let book = json!({"globalId":"7|b","sourceId":7,"key":"b","title":"Title"});
    let local = json!({"books":[book]});
    for remote in [
        json!({"books":[book,book]}),
        json!({"books":[{"globalId":"7|b","sourceId":8,"key":"b"}]}),
        json!({"books":[{"globalId":"7|b","sourceId":7,"key":"other"}]}),
    ] {
        assert_eq!(
            combine(&remote, local.clone())
                .expect_err("reject invalid request to merge sync records"),
            CONFLICT
        );
    }
    assert_eq!(
        combine(&json!({"books":{}}), local.clone())
            .expect_err("reject invalid request to merge sync records"),
        INVALID
    );
    let oversized = json!({"books":vec![book;2001]});
    assert_eq!(
        combine(&oversized, local).expect_err("reject invalid request to merge sync records"),
        LIMIT
    );
}

#[test]
fn deleted_books_and_their_children_do_not_reappear() {
    let remote = json!({"tombstones":[{"itemType":"BOOK","globalId":"7|gone","deletedAt":700}]});
    let local = json!({
        "books":[{"globalId":"7|gone","key":"gone","sourceId":7}],
        "chapters":[{"globalId":"7|ch","bookGlobalId":"7|gone","key":"ch"}],
        "progress":[{"bookGlobalId":"7|gone","chapterGlobalId":"7|ch","chapterKey":"ch"}],
        "tracking":[{"bookGlobalId":"7|gone","siteId":1,"mediaId":2}]
    });
    let result = combine(&remote, local).expect("merge sync records");
    assert_eq!(result["tombstones"], remote["tombstones"]);
    for key in ["books", "chapters", "progress", "tracking"] {
        assert!(result.get(key).is_none_or(|rows| rows == &json!([])));
    }
}

#[test]
fn book_and_chapter_tombstones_only_block_matching_edits() {
    let remote = json!({"tombstones":[
        {"itemType":"CHAPTER","globalId":"7|book"},
        {"itemType":"BOOK","globalId":"7|one"},
        {"itemType":"CHAPTER","globalId":"7|two"}
    ]});
    let local = json!({
        "books":[{"globalId":"7|book","key":"book","sourceId":7}],
        "chapters":[
            {"globalId":"7|one","bookGlobalId":"7|book","key":"one","bookmark":true},
            {"globalId":"7|two","bookGlobalId":"7|book","key":"two","read":true}
        ],
        "progress":[
            {"bookGlobalId":"7|book","chapterGlobalId":"7|one","chapterKey":"one","lastRead":42},
            {"bookGlobalId":"7|book","chapterGlobalId":"7|two","chapterKey":"two","lastRead":43}
        ],
        "tracking":[{"bookGlobalId":"7|book","siteId":1,"mediaId":2}]
    });
    let merged = combine(&remote, local.clone()).expect("merge typed removals");
    assert_eq!(merged["tombstones"], remote["tombstones"]);
    assert_eq!(merged["books"], local["books"]);
    assert_eq!(merged["tracking"], local["tracking"]);
    for group in ["chapters", "progress"] {
        assert_eq!(merged[group], json!([local[group][0]]));
    }
}

#[test]
fn reader_merge_uses_per_field_baseline_and_stats_do_not_double_count() {
    let base = PersonalReader {
        font_size: 16,
        line_height: 24,
        paragraph_distance: 4,
        paragraph_indent: 0,
        immersive_mode: false,
    };
    let local = PersonalReader {
        font_size: 18,
        ..base
    };
    let remote = json!({
        "readerSettings":{"fontSize":20,"lineHeight":28,"paragraphDistance":4,
                          "paragraphIndent":0,"immersiveMode":true,"direction":"rtl"},
        "readingStats":{"minutes":300,"chapters":10,"booksCompleted":2,"streak":7,
                        "longestStreak":8,"lastReadDate":100,"future":1}
    });
    let stats = json!({"readingStats":{"minutes":60,"chapters":11,"booksCompleted":1,
                                       "streak":2,"longestStreak":3,"lastReadDate":200}});
    let (merged, view) = merge::combine(&remote, stats.clone(), Some(local), Some(base))
        .expect("merge sync records");
    assert!(
        view == Some(PersonalReader {
            line_height: 28,
            immersive_mode: true,
            ..local
        })
    );
    assert_eq!(merged["readerSettings"]["direction"], "rtl");
    assert_eq!(
        merged["readingStats"],
        json!({"minutes":300,"chapters":11,"booksCompleted":2,
        "streak":2,"longestStreak":8,"lastReadDate":200,"future":1})
    );
    assert_eq!(combine(&merged, stats).expect("merge sync records"), merged);
}
