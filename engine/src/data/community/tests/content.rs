use super::*;

#[test]
fn stories_and_reviews_keep_search_text_and_filter_values_separate() {
    let lib = signed();
    let replies = vec![
        json(r#"[{},{"id":"book.1","title":"Night","genres":[" sky ",7],"chapter_count":"2"}]"#),
        json(r#"[{"id":"chapter-1","name":"One","book_id":"book.1","number":1.5}]"#),
        json(r#"[{"content":"story\nbody"}]"#),
        json(
            r#"[{"book_title":"mr. moon","review_text":"Nice","rating":5,"users":{"username":"U"}},{"rating":9}]"#,
        ),
        json(r#"[{"book_title":"mr. moon","chapter_name":"I","review_text":"New","rating":4}]"#),
        json(r#"[{"book_title":"mr. moon","review_text":"Nice","rating":5}]"#),
        json(r#"[{"book_title":"mr. moon","chapter_name":"I","review_text":"New","rating":4}]"#),
        json("true"),
    ];
    let (_, r) = provider(AUTH, replies, || {
        let books = books(&lib.db, Some("  M,oon (1) 50%_★  ".into()), 50).expect("search");
        assert_eq!(books.len(), 1);
        assert_eq!(books[0].genres, ["sky"]);
        assert_eq!(books[0].chapter_count, 2);
        let chapters = chapters(&lib.db, books[0].id.clone()).expect("metadata");
        assert_eq!(chapters[0].number, 1.5);
        assert_eq!(
            chapter_content(&lib.db, chapters[0].id.clone()).expect("content"),
            "story\nbody"
        );
        let reviews = book_reviews(&lib.db, "  MR. Moon  ".into()).expect("reviews");
        assert_eq!(reviews.len(), 1);
        assert_eq!(reviews[0].username, "U");
        assert_eq!(
            chapter_reviews(&lib.db, "MR. Moon".into()).expect("chapters")[0].chapter_name,
            "I"
        );
        let input = CommunityReviewDraft {
            book_title: "MR. Moon".into(),
            chapter_name: None,
            rating: 5,
            review_text: " Nice ".into(),
        };
        let mut chapter = input.clone();
        chapter.chapter_name = Some("I".into());
        submit_book_review(&lib.db, input).expect("review");
        submit_chapter_review(&lib.db, chapter).expect("review chapter");
        rate_chapter(&lib.db, "chapter-1".into(), 4).expect("rate");
    });
    assert!(query(&r[0])["or"].contains("M,oon (1) 50%_★"));
    assert_eq!(query(&r[1])["book_id"], "eq.book.1");
    assert!(!query(&r[1])["select"].contains("content"));
    assert_eq!(query(&r[3])["book_title"], "eq.mr. moon");
    assert_eq!(body(&r[5])["book_title"], "mr. moon");
    assert_eq!(body(&r[6])["chapter_name"], "I");
    assert!(r[7].line.contains("/rpc/rate_chapter"));
}

#[test]
fn publishing_validates_before_io_and_reports_partial_remote_success() {
    let lib = signed();
    let input = CommunityBookDraft {
        title: " Night ".into(),
        genres: " fantasy, , 月 ".into(),
        chapter_title: "I".into(),
        chapter_content: "The night began.".into(),
        approval: Some(review_submission(&lib.db, "story").expect("story").approval),
        ..Default::default()
    };
    assert_eq!(
        publish_book(&lib.db, CommunityBookDraft::default()).expect_err("missing title"),
        "community.bookTitle"
    );
    let mut replies = profile_rows(false);
    replies.extend([json(r#"[{"id":"new","title":"Night"}]"#), reply(503)]);
    let (result, r) = provider(AUTH, replies, || publish_book(&lib.db, input));
    assert_eq!(result.expect_err("partial creation"), "community.partial");
    assert_eq!(body(&r[4])["genres"], value!(["fantasy", "月"]));
    assert_eq!(body(&r[4])["contributor_name"], "Núria");
    assert!(body(&r[4]).get("approval").is_none());
    assert_eq!(body(&r[5])["book_id"], "new");
}

#[test]
fn reviewed_story_uses_the_same_author_after_a_permitted_refresh() {
    let lib = project();
    save(&lib.db, Some(&session(AUTH, 1)));
    let mut replies = vec![grant()];
    replies.extend(profile_rows(false));
    replies.extend([json(r#"[{"id":"new","title":"Night"}]"#), json("")]);
    let (result, requests) = provider(AUTH, replies, || {
        let preview = review_submission(&lib.db, "story").expect("offline preview");
        publish_book(
            &lib.db,
            CommunityBookDraft {
                title: "Night".into(),
                chapter_content: "The night began.".into(),
                approval: Some(preview.approval),
                ..Default::default()
            },
        )
    });
    assert_eq!(result.expect("publish").id, "new");
    assert!(requests[0].line.contains("grant_type=refresh_token"));
    assert_eq!(body(&requests[5])["contributor_id"], USER);
    assert_eq!(body(&requests[6])["translator_id"], USER);
}

#[test]
fn glossary_and_achievement_joins_preserve_the_account_and_defaults() {
    let lib = signed();
    let term = r#"[{"source_term":"海","target_term":"sea","is_public":true}]"#;
    let replies = vec![
        json(term),
        json(term),
        json(""),
        json(r#"[{"id":"top","name":"Top","threshold":10}]"#),
        json(r#"[{"achievement_id":"top","progress":7}]"#),
        json(r#"[{"achievement_id":"top","name":"Top"}]"#),
    ];
    let (_, r) = provider(AUTH, replies, || {
        assert_eq!(
            public_glossary(&lib.db, Some("book.id".into())).expect("terms")[0].target_term,
            "sea"
        );
        assert_eq!(my_glossary(&lib.db).expect("mine")[0].book_key, "global");
        sync_glossary(
            &lib.db,
            CommunityGlossaryDraft {
                source_term: " 海 ".into(),
                target_term: "sea".into(),
                ..Default::default()
            },
        )
        .expect("update");
        assert_eq!(achievements(&lib.db).expect("achievements")[0].progress, 7);
        assert!(evaluate_achievements(&lib.db).expect("evaluate")[0].is_completed);
    });
    assert_eq!(query(&r[0])["book_key"], "eq.book.id");
    assert_eq!(query(&r[1])["user_id"], format!("eq.{USER}"));
    assert_eq!(body(&r[2])["source_term"], "海");
    assert_eq!(body(&r[2])["is_public"], false);
    assert_eq!(query(&r[2])["on_conflict"], "user_id,book_key,source_term");
    assert_eq!(body(&r[5])["p_user"], USER);
}

#[test]
fn gallery_renders_only_verified_approved_public_images_without_auth_headers() {
    let lib = signed();
    let approved = r#"[{"id":"art1","character_name":"Hero","status":"APPROVED","image_url":"https://public.example/picture.png"}]"#;
    let mut png = std::io::Cursor::new(Vec::new());
    image::DynamicImage::new_rgba8(2, 3)
        .write_to(&mut png, image::ImageFormat::Png)
        .expect("image");
    let rows = vec![
        json(
            r#"[{"id":"hidden","character_name":"Hidden","status":"REJECTED"},{"id":"art1","character_name":"Hero","status":"APPROVED"}]"#,
        ),
        json(r#"[{"art_id":"art1"}]"#),
        json(approved),
    ];
    let ((image, external), r) = provider(AUTH, rows, || {
        provider(OTHER, vec![Reply(200, png.into_inner(), None)], || {
            let entries = art(&lib.db, 50).expect("gallery");
            assert_eq!(entries.len(), 1);
            assert!(entries[0].liked_by_me);
            artwork(&lib.db, entries[0].id.clone())
        })
    });
    assert!(image.expect("pixels").starts_with(b"\x89PNG"));
    assert_eq!(query(&r[2])["status"], "eq.APPROVED");
    assert!(
        !external[0].headers.contains_key("authorization")
            && !external[0].headers.contains_key("apikey")
    );
    let pending =
        r#"[{"id":"art1","status":"PENDING","image_url":"https://public.example/private"}]"#;
    let (bad, _) = provider(AUTH, vec![json(pending)], || {
        artwork(&lib.db, "art1".into())
    });
    assert!(bad.is_err());
}

#[test]
fn book_art_requires_one_specific_approved_title_and_keeps_likes() {
    let lib = signed();
    let title = "A&B, Sky#1";
    assert_eq!(
        art_for_book(&lib.db, title.into(), false)
            .expect_err("reject invalid request to get artwork for book"),
        "community.consent"
    );
    assert!(art_for_book(&lib.db, " ".into(), true).is_err());
    assert_eq!(
        art_for_book(&lib.db, "x".repeat(513), true)
            .expect_err("reject invalid request to get artwork for book"),
        LIMIT
    );
    let rows = value!([
        {"id":"a","character_name":"Artist","book_title":title,"status":"APPROVED"},
        {"id":"b","character_name":"Wrong book","book_title":"A&B, Sky#2","status":"APPROVED"},
        {"id":"c","character_name":"Hidden","book_title":title,"status":"PENDING"},
    ]);
    let replies = vec![json(&rows.to_string()), json(r#"[{"art_id":"a"}]"#)];
    let (gallery, requests) = provider(AUTH, replies, || art_for_book(&lib.db, title.into(), true));
    let gallery = gallery.expect("book gallery");
    assert_eq!(gallery.len(), 1);
    assert_eq!(gallery[0].id, "a");
    assert!(gallery[0].liked_by_me);
    let book_query = query(&requests[0]);
    assert_eq!(book_query["book_title"], format!("eq.{title}"));
    assert_eq!(book_query["status"], "eq.APPROVED");
    assert_eq!(book_query["limit"], "50");
    assert_eq!(book_query["order"], "submitted_at.desc");
    assert_eq!(query(&requests[1])["user_id"], format!("eq.{USER}"));
}

#[test]
fn art_detail_pins_the_approved_full_image_and_falls_back_to_preview_only_if_missing() {
    let lib = project();
    let full = format!("{OTHER}/full.png");
    let thumb = format!("{OTHER}/thumb.png");
    let mut image = std::io::Cursor::new(Vec::new());
    image::DynamicImage::new_rgba8(1500, 100)
        .write_to(&mut image, image::ImageFormat::Png)
        .expect("write image fixture");
    let mut bytes = image.into_inner();
    // A PNG tEXt chunk after IHDR, with the CRC for this exact comment.
    // Appending bytes after IEND would make the input invalid.
    bytes.splice(
        33..33,
        *b"\0\0\0\x18tEXtComment\0private-metadata\x6f\x83\x7b\xb1",
    );
    let mut malformed = bytes.clone();
    malformed.extend_from_slice(b"trailing-data");
    let art = value!([{"id":"a","status":"APPROVED","image_url":full,"thumbnail_url":thumb}]);
    let preview = value!([{"id":"a","status":"APPROVED","thumbnail_url":thumb}]);
    let replies = vec![
        json(&art.to_string()),
        json(&preview.to_string()),
        json(&art.to_string()),
    ];
    let external = vec![
        Reply(200, bytes.clone(), None),
        Reply(200, bytes, None),
        Reply(200, malformed, None),
    ];
    let (((), images), requests) = provider(AUTH, replies, || {
        provider(OTHER, external, || {
            for url in [full.clone(), thumb] {
                let result = art_detail(&lib.db, "a".into(), url, true).expect("image");
                assert!(result.starts_with(b"\x89PNG"));
                assert!(
                    !result
                        .windows(b"private-metadata".len())
                        .any(|part| part == b"private-metadata")
                );
                assert_eq!(
                    image::load_from_memory(&result)
                        .expect("decode fixture image")
                        .width(),
                    960
                );
            }
            assert_eq!(
                art_detail(&lib.db, "a".into(), full, true).expect_err("trailing bytes"),
                INVALID
            );
        })
    });
    for request in &requests {
        assert_eq!(query(request)["id"], "eq.a");
        assert_eq!(query(request)["status"], "eq.APPROVED");
    }
    assert!(images[0].line.starts_with("GET /full.png "));
    assert!(images[1].line.starts_with("GET /thumb.png "));
    for request in &images {
        assert!(!request.headers.contains_key("authorization"));
        assert!(!request.headers.contains_key("apikey"));
    }
}

#[test]
fn art_detail_declines_changed_private_or_unapproved_images_and_redirects() {
    let lib = project();
    let full = format!("{OTHER}/full.png");
    assert_eq!(
        art_detail(&lib.db, "a".into(), full.clone(), false)
            .expect_err("reject invalid request to load approved artwork"),
        "community.consent"
    );
    assert!(art_detail(&lib.db, "a".into(), "https://127.0.0.1/local".into(), true).is_err());
    let replies = [
        value!([{"id":"b","status":"APPROVED","image_url":full}]),
        value!([{"id":"a","status":"PENDING","image_url":full}]),
        value!([{"id":"a","status":"APPROVED","image_url":format!("{OTHER}/changed")}]),
        value!([{"id":"a","status":"APPROVED","image_url":full}]),
    ]
    .map(|row| json(&row.to_string()));
    let redirect = Reply(302, vec![], Some(format!("{AUTH}/unapproved")));
    let (((), images), _) = provider(AUTH, replies.into(), || {
        provider(OTHER, vec![redirect], || {
            for expected in [ABSENT, ABSENT, STALE] {
                assert_eq!(
                    art_detail(&lib.db, "a".into(), full.clone(), true)
                        .expect_err("reject invalid request to load approved artwork"),
                    expected
                );
            }
            assert!(art_detail(&lib.db, "a".into(), full.clone(), true).is_err());
        })
    });
    assert_eq!(images.len(), 1);
}

#[test]
fn report_uses_current_account_and_never_resubmits_or_reports_withdrawn_art() {
    let lib = signed();
    let report = |reason: &str, approved| report_art(&lib.db, "a".into(), reason.into(), approved);
    assert_eq!(
        report("Incorrect", false).expect_err("reject invalid request to submit artwork report"),
        "community.consent"
    );
    assert!(report(" ", true).is_err());
    assert_eq!(
        report(&"x".repeat(513), true)
            .expect_err("reject invalid request to submit artwork report"),
        LIMIT
    );
    let approved = r#"[{"id":"a","status":"APPROVED"}]"#;
    let replies = vec![
        json(r#"[{"id":"a","status":"REJECTED"}]"#),
        json(approved),
        reply(503),
        json(approved),
        json(""),
    ];
    let (_, requests) = provider(AUTH, replies, || {
        assert_eq!(
            report("Incorrect", true).expect_err("reject invalid request to submit artwork report"),
            ABSENT
        );
        assert_eq!(
            report("Incorrect", true).expect_err("reject invalid request to submit artwork report"),
            PARTIAL
        );
        report(" Incorrect ", true).expect("explicit retry");
    });
    for post in [&requests[2], &requests[4]] {
        assert!(
            post.line
                .starts_with("POST /rest/v1/character_art_reports ")
        );
        assert_eq!(
            body(post),
            value!({"art_id":"a","reporter_id":USER,"reason":"Incorrect"})
        );
        bearer(post, SESSION);
    }
}

#[test]
fn art_mutations_require_identity_and_use_fixed_like_paths() {
    let lib = signed();
    let mut rows = profile_rows(false);
    rows.extend([
        json(r#"[{"id":"art2","character_name":"Artist","status":"FUTURE"}]"#),
        json("[]"),
        json(""),
        json("true"),
        json(r#"[{"id":"like1"}]"#),
        json(""),
        json("true"),
    ]);
    let (_, r) = provider(AUTH, rows, || {
        let submitted = submit_art(
            &lib.db,
            CommunityArtDraft {
                character_name: "Artist".into(),
                book_title: "Tales".into(),
                image_url: "https://public.example/image".into(),
                approval: Some(review_submission(&lib.db, "art").expect("art").approval),
                ..Default::default()
            },
        )
        .expect("submit");
        assert_eq!(submitted.status, ModerationStatus::Pending);
        assert!(toggle_like(&lib.db, "art2".into()).expect("like"));
        assert!(!toggle_like(&lib.db, "art2".into()).expect("unlike"));
    });
    assert_eq!(body(&r[4])["submitter_id"], USER);
    assert!(body(&r[4]).get("approval").is_none());
    assert!(
        r[9].line
            .starts_with("DELETE /rest/v1/character_art_likes?")
    );
    assert_eq!(query(&r[9])["user_id"], format!("eq.{USER}"));
}
