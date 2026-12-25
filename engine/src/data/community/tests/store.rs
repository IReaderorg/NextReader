use super::*;

#[test]
fn catalog_and_badges_compute_filters_without_leaking_authentication() {
    let lib = signed();
    let index = r#"{"plugins":[null,{"id":"plugin.test","name":"Reading","type":"theme","monetization":{"type":"PAID","price":3.0}}]}"#;
    let (result, r) = provider(CATALOG, vec![json(index)], || plugins(&lib.db));
    let plugins = result.expect("catalog");
    assert_eq!(plugins.len(), 1);
    assert!(!plugins[0].is_free);
    assert_eq!(plugins[0].filter_type, "THEME");
    assert!(!r[0].headers.contains_key("authorization"));
    assert!(!r[0].headers.contains_key("apikey"));
    let data = r#"[{"id":"star","name":"Star","type":"purchasable","cost_spirit_stones":4}]"#;
    let (result, _) = provider(AUTH, vec![json(data)], || badges(&lib.db));
    let badges = result.expect("badges");
    assert!(badges[0].is_cosmetic && badges[0].is_purchasable);
}

#[test]
fn stones_and_proofs_are_checked_and_never_automatically_replayed() {
    let lib = signed();
    let responses = vec![
        json(r#"[{"amount":3,"type":"GIFT"}]"#),
        json(r#"{"already":false,"streak_day":2,"reward":4}"#),
        json(r#"{"ok":false,"reason":"private"}"#),
        json(r#"{"ok":true,"balance":11}"#),
        json(""),
    ];
    let (_, r) = provider(AUTH, responses, || {
        assert_eq!(
            transactions(&lib.db, 20).expect("transactions")[0].amount,
            3
        );
        assert_eq!(check_in(&lib.db).expect("checkin").reward, 4);
        let input = CommunitySpend {
            item_type: "badge".into(),
            item_id: "star".into(),
            cost: 3,
        };
        assert_eq!(
            spend(&lib.db, input.clone()).expect_err("denied"),
            "community.spend"
        );
        assert_eq!(spend(&lib.db, input).expect("spend"), 11);
        submit_proof(
            &lib.db,
            CommunityProofDraft {
                badge_id: "star".into(),
                transaction_id: "123".into(),
                payment_method: "cash".into(),
                proof_image_url: String::new(),
            },
        )
        .expect("submit");
    });
    assert_eq!(query(&r[0])["user_id"], format!("eq.{USER}"));
    assert_eq!(body(&r[4])["status"], "PENDING");
    assert_eq!(body(&r[4])["user_id"], USER);
}

#[test]
fn registration_requires_an_authoritative_developer_badge_or_admin() {
    let lib = signed();
    let mut replies = profile_rows(false);
    replies.extend([
        json(PROFILE),
        json(r#"[{"badge_id":"dev-1","badge_name":"Writer"}]"#),
        json("false"),
        json("[]"),
        json(r#"[{"plugin_id":"abc.dev","plugin_name":"Example"}]"#),
        json("[]"),
    ]);
    let input = CommunityPluginDraft {
        plugin_id: "abc.dev".into(),
        plugin_name: "Example".into(),
        plugin_version: "1.0.0".into(),
        description: String::new(),
        monetization_type: "free".into(),
    };
    let (_, r) = provider(AUTH, replies, || {
        assert_eq!(
            register_plugin(&lib.db, input.clone()).expect_err("denied"),
            "community.developerOnly"
        );
        let plugin = register_plugin(&lib.db, input).expect("register");
        assert_eq!(plugin.id, "abc.dev");
        assert!(developer_plugins(&lib.db).expect("mine").is_empty());
    });
    assert_eq!(body(&r[8])["is_published"], false);
    assert_eq!(body(&r[8])["developer_id"], USER);
}

#[test]
fn every_admin_action_rechecks_server_authority_and_uses_the_returned_proof() {
    let lib = signed();
    let proof = r#"[{"id":"proof-3","user_id":"account","badge_id":"badge","status":"APPROVED"}]"#;
    let mut replies = profile_rows(false);
    for after in [
        vec![json(proof)],
        vec![json(proof), json("true")],
        vec![json("[]")],
        vec![json(r#"[{"id":"art","status":"REJECTED"}]"#)],
        vec![json(r#"[{"id":"u","username":"N"}]"#)],
        vec![json("true")],
        vec![json("")],
    ] {
        replies.extend(profile_rows(true));
        replies.extend(after);
    }
    let (_, rows) = provider(AUTH, replies, || {
        assert_eq!(
            pending_proofs(&lib.db).expect_err("not admin"),
            "community.adminOnly"
        );
        assert_eq!(pending_proofs(&lib.db).expect("proofs").len(), 1);
        review_proof(
            &lib.db,
            CommunityModeration {
                target_id: "proof-3".into(),
                decision: ModerationStatus::Approved,
                rejection_reason: String::new(),
            },
        )
        .expect("review");
        pending_art(&lib.db).expect("art");
        review_art(
            &lib.db,
            CommunityModeration {
                target_id: "art".into(),
                decision: ModerationStatus::Rejected,
                rejection_reason: "reason".into(),
            },
        )
        .expect("review");
        assert_eq!(
            admin_users(&lib.db, None, 50).expect("users")[0].username,
            "N"
        );
        assign_badge(&lib.db, "u".into(), "badge".into()).expect("assign");
        announce(
            &lib.db,
            CommunityAnnouncementDraft {
                title: "Notice".into(),
                ..Default::default()
            },
        )
        .expect("post");
    });
    let grant = rows
        .iter()
        .find(|r| r.line.contains("/rpc/grant_badge_to_user"))
        .expect("grant");
    assert_eq!(
        body(grant),
        value!({"p_user_id":"account","p_badge_id":"badge"})
    );
    assert_eq!(
        rows.iter()
            .filter(|r| r.line.contains("/rpc/is_user_admin"))
            .count(),
        8
    );
}

#[test]
fn decisions_only_change_pending_items_and_stale_reviews_never_grant_a_badge() {
    let lib = signed();
    let mut replies = Vec::new();
    for changed in [
        "[]",
        "[]",
        r#"[{"id":"wrong","status":"APPROVED","user_id":"account","badge_id":"gold"}]"#,
    ] {
        replies.extend(profile_rows(true));
        replies.push(json(changed));
    }
    let decision = CommunityModeration {
        target_id: "entry".into(),
        decision: ModerationStatus::Approved,
        rejection_reason: String::new(),
    };
    let (_, rows) = provider(AUTH, replies, || {
        assert_eq!(
            review_proof(&lib.db, decision.clone()).expect_err("stale proof"),
            "community.conflict"
        );
        assert_eq!(
            review_art(&lib.db, decision.clone()).expect_err("stale art"),
            "community.conflict"
        );
        assert_eq!(
            review_proof(&lib.db, decision).expect_err("wrong proof"),
            PARTIAL
        );
    });
    for index in [4, 9, 14] {
        assert_eq!(query(&rows[index])["status"], "eq.PENDING");
        assert_eq!(query(&rows[index])["id"], "eq.entry");
    }
}

#[test]
fn local_statistics_need_consent_and_only_a_missing_rpc_triggers_legacy_fallback() {
    use crate::domain::{
        Chapter, Manuscript, import_book,
        statistics::{ReadingSession, record_reading},
    };
    let lib = signed();
    let book = import_book(
        &mut crate::data::sqlite::SqliteLibrary::open(&lib.db).expect("temporary library"),
        Manuscript {
            title: "Private story".into(),
            author: "Private author".into(),
            cover: None,
            chapters: vec![Chapter {
                title: "Private title".into(),
                text: "Private chapter text".into(),
            }],
        },
    )
    .expect("book");
    let reading = ReadingSession {
        local_hour: None,
        session_id: "private-session-1".into(),
        book_id: book.id,
        day: 20_000,
        index: 0,
        elapsed_ms: 133_000,
        progress: 1.0,
        listening: false,
    };
    record_reading(
        &mut crate::data::statistics::open(&lib.db).expect("statistics"),
        reading,
    )
    .expect("read chapter");
    let mut replies = vec![
        json(r#"[{"user_id":"reader-7","username":"U"}]"#),
        json(r#"[{"user_id":"other","total_donation_amount":3.5}]"#),
        reply(503),
        reply(404),
    ];
    replies.extend(profile_rows(false));
    replies.push(json(""));
    replies.push(json("{}"));
    let (_, rows) = provider(AUTH, replies, || {
        let board = reading_leaderboard(&lib.db, 10, 20).expect("ranks");
        assert_eq!(board[0].rank, 21);
        assert!(board[0].is_current_user);
        assert_eq!(
            donation_leaderboard(&lib.db, 5, 0).expect("donors")[0].total_donation_amount,
            3.5
        );
        assert_eq!(
            sync_reading_stats(&lib.db, 20000, false).expect_err("approval"),
            "community.consent"
        );
        for (totals, speed) in [(true, false), (false, true)] {
            assert_eq!(
                sync_reading_stats_with_speed(&lib.db, 20000, totals, speed)
                    .expect_err("both approvals required"),
                "community.consent"
            );
        }
        assert_eq!(
            sync_reading_stats(&lib.db, 20000, true).expect_err("offline"),
            "community.unavailable"
        );
        sync_reading_stats(&lib.db, 20000, true).expect("fallback");
        sync_reading_stats_with_speed(&lib.db, 20000, true, true).expect("approved speed");
    });
    let mut totals =
        value!({"p_minutes":2,"p_chapters":1,"p_books":1,"p_streak":1,"p_longest":1,"p_genres":0});
    assert_eq!(body(&rows[2]), totals);
    assert_eq!(body(&rows[3]), totals);
    assert_eq!(query(&rows[8])["on_conflict"], "user_id");
    assert_eq!(
        body(&rows[8]),
        value!({
            "user_id":USER, "username":"Reader", "total_reading_time_minutes":2,
            "total_chapters_read":1, "books_completed":1, "reading_streak":1
        })
    );
    totals["p_avg_wpm"] = value!(1); // Three words read in 133 seconds.
    assert_eq!(body(&rows[9]), totals);
    assert!(!rows.iter().any(|row| {
        String::from_utf8_lossy(&row.bytes)
            .to_lowercase()
            .contains("private")
    }));
}
