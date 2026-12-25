use super::*;

#[test]
fn profile_media_changes_are_scoped_and_checked_after_the_write() {
    let lib = signed();
    let url = "https://images.example/portrait.jpg";
    let mut replies = vec![json("")];
    let mut refreshed = profile_rows(false);
    refreshed[0] = json(&value!([{"id":USER,"avatar_url":url,"cover_image_url":null}]).to_string());
    replies.extend(refreshed);
    let patch = CommunityProfilePatch {
        avatar_url: Some(format!(" {url} ")),
        cover_url: Some(" ".into()),
        expected_profile_id: Some(USER.into()),
        ..Default::default()
    };
    let (result, rows) = provider(AUTH, replies, || update_profile(&lib.db, patch));
    let saved = result.expect("save portrait and clear cover");
    assert_eq!(saved.avatar_url, url);
    assert!(saved.cover_url.is_empty());
    assert_eq!(query(&rows[0])["id"], format!("eq.{USER}"));
    assert_eq!(
        body(&rows[0]),
        value!({"avatar_url":url,"cover_image_url":null})
    );
    bearer(&rows[0], SESSION);

    // A denied update may still return 204. A hidden or unsafe URL must
    // never make that look like the user successfully cleared a field.
    let replies = vec![
        json(""),
        json(&value!([{"id":USER,"cover_image_url":"http://127.0.0.1/x"}]).to_string()),
    ];
    let (result, _) = provider(AUTH, replies, || {
        update_profile(
            &lib.db,
            CommunityProfilePatch {
                cover_url: Some(String::new()),
                expected_profile_id: Some(USER.into()),
                ..Default::default()
            },
        )
    });
    assert_eq!(result.expect_err("unchanged cover"), REJECTED);
}

#[test]
fn profile_keeps_omitted_fields_and_never_exposes_private_image_links() {
    let lib = signed();
    let cover = "https://images.example/banner.png";
    let mut replies = vec![json("")];
    let mut refreshed = profile_rows(false);
    refreshed[0] = json(
        &value!([{
            "id": USER, "username": "Reader",
            "cover_image_url": cover, "avatar_url": "https://images.example/x?token=example"
        }])
        .to_string(),
    );
    replies.extend(refreshed);
    let (result, rows) = provider(AUTH, replies, || {
        update_profile(
            &lib.db,
            CommunityProfilePatch {
                cover_url: Some(cover.into()),
                expected_profile_id: Some(USER.into()),
                ..Default::default()
            },
        )
    });
    assert_eq!(body(&rows[0]), value!({"cover_image_url":cover}));
    let saved = result.expect("update cover alone");
    assert!(saved.avatar_url.is_empty());
    assert_eq!(saved.cover_url, cover);
    assert_eq!(saved.username, "Reader");
}

#[test]
fn profile_images_require_consent_public_addresses_and_current_account() {
    let lib = signed();
    let url = "https://images.example/cover.png";
    assert_eq!(
        profile_cover(&lib.db, USER, url, false)
            .expect_err("reject invalid request to get profile cover"),
        "community.consent"
    );
    assert_eq!(
        profile_avatar(&lib.db, "someone-else", url, true)
            .expect_err("reject invalid request to open avatar"),
        STALE
    );
    for expected in [None, Some("someone-else".into())] {
        let patch = CommunityProfilePatch {
            cover_url: Some(url.into()),
            expected_profile_id: expected,
            ..Default::default()
        };
        assert_eq!(
            update_profile(&lib.db, patch)
                .expect_err("reject invalid request to save profile changes"),
            STALE
        );
    }
    for unsafe_url in [
        "http://images.example/x",
        "https://127.0.0.1/x",
        "https://user@images.example/x",
        "https://images.example/x?token=example",
        "https://images.example/x#tag",
        "https://images.example/unsafe\npath",
    ] {
        let patch = CommunityProfilePatch {
            avatar_url: Some(unsafe_url.into()),
            expected_profile_id: Some(USER.into()),
            ..Default::default()
        };
        assert_eq!(
            update_profile(&lib.db, patch)
                .expect_err("reject invalid request to save profile changes"),
            "community.url"
        );
        assert_eq!(
            profile_cover(&lib.db, USER, unsafe_url, true)
                .expect_err("reject invalid request to get profile cover"),
            "community.url"
        );
    }
}

#[test]
fn cover_is_rechecked_then_fetched_without_account_or_project_headers() {
    let lib = signed();
    let url = format!("{AUTH}/assets/banner.png");
    let mut png = std::io::Cursor::new(Vec::new());
    image::DynamicImage::new_rgba8(900, 200)
        .write_to(&mut png, image::ImageFormat::Png)
        .expect("encode");
    let replies = vec![
        json(&value!([{"id":USER,"avatar_url":url,"cover_image_url":null}]).to_string()),
        json(&value!([{"id":USER,"cover_image_url":url}]).to_string()),
        Reply(200, png.into_inner(), None),
    ];
    let (result, rows) = provider(AUTH, replies, || {
        assert_eq!(
            profile_cover(&lib.db, USER, &url, true)
                .expect_err("reject invalid request to get profile cover"),
            STALE
        );
        profile_cover(&lib.db, USER, &url, true)
    });
    let decoded = image::load_from_memory(&result.expect("image")).expect("png");
    assert_eq!(decoded.width(), 360);
    assert_eq!(query(&rows[1])["select"], "id,cover_image_url");
    bearer(&rows[1], SESSION);
    assert!(rows[2].line.starts_with("GET /assets/banner.png "));
    assert!(!rows[2].headers.contains_key("authorization"));
    assert!(!rows[2].headers.contains_key("apikey"));
}

#[test]
fn social_activity_is_signed_bounded_and_skips_wrong_owners_and_invalid_rows() {
    let lib = signed();
    let activity = value!([
        {"id":"a","user_id":USER,"activity_type":"READING","book_id":"b","book_title":"Night",
         "chapter_number":8,"description":"Fiction","created_at":"2026-01-03T01:00:00Z"},
        {"id":"b","user_id":"another","activity_type":"REVIEW"},
        {"id":"c","user_id":USER,"activity_type":"VOTE","chapter_number":"oops"},
        {"id":"d","user_id":USER,"activity_type":"ACHIEVEMENT","book_id":null},
        {"id":"e","user_id":USER,"activity_type":"REVIEW","description":"x".repeat(8193)},
    ]);
    let replies = vec![
        json("[]"),
        json("[]"),
        json("[]"),
        json(&activity.to_string()),
    ];
    let (data, rows) = provider(AUTH, replies, || profile_social(&lib.db, USER));
    let events = data.expect("social").recent_activity.expect("activity");
    assert_eq!(events.len(), 2);
    assert_eq!(events[0].book_id.as_deref(), Some("b"));
    assert_eq!(events[0].chapter_number, Some(8));
    assert_eq!(events[0].created_at, "2026-01-03T01:00:00Z");
    assert_eq!(events[1].id, "d");
    assert!(events[1].book_title.is_none());
    let request = &rows[3];
    bearer(request, SESSION);
    assert!(request.line.starts_with("GET /rest/v1/reading_activity?"));
    assert_eq!(query(request)["user_id"], format!("eq.{USER}"));
    assert_eq!(query(request)["order"], "created_at.desc");
    assert_eq!(query(request)["limit"], "30");
}

#[test]
fn projects_without_activity_keep_other_social_sections() {
    let lib = signed();
    let replies = vec![
        json(&value!([{"following_id":USER}]).to_string()),
        json("[]"),
        json("[]"),
        reply(404),
    ];
    let (data, _) = provider(AUTH, replies, || profile_social(&lib.db, USER));
    let data = data.expect("social");
    assert!(data.recent_activity.is_none());
    assert_eq!(data.followers, Some(1));
    assert_eq!(data.following, Some(0));
    assert!(data.comments.expect("load comments").is_empty());
}
