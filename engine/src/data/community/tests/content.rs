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
    assert_eq!(body(&r[3])["genres"], value!(["fantasy", "月"]));
    assert_eq!(body(&r[3])["contributor_name"], "Núria");
    assert_eq!(body(&r[4])["book_id"], "new");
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
                ..Default::default()
            },
        )
        .expect("submit");
        assert_eq!(submitted.status, ModerationStatus::Pending);
        assert!(toggle_like(&lib.db, "art2".into()).expect("like"));
        assert!(!toggle_like(&lib.db, "art2".into()).expect("unlike"));
    });
    assert_eq!(body(&r[3])["submitter_id"], USER);
    assert!(
        r[8].line
            .starts_with("DELETE /rest/v1/character_art_likes?")
    );
    assert_eq!(query(&r[8])["user_id"], format!("eq.{USER}"));
}
