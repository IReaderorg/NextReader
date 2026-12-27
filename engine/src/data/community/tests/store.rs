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
            approval: Some(review_submission(&lib.db, "badge").expect("badge").approval),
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
                approval: Some(review_submission(&lib.db, "proof").expect("proof").approval),
            },
        )
        .expect("submit");
    });
    assert_eq!(query(&r[0])["user_id"], format!("eq.{USER}"));
    assert_eq!(
        body(&r[3]),
        value!({"p_item_type":"badge","p_item_id":"star","p_cost":3})
    );
    assert_eq!(body(&r[4])["status"], "PENDING");
    assert_eq!(body(&r[4])["user_id"], USER);
    assert!(body(&r[4]).get("approval").is_none());
}

#[test]
fn submission_previews_are_local_and_never_authorize_another_operation() {
    let lib = project();
    let db = &lib.db;
    save(db, Some(&session(AUTH, 1)));
    let (_, requests) = provider(AUTH, vec![], || {
        assert_eq!(
            review_submission(db, "other").err().as_deref(),
            Some(REJECTED)
        );
        let token = |kind| {
            let preview = review_submission(db, kind).expect("offline review");
            assert_eq!(preview.account, "reader@example.test");
            assert_eq!(preview.destination, AUTH);
            assert!(crate::domain::valid_position_revision(&preview.approval));
            preview.approval
        };
        let badge = token("badge");
        let proof = token("proof");
        let story = token("story");
        let art = token("art");
        let unrelated = CommunitySpend {
            item_type: "plugin".into(),
            item_id: "star".into(),
            cost: 3,
            approval: Some(badge.clone()),
        };
        assert_eq!(spend(db, unrelated).expect_err("wrong purchase"), REJECTED);
        for (approval, error) in [(None, REJECTED), (Some(art), STALE)] {
            let purchase = CommunitySpend {
                item_type: "BADGE".into(),
                item_id: "star".into(),
                cost: 3,
                approval: approval.clone(),
            };
            assert_eq!(spend(db, purchase).expect_err("badge"), error);
            let payment = CommunityProofDraft {
                badge_id: "star".into(),
                transaction_id: "123".into(),
                payment_method: "cash".into(),
                approval: approval.clone(),
                ..Default::default()
            };
            assert_eq!(submit_proof(db, payment).expect_err("proof"), error);
            let book = CommunityBookDraft {
                title: "Night".into(),
                chapter_content: "The night began.".into(),
                approval,
                ..Default::default()
            };
            assert_eq!(publish_book(db, book).expect_err("story"), error);
        }
        for approval in [None, Some(badge), Some(proof), Some(story)] {
            let error = if approval.is_some() { STALE } else { REJECTED };
            let draft = CommunityArtDraft {
                character_name: "Artist".into(),
                book_title: "Tales".into(),
                image_url: "https://public.example/image".into(),
                approval,
                ..Default::default()
            };
            assert_eq!(submit_art(db, draft).expect_err("art"), error);
        }
    });
    assert!(requests.is_empty());
}

#[test]
fn only_a_current_daily_check_in_review_can_submit_a_claim() {
    let lib = signed();
    let db = &lib.db;
    let review = || review_submission(db, "check_in").expect("check-in");
    let old = review();
    let settings = sync_config::load(db, None).expect("settings");
    sync_config::update(
        db,
        settings.revision,
        crate::domain::sync_config::SyncSettingsPatch {
            include_covers: Some(!settings.include_covers),
            ..Default::default()
        },
    )
    .expect("change revision");
    let (_, requests) = provider(AUTH, vec![], || {
        assert_eq!(claim_check_in(db, "").err().as_deref(), Some(REJECTED));
        let invalid = review_submission(db, "badge").expect("different action");
        for approval in [old.approval, invalid.approval] {
            assert_eq!(claim_check_in(db, &approval).err().as_deref(), Some(STALE));
        }
        let approved = review();
        save(db, Some(&session(AUTH, 0).replace(USER, "reader-8")));
        assert_eq!(
            claim_check_in(db, &approved.approval).err().as_deref(),
            Some(STALE)
        );
    });
    assert!(requests.is_empty());
    let approved = review();
    let (claim, requests) = provider(
        AUTH,
        vec![json(r#"{"already":true,"streak_day":3,"reward":1}"#)],
        || claim_check_in(db, &approved.approval),
    );
    assert!(claim.expect("claim").already_claimed);
    assert_eq!(requests.len(), 1);
    assert!(requests[0].line.contains("rpc/checkin_daily"));
    assert_eq!(body(&requests[0]), value!({}));
}

#[test]
fn badge_approval_cannot_survive_a_revision_or_session_change() {
    let lib = signed();
    let db = &lib.db;
    let purchase = || CommunitySpend {
        item_type: "BADGE".into(),
        item_id: "star".into(),
        cost: 3,
        approval: Some(review_submission(db, "badge").expect("preview").approval),
    };
    let input = purchase();
    let settings = sync_config::load(db, None).expect("settings");
    sync_config::update(
        db,
        settings.revision,
        crate::domain::sync_config::SyncSettingsPatch {
            include_covers: Some(!settings.include_covers),
            ..Default::default()
        },
    )
    .expect("change settings");
    let (result, _) = provider(AUTH, vec![], || spend(db, input));
    assert_eq!(result.expect_err("configuration changed"), STALE);
    let input = purchase();
    save(db, Some(&session(AUTH, 1)));
    let (result, _) = provider(AUTH, vec![], || spend(db, input));
    assert_eq!(result.expect_err("same user, new session"), STALE);
    let input = purchase();
    let path = lib.db.clone();
    let replacement = session(AUTH, 0).replace(USER, "reader-8");
    let other = replacement.clone();
    let (result, requests) = provider_with(
        AUTH,
        vec![grant()],
        move || save(&path, Some(&other)),
        || spend(db, input),
    );
    assert_eq!(result.expect_err("replaced during refresh"), STALE);
    assert!(requests[0].line.contains("grant_type=refresh_token"));
    assert_eq!(read(db), Some(replacement));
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
fn reading_reviews_bind_the_action_speed_and_account_before_refresh() {
    let lib = project();
    let db = &lib.db;
    save(db, Some(&session(AUTH, 1)));
    let (_, requests) = provider(AUTH, vec![], || {
        let review = |kind| review_submission(db, kind).expect("local review").approval;
        let totals = review("reading_stats");
        let speed = review("reading_stats_speed");
        let achievements = review("achievements");
        let sync = |include_speed, approval: &str| {
            sync_reviewed_reading_stats(db, 20000, true, include_speed, approval)
        };
        assert_eq!(
            sync_reviewed_reading_stats(db, 20000, false, true, &speed)
                .err()
                .as_deref(),
            Some("community.consent")
        );
        assert_eq!(sync(false, "").err().as_deref(), Some(REJECTED));
        assert_eq!(
            evaluate_reviewed_achievements(db, "").err().as_deref(),
            Some(REJECTED)
        );
        assert_eq!(sync(true, &totals).err().as_deref(), Some(STALE));
        assert_eq!(sync(false, &speed).err().as_deref(), Some(STALE));
        assert_eq!(sync(false, &achievements).err().as_deref(), Some(STALE));
        assert_eq!(
            evaluate_reviewed_achievements(db, &totals).err().as_deref(),
            Some(STALE)
        );

        // The account label can be unchanged when a different user signs in.
        save(db, Some(&session(AUTH, 1).replace(USER, "reader-8")));
        assert_eq!(sync(false, &totals).err().as_deref(), Some(STALE));
        assert_eq!(sync(true, &speed).err().as_deref(), Some(STALE));
        assert_eq!(
            evaluate_reviewed_achievements(db, &achievements)
                .err()
                .as_deref(),
            Some(STALE)
        );
    });
    assert!(requests.is_empty());
}

#[test]
fn reading_reviews_stop_if_the_session_or_project_changes_during_refresh() {
    for kind in ["reading_stats", "reading_stats_speed", "achievements"] {
        for change_project in [false, true] {
            let lib = project();
            let db = &lib.db;
            save(db, Some(&session(AUTH, 1)));
            let review = review_submission(db, kind).expect("review");
            let revision = sync_config::load(db, None).expect("settings").revision;
            let path = lib.db.clone();
            let replacement = session(AUTH, 0).replace(USER, "reader-8");
            let other = replacement.clone();
            let (result, requests) = provider_with(
                AUTH,
                vec![grant()],
                move || {
                    if change_project {
                        sync_config::project(
                            &path,
                            revision,
                            OTHER.into(),
                            Some("changed-key".into()),
                        )
                        .expect("replace project");
                    } else {
                        save(&path, Some(&other));
                    }
                },
                || match kind {
                    "achievements" => {
                        evaluate_reviewed_achievements(db, &review.approval).map(drop)
                    }
                    _ => sync_reviewed_reading_stats(
                        db,
                        20000,
                        true,
                        kind == "reading_stats_speed",
                        &review.approval,
                    ),
                },
            );
            assert_eq!(result.expect_err("changed during refresh"), STALE);
            assert_eq!(requests.len(), 1);
            assert!(requests[0].line.contains("grant_type=refresh_token"));
            if !change_project {
                assert_eq!(read(db), Some(replacement));
            }
        }
    }
}

#[test]
fn reviewed_stats_never_fall_back_to_another_destination() {
    let lib = library(&[
        (SyncProject::Auth, AUTH, PUBLIC_KEY),
        (SyncProject::Analytics, OTHER, PUBLIC_KEY),
    ]);
    save(&lib.db, Some(&session(AUTH, 0)));
    let review = review_submission(&lib.db, "reading_stats").expect("review");
    assert_eq!(review.destination, AUTH);
    let (result, requests) = provider(AUTH, vec![reply(404)], || {
        sync_reviewed_reading_stats(&lib.db, 20000, true, false, &review.approval)
    });
    assert_eq!(result.expect_err("unreviewed analytics project"), ORIGIN);
    assert_eq!(requests.len(), 1);
    assert!(requests[0].line.contains("rpc/sync_reading_stats"));
}

#[test]
fn reviewed_achievement_evaluation_can_refresh_only_the_reviewed_reader() {
    let lib = project();
    let db = &lib.db;
    save(db, Some(&session(AUTH, 1)));
    let review = review_submission(db, "achievements").expect("review");
    let earned = json(r#"[{"achievement_id":"first","name":"First chapter"}]"#);
    let (result, requests) = provider(AUTH, vec![grant(), earned], || {
        evaluate_reviewed_achievements(db, &review.approval)
    });
    let earned = result.expect("evaluate");
    assert_eq!(earned.len(), 1);
    assert_eq!(earned[0].id, "first");
    assert!(earned[0].is_completed);
    assert!(requests[0].line.contains("grant_type=refresh_token"));
    bearer(&requests[1], SESSION);
    assert_eq!(body(&requests[1]), value!({"p_user":USER}));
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
    replies.extend([json("{}"), json("{}")]);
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
        for (scope, speed) in [("reading_stats", false), ("reading_stats_speed", true)] {
            let review = review_submission(&lib.db, scope).expect("stats review");
            sync_reviewed_reading_stats(&lib.db, 20000, true, speed, &review.approval)
                .expect("reviewed stats");
        }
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
    assert_eq!(body(&rows[10]), totals);
    totals["p_avg_wpm"] = value!(1); // Three words read in 133 seconds.
    assert_eq!(body(&rows[9]), totals);
    assert_eq!(body(&rows[11]), totals);
    assert!(!rows.iter().any(|row| {
        String::from_utf8_lossy(&row.bytes)
            .to_lowercase()
            .contains("private")
    }));
}
