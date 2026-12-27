use super::*;
use SyncProject::{Analytics, Badges, Library as Gallery, Single};

#[test]
fn unconfigured_hub_keeps_the_public_widget_but_never_manufactures_accounts() {
    let lib = library(&[]);
    let (result, requests) = provider(
        WIDGET,
        vec![json(r#"{"name":"Readers","presence_count":63}"#)],
        || hub(&lib.db),
    );
    let view = result.expect("hub");
    assert!(!view.supabase_configured && view.profile.is_none());
    assert_eq!(view.discord_status.expect("widget").online_count, 63);
    assert!(!requests[0].headers.contains_key("authorization"));
    assert!(profile(&lib.db, false).expect("profile").is_none());
    assert_eq!(
        sign_in(&lib.db, login()).expect_err("no project"),
        "community.unconfigured"
    );
    assert_eq!(
        sync_reading_stats(&lib.db, 0, false).expect_err("consent"),
        "community.consent"
    );
}

#[test]
fn account_forms_never_follow_a_different_destination_or_configuration() {
    let lib = project();
    let db = &lib.db;
    let config = sync_config::load(db, None).expect("config");
    let (_, requests) = provider(AUTH, vec![], || {
        for (revision, url) in [
            (config.revision + 1, AUTH),
            (config.revision, "https://different.example.test"),
        ] {
            for signup in [false, true] {
                assert_eq!(
                    login_at(db, login(), signup, revision, url).expect_err("changed project"),
                    STALE,
                );
            }
            assert_eq!(
                reset_password_at(db, login().email, revision, url).expect_err("changed project"),
                STALE,
            );
        }
    });
    assert!(requests.is_empty());
    assert_eq!(read(db), None);
    let mut replies = vec![grant()];
    replies.extend(profile_rows(false));
    let (result, _) = provider(AUTH, replies, || {
        login_at(db, login(), false, config.revision, AUTH)
    });
    assert_eq!(result.expect("sign in").expect("profile").id, USER);
}

#[test]
fn sign_in_profile_and_logout_keep_secrets_inside_the_service() {
    let lib = project();
    let mut replies = vec![grant()];
    replies.extend(profile_rows(false));
    replies.push(reply(503));
    let (_, requests) = provider(AUTH, replies, || {
        let user = sign_in(&lib.db, login()).expect("sign in");
        assert_eq!(user.effective_name, "Núria");
        assert_eq!(user.spirit_stones, 14);
        assert!(!user.has_developer_access);
        assert_eq!(
            profile(&lib.db, false).expect("cache").expect("profile").id,
            USER
        );
        let wire = serde_json::to_string(&user).expect("encode");
        for secret in [SESSION, "synthetic-refresh", "secret", PUBLIC_KEY] {
            assert!(!wire.contains(secret));
            assert!(!format!("{user:?}{:?}", login()).contains(secret));
        }
        let stored: Value = serde_json::from_str(&read(&lib.db).expect("stored")).expect("session");
        assert_eq!(stored["projectUrl"], AUTH);
        sign_out(&lib.db).expect("disconnect locally");
        assert!(read(&lib.db).is_none());
        assert!(profile(&lib.db, false).expect("removed").is_none());
    });
    assert!(
        requests[0]
            .line
            .starts_with("POST /auth/v1/token?grant_type=password ")
    );
    assert_eq!(
        body(&requests[0]),
        value!({"email":"reader@example.test","password":"  secret  "})
    );
    for row in &requests[1..] {
        bearer(row, SESSION)
    }
    assert_eq!(query(&requests[1])["id"], format!("eq.{USER}"));
    assert!(requests[4].line.starts_with("GET /rest/v1/user_titles?"));
    assert_eq!(query(&requests[4])["user_id"], format!("eq.{USER}"));
    assert_eq!(query(&requests[4])["is_active"], "eq.true");
    assert!(requests[5].line.starts_with("POST /auth/v1/logout "));
}

#[test]
fn cache_invalidations_only_cancel_hydration_for_the_matching_session() {
    let active = signed();
    let other = signed();
    for same_session in [false, true] {
        let mut invalidate = Some(if same_session {
            active.db.clone()
        } else {
            other.db.clone()
        });
        let mut replies = profile_rows(false);
        let first = replies.len();
        if same_session {
            let mut fresh = profile_rows(false);
            fresh[0] = json(&PROFILE.replace("Núria", "Updated"));
            replies.extend(fresh);
        }
        let (current, requests) = provider_with(
            AUTH,
            replies,
            move || {
                if let Some(db) = invalidate.take() {
                    let client = Client::signed(&db, Role::Auth).expect("signed profile");
                    profile::invalidate(&client);
                }
            },
            || {
                profile(&active.db, true)
                    .expect("refresh")
                    .expect("account");
                profile(&active.db, false).expect("read").expect("account")
            },
        );
        if same_session {
            assert_eq!(current.effective_name, "Updated");
            assert_eq!(requests.len(), first * 2);
        } else {
            assert_eq!(current.effective_name, "Núria");
            assert_eq!(requests.len(), first);
        }
    }
}

#[test]
fn badge_joins_support_older_servers_and_user_fields_cannot_grant_admin_access() {
    let lib = signed();
    let forged = r#"[{"id":"reader-7","username":"Reader","is_admin":true}]"#;
    let joined = r#"[{"badge_id":"author","is_primary":true,"badges":{"id":"author","name":"Writer","category":"Contributor"}}]"#;
    let mut replies = vec![
        json(forged),
        reply(404),
        json(joined),
        reply(403),
        json("[]"),
    ];
    replies.extend([json(forged), json("[]"), json("false"), json("[]")]);
    let (_, rows) = provider(AUTH, replies, || {
        let account = profile(&lib.db, true).expect("profile").expect("account");
        assert!(account.has_developer_access && account.badges[0].is_primary);
        assert_eq!(account.badges[0].badge_id, "author");
        assert!(!account.is_admin);
        assert_eq!(
            pending_art(&lib.db).expect_err("denied"),
            "community.adminOnly"
        );
    });
    assert_eq!(query(&rows[2])["user_id"], format!("eq.{USER}"));
    assert!(query(&rows[2])["select"].contains("badges!inner"));
    assert!(rows[7].line.contains("/rpc/is_user_admin"));
}

#[test]
fn inaccessible_credentials_allow_only_explicitly_public_reads_with_anonymous_keys() {
    let lib = library(&[(Single, AUTH, PUBLIC_KEY), (Gallery, OTHER, "gallery-key")]);
    save(&lib.db, Some(&session(AUTH, 0)));
    // Simulate a key that can no longer open this account on either the
    // Windows or native device backend. Preserve it for recovery.
    let mut store = crate::data::sqlite::SqliteLibrary::open(&lib.db).expect("library");
    store
        .connection()
        .execute(
            "UPDATE cloud_credentials SET sealed=x'01' WHERE key=?1",
            [credentials::KEYS[1]],
        )
        .expect("unreadable credential");
    let (((), gallery), same) = provider(AUTH, vec![json("[]"), json("[]")], || {
        provider(OTHER, vec![json("[]")], || {
            assert!(
                books(&lib.db, None, 10)
                    .expect("anonymous library")
                    .is_empty()
            );
            assert!(
                achievements(&lib.db)
                    .expect("public definitions")
                    .is_empty()
            );
            assert!(art(&lib.db, 10).expect("split anonymous").is_empty());
            assert_eq!(
                profile(&lib.db, false).expect_err("private profile"),
                STORAGE
            );
            assert_eq!(
                transactions(&lib.db, 10).expect_err("private transactions"),
                STORAGE
            );
            assert_eq!(
                rate_chapter(&lib.db, "one".into(), 4).expect_err("private write"),
                STORAGE
            );
        })
    });
    for (row, key) in same
        .iter()
        .map(|r| (r, PUBLIC_KEY))
        .chain(gallery.iter().map(|r| (r, "gallery-key")))
    {
        bearer(row, key);
        assert_eq!(row.headers["apikey"], key);
        assert!(!row.line.contains(USER));
        assert!(row.bytes.is_empty());
    }
    let retained: Vec<u8> = store
        .connection()
        .query_row(
            "SELECT sealed FROM cloud_credentials WHERE key=?1",
            [credentials::KEYS[1]],
            |r| r.get(0),
        )
        .expect("preserved");
    assert_eq!(retained, [1]);
}

#[test]
fn split_origins_use_anonymous_public_reads_and_block_private_data() {
    let lib = library(&[
        (Single, AUTH, PUBLIC_KEY),
        (Gallery, OTHER, "public-role"),
        (Badges, OTHER, "badge-key"),
        (Analytics, OTHER, "stats-key"),
    ]);
    save(&lib.db, Some(&session(AUTH, 0)));
    let (artwork, requests) = provider(OTHER, vec![json("[]")], || art(&lib.db, 50));
    assert!(artwork.expect("public").is_empty());
    assert_eq!(requests[0].headers["apikey"], "public-role");
    bearer(&requests[0], "public-role");
    assert!(!requests[0].line.contains(USER));
    // Spending uses the wallet on Auth. Private submissions may not fall
    // back to that project or use the anonymous keys of these other roles.
    let wallet = review_submission(&lib.db, "badge").expect("wallet review");
    assert_eq!(wallet.destination, AUTH);
    for kind in ["proof", "story", "art"] {
        assert_eq!(
            review_submission(&lib.db, kind).err().as_deref(),
            Some(ORIGIN)
        );
    }
    assert_eq!(
        toggle_like(&lib.db, "art-id".into()).expect_err("private"),
        "community.origin"
    );
    assert_eq!(
        rate_chapter(&lib.db, "ch-1".into(), 4).expect_err("write"),
        "community.origin"
    );
    let auth = vec![json(PROFILE), json("false"), json("[]")];
    let (((view, widgets), public), auth_rows) = provider(AUTH, auth, || {
        provider(OTHER, vec![json("[]")], || {
            provider(WIDGET, vec![reply(404)], || hub(&lib.db))
        })
    });
    let view = view.expect("hub");
    assert!(view.origin_mismatch && view.profile.is_some());
    assert_eq!(view.issue.as_deref(), Some("community.origin"));
    assert!(!widgets[0].headers.contains_key("authorization"));
    bearer(&public[0], "stats-key");
    bearer(&auth_rows[0], SESSION);
}

#[test]
fn each_role_uses_its_own_project_key_and_public_ranks_mark_the_local_user() {
    let lib = library(&[
        (Single, AUTH, PUBLIC_KEY),
        (Badges, AUTH, "same-origin-badge-key"),
        (Analytics, OTHER, "public-rank-key"),
    ]);
    save(&lib.db, Some(&session(AUTH, 0)));
    let (_, signed) = provider(AUTH, profile_rows(false), || {
        profile(&lib.db, true).expect("profile")
    });
    for (row, key) in
        signed
            .iter()
            .zip([PUBLIC_KEY, "same-origin-badge-key", PUBLIC_KEY, PUBLIC_KEY])
    {
        bearer(row, SESSION);
        assert_eq!(row.headers["apikey"], key);
    }
    let ranks = r#"[{"user_id":"reader-7","username":"Reader"}]"#;
    let (_, public) = provider(OTHER, vec![json(ranks), json(ranks)], || {
        assert!(reading_leaderboard(&lib.db, 50, 0).expect("reader rank")[0].is_current_user);
        assert!(donation_leaderboard(&lib.db, 50, 0).expect("donor rank")[0].is_current_user);
    });
    for row in public {
        bearer(&row, "public-rank-key");
        assert_eq!(row.headers["apikey"], "public-rank-key");
        assert!(!row.line.contains(USER));
        assert!(!String::from_utf8_lossy(&row.bytes).contains(USER));
    }
}

#[test]
fn sessions_from_other_origins_and_legacy_unbound_tokens_never_leave_the_vault() {
    let lib = project();
    for origin in [OTHER, ""] {
        save(&lib.db, Some(&session(origin, 1)));
        assert!(profile(&lib.db, false).expect("unbound").is_none());
        sign_out(&lib.db).expect("local logout");
        assert!(read(&lib.db).is_none());
    }
}

#[test]
fn refresh_failure_retries_without_overwriting_a_new_account_or_logout() {
    let lib = project();
    let expired = session(AUTH, 1);
    save(&lib.db, Some(&expired));
    for reply in [
        reply(503),
        json("not JSON"),
        json(r#"{"access_token":"new","user":{"id":"different"}}"#),
    ] {
        let (user, _) = provider(AUTH, vec![reply], || profile(&lib.db, true));
        assert!(user.expect("offline").is_none());
        assert_eq!(read(&lib.db).as_deref(), Some(expired.as_str()));
    }
    let revoked = || {
        Reply(
            400,
            br#"{"error_code":"refresh_token_already_used"}"#.to_vec(),
            None,
        )
    };
    for newer in [None, Some(session(OTHER, 0))] {
        save(&lib.db, Some(&expired));
        let current = lib.db.clone();
        let other = newer.clone();
        let (user, _) = provider_with(
            AUTH,
            vec![if other.is_some() { revoked() } else { grant() }],
            move || save(&current, other.as_deref()),
            || profile(&lib.db, true),
        );
        assert!(user.expect("stale refresh").is_none());
        assert_eq!(read(&lib.db), newer);
    }
    save(&lib.db, Some(&expired));
    let (user, _) = provider(AUTH, vec![revoked()], || profile(&lib.db, true));
    assert!(user.expect("revoked").is_none());
    assert!(read(&lib.db).is_none());
}

#[test]
fn concurrent_profile_requests_share_a_single_refresh_and_preserve_unrotated_tokens() {
    let lib = project();
    save(&lib.db, Some(&session(AUTH, 1)));
    let db = &lib.db;
    let (start_tx, start_rx) = std::sync::mpsc::channel();
    std::thread::scope(|scope| {
        let first = scope.spawn(|| {
            let mut replies = vec![json(
                r#"{"access_token":"rotated","user":{"id":"reader-7"}}"#,
            )];
            replies.extend(profile_rows(false));
            let (response, rows) = provider_with(
                AUTH,
                replies,
                move || {
                    let _ = start_tx.send(());
                    std::thread::sleep(std::time::Duration::from_millis(40));
                },
                || profile(db, true),
            );
            assert_eq!(body(&rows[0])["refresh_token"], "synthetic-refresh");
            assert!(rows[0].line.contains("grant_type=refresh_token"));
            response.expect("first profile").expect("connected")
        });
        start_rx
            .recv_timeout(std::time::Duration::from_secs(5))
            .expect("started");
        let (second, rows) = provider(AUTH, profile_rows(false), || profile(db, true));
        assert_eq!(second.expect("second profile").expect("connected").id, USER);
        assert_eq!(first.join().expect("thread").id, USER);
        for row in &rows {
            bearer(row, "rotated")
        }
    });
    let stored: Value = serde_json::from_str(&read(db).expect("stored")).expect("session");
    assert_eq!(stored["refreshToken"], "synthetic-refresh");
}

#[test]
fn changed_settings_discard_a_late_login_and_old_identity() {
    let lib = project();
    let db = lib.db.clone();
    let revision = sync_config::load(&db, None).expect("revision").revision;
    let (result, _) = provider_with(
        AUTH,
        vec![grant()],
        move || {
            sync_config::project(&db, revision, OTHER.into(), Some("changed-key".into()))
                .expect("change");
        },
        || sign_in(&lib.db, login()),
    );
    assert_eq!(result.expect_err("changed settings"), "community.stale");
    assert!(read(&lib.db).is_none());
}

#[test]
fn password_change_is_bound_to_the_reviewed_account_and_keeps_secret_whitespace() {
    let lib = signed();
    let (_, requests) = provider(AUTH, vec![json(r#"{"id":"reader-7"}"#)], || {
        assert_eq!(
            change_password(&lib.db, USER, " synthetic old ".into(), "short".into()),
            Err("community.password".into()),
        );
        assert_eq!(
            change_password(
                &lib.db,
                "changed",
                " synthetic old ".into(),
                " synthetic next ".into()
            ),
            Err(STALE.into()),
        );
        change_password(
            &lib.db,
            USER,
            " synthetic old ".into(),
            " synthetic next ".into(),
        )
        .expect("update current account");
    });
    assert_eq!(requests.len(), 1);
    let request = &requests[0];
    assert!(request.line.starts_with("PUT /auth/v1/user "));
    bearer(request, SESSION);
    assert_eq!(
        body(request),
        value!({"current_password":" synthetic old ","password":" synthetic next "})
    );
    let vault = read(&lib.db).expect("still signed in");
    assert!(!vault.contains("synthetic old") && !vault.contains("synthetic next"));
}

#[test]
fn a_mismatched_response_is_not_a_confirmed_password_change() {
    let lib = signed();
    provider(AUTH, vec![json(r#"{"id":"some-other-account"}"#)], || {
        assert_eq!(
            change_password(
                &lib.db,
                USER,
                "synthetic-old".into(),
                "synthetic-next".into()
            ),
            Err(INVALID.into()),
        );
    });
}
