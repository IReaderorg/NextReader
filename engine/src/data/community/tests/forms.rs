use super::*;

#[test]
fn confirmation_only_signups_require_a_real_identity_and_preserve_the_account() {
    let lib = signed();
    let before = read(&lib.db);
    let replies = vec![
        json(r#"{"id":"awaiting"}"#),
        json(r#"{"user":{"id":"pending"}}"#),
        json("{}"),
    ];
    let (_, rows) = provider(AUTH, replies, || {
        for _ in 0..2 {
            assert!(sign_up(&lib.db, login()).expect("pending").is_none());
        }
        assert_eq!(
            sign_up(&lib.db, login()).expect_err("missing identity"),
            INVALID
        );
    });
    assert!(
        rows.iter()
            .all(|r| r.line.starts_with("POST /auth/v1/signup "))
    );
    assert_eq!(read(&lib.db), before);
}

#[test]
fn malformed_grants_cannot_reflect_tokens_into_profile_fields() {
    let lib = signed();
    let before = read(&lib.db);
    let replies = [
        ("uid", format!("{SESSION}@example.test")),
        (SESSION, "reader@example.test".into()),
    ]
    .map(|(id, email)| {
        json(&value!({"access_token":SESSION,"user":{"id":id,"email":email}}).to_string())
    });
    provider(AUTH, replies.into(), || {
        for _ in 0..2 {
            assert_eq!(
                sign_in(&lib.db, login()).expect_err("unsafe grant"),
                INVALID
            );
        }
    });
    assert_eq!(read(&lib.db), before);
}

#[test]
fn confirmed_signup_creates_profile_and_profile_edits_may_remove_wallet() {
    let lib = project();
    let mut replies = vec![json("{}"), grant(), json(PROFILE)];
    replies.extend(profile_rows(false));
    replies.push(json(""));
    replies.extend(profile_rows(false));
    let (_, rows) = provider(AUTH, replies, || {
        let input = CommunityLogin {
            username: " Reader ".into(),
            ..login()
        };
        reset_password(&lib.db, input.email.clone()).expect("reset");
        let account = sign_up(&lib.db, input)
            .expect("sign up")
            .expect("signed in");
        assert_eq!(account.id, USER);
        let patch = CommunityProfilePatch {
            display_name: Some(" Núria ".into()),
            eth_wallet_address: Some(" ".into()),
            ..Default::default()
        };
        assert_eq!(
            update_profile(&lib.db, patch).expect("edit").effective_name,
            "Núria"
        );
    });
    assert!(rows[0].line.starts_with("POST /auth/v1/recover "));
    assert_eq!(body(&rows[0]), value!({"email":"reader@example.test"}));
    assert_eq!(query(&rows[2])["on_conflict"], "id");
    assert_eq!(body(&rows[2])["username"], "Reader");
    assert_eq!(body(&rows[2])["id"], USER);
    assert_eq!(query(&rows[6])["id"], format!("eq.{USER}"));
    assert_eq!(
        body(&rows[6]),
        value!({"display_name":"Núria","eth_wallet_address":null})
    );
    for row in &rows[2..] {
        bearer(row, SESSION);
    }
}

#[test]
fn invalid_forms_return_field_specific_codes_before_configuration_or_contact() {
    let lib = library(&[]);
    let db = &lib.db;
    assert_eq!(
        reset_password(db, "two words@invalid".into()).expect_err("invalid email"),
        "community.email"
    );
    assert_eq!(
        sign_in(
            db,
            CommunityLogin {
                password: "12345".into(),
                ..login()
            }
        )
        .expect_err("short password"),
        "community.password"
    );
    assert_eq!(
        sign_up(
            db,
            CommunityLogin {
                username: "ab".into(),
                ..login()
            }
        )
        .expect_err("short name"),
        "community.username"
    );
    let patch = CommunityProfilePatch {
        eth_wallet_address: Some("0x123".into()),
        ..Default::default()
    };
    assert_eq!(
        update_profile(db, patch).expect_err("wallet"),
        "community.wallet"
    );
    for (field, plugin_id, name, version) in [
        ("pluginId", "-invalid", "Example", "1.0.0"),
        ("pluginName", "abc.test", "a", "1.0.0"),
        ("pluginVersion", "abc.test", "Example", "1.0"),
    ] {
        let plugin = CommunityPluginDraft {
            plugin_id: plugin_id.into(),
            plugin_name: name.into(),
            plugin_version: version.into(),
            ..Default::default()
        };
        assert_eq!(
            register_plugin(db, plugin).expect_err(field),
            format!("community.{field}")
        );
    }
    assert_eq!(
        rate_chapter(db, "ch".into(), 6).expect_err("out of range"),
        "community.rating"
    );
    let proof = CommunityProofDraft {
        badge_id: "badge".into(),
        payment_method: "cash".into(),
        transaction_id: "proof".into(),
        proof_image_url: "https://127.0.0.1/image".into(),
    };
    assert_eq!(
        submit_proof(db, proof).expect_err("private URL"),
        "community.url"
    );
    for (limit, offset) in [(-1, 0), (1, -1), (201, 0), (1, 1_000_001)] {
        assert_eq!(
            reading_leaderboard(db, limit, offset).expect_err("page"),
            REJECTED
        );
    }
    let book = CommunityBookDraft {
        title: "Title".into(),
        chapter_content: "a\u{1}".repeat(400_000),
        ..Default::default()
    };
    assert_eq!(publish_book(db, book).expect_err("escaped size"), LIMIT);
}

#[test]
fn status_errors_malformed_and_oversized_results_never_become_books() {
    let lib = project();
    let cases = [
        (400, REJECTED),
        (401, CREDENTIALS),
        (403, "community.forbidden"),
        (404, ABSENT),
        (408, TIMEOUT),
        (409, "community.conflict"),
        (429, BUSY),
        (503, UNAVAILABLE),
    ];
    let mut replies = cases
        .iter()
        .map(|(status, _)| reply(*status))
        .collect::<Vec<_>>();
    replies.extend([
        json("invalid"),
        json(&value!(vec![value!({}); MAX_ROWS + 1]).to_string()),
        json(&value!([{"id":"book","title":PUBLIC_KEY}]).to_string()),
    ]);
    provider(AUTH, replies, || {
        for (_, code) in cases {
            assert_eq!(books(&lib.db, None, 1).expect_err("status"), code);
        }
        for code in [INVALID, LIMIT, INVALID] {
            assert_eq!(books(&lib.db, None, 1).expect_err("untrusted data"), code);
        }
    });
}
