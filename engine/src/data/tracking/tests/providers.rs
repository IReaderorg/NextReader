use super::*;
use ReadingStatus::{Complete, Reading, Repeating};
use Tracker::{AniList, Kitsu, MangaUpdates, MyAnimeList, MyNovelList};

#[test]
fn anilist_graphql_conflicts_and_automatic_progress_preserve_scores() {
    let (_dir, db) = library();
    let current =
        r#"{"data":{"Media":{"mediaListEntry":{"status":"CURRENT","progress":2,"score":84}}}}"#;
    let paused =
        r#"{"data":{"Media":{"mediaListEntry":{"status":"PAUSED","progress":2,"score":84}}}}"#;
    let saved = r#"{"data":{"SaveMediaListEntry":{"id":17}}}"#;
    let (_, requests) = provider(
        ANILIST,
        vec![
            json(r#"{"data":{"Viewer":{"id":5,"name":"A"}}}"#),
            json(
                r#"{"data":{"Page":{"media":[{"id":7,"chapters":12,"title":{"romaji":"Moon"}}]}}}"#,
            ),
            json(current),
            json(paused),
            json(paused),
            json(current),
            json(saved),
            json(
                r#"{"data":{"Media":{"mediaListEntry":{"status":"CURRENT","progress":4,"score":84}}}}"#,
            ),
            json(saved),
        ],
        || {
            connect(&db, sign_in(AniList)).expect("connect");
            link_first(&db, AniList);
            assert_eq!(
                send(&db, AniList, 3, Reading, None),
                Err("tracking.conflict".into())
            );
            automatic(&db, AniList, true).expect("enable");
            for (c, total, hidden) in [
                (3, 12, true),
                (2, 12, false),
                (13, 20, false),
                (3, 2, false),
                (3, 12, false),
                (4, 12, false),
                (4, 12, false),
            ] {
                record(&db, BOOK, c, total, hidden).expect("progress");
            }
            let link = info(&db, AniList).link.expect("linked");
            assert_eq!(link.last.expect("progress").score, Some(8));
            assert!(link.automatic);
            send(&db, AniList, 5, Repeating, Some(9)).expect("manual");
        },
    );
    authenticated(&requests);
    assert!(requests.iter().all(|r| r.line == "POST / HTTP/1.1\r\n"));
    assert_eq!(body(&requests[1])["variables"]["search"], "月 & 星");
    assert_eq!(
        body(&requests[6])["variables"],
        value!({"mediaId":7,"status":"CURRENT","progress":4})
    );
    assert_eq!(body(&requests[8])["variables"]["score"], 90);
    assert_eq!(body(&requests[8])["variables"]["status"], "REPEATING");
}

#[test]
fn mal_validates_target_and_preserves_rating_on_patch() {
    let (_dir, db) = library();
    let current = r#"{"id":57,"my_list_status":{"status":"reading","is_rereading":true,"num_chapters_read":1,"score":7}}"#;
    let (_, r) = provider(
        MAL,
        vec![
            json(r#"{"id":2,"name":"M"}"#),
            json(r#"{"data":[{"node":{"id":57,"title":"Moon","num_chapters":12}}]}"#),
            json(current),
            json(current),
            json(r#"{"status":"reading","num_chapters_read":4}"#),
            json(r#"{"id":58}"#),
            json(r#"{"id":57}"#),
        ],
        || {
            connect(&db, sign_in(MyAnimeList)).expect("connect");
            link_first(&db, MyAnimeList);
            assert_eq!(
                info(&db, MyAnimeList)
                    .link
                    .expect("link")
                    .last
                    .expect("progress")
                    .status,
                Repeating
            );
            send(&db, MyAnimeList, 4, Reading, None).expect("patch");
            assert_eq!(
                info(&db, MyAnimeList)
                    .link
                    .expect("link")
                    .last
                    .expect("progress")
                    .score,
                Some(7)
            );
            automatic(&db, MyAnimeList, true).expect("automatic");
            let refresh = || change(&db, request(&db, MyAnimeList, TrackingAction::Refresh));
            assert_eq!(refresh(), Err("tracking.invalidResponse".into()));
            refresh().expect("missing");
            let result = info(&db, MyAnimeList).link.expect("linked");
            assert!(!result.automatic && result.last.is_none());
            assert_eq!(
                automatic(&db, MyAnimeList, true),
                Err("tracking.rejected".into())
            );
        },
    );
    authenticated(&r);
    assert!(r[0].line.starts_with("GET /v2/users/@me "));
    assert_eq!(query(&r[1])["q"], "月 & 星");
    assert!(r[4].line.starts_with("PATCH /v2/manga/57/my_list_status "));
    assert!(!form(&r[4]).contains_key("score"));
    assert_eq!(form(&r[4])["is_rereading"], "false");
}

#[test]
fn kitsu_create_and_patch_use_different_json_api_identities() {
    let (_dir, db) = library();
    let empty = r#"{"data":[]}"#;
    let stored = r#"{"data":{"id":"entry-6"}}"#;
    let (_, r) = provider(
        KITSU,
        vec![
            json(r#"{"data":[{"id":"u","attributes":{"name":"K"}}]}"#),
            json(
                r#"{"data":[{"id":"n","attributes":{"canonicalTitle":"Moon","chapterCount":12}}]}"#,
            ),
            json(empty),
            json(empty),
            json(stored),
            json(
                r#"{"data":[{"id":"entry-6","attributes":{"status":"current","progress":1,"ratingTwenty":16,"reconsuming":true}}]}"#,
            ),
            json(stored),
            json(r#"{"data":[{},{}]}"#),
        ],
        || {
            connect(&db, sign_in(Kitsu)).expect("connect");
            link_first(&db, Kitsu);
            send(&db, Kitsu, 1, Repeating, Some(8)).expect("create");
            send(&db, Kitsu, 2, Reading, None).expect("update");
            assert_eq!(
                change(&db, request(&db, Kitsu, TrackingAction::Refresh)),
                Err("tracking.invalidResponse".into())
            );
        },
    );
    authenticated(&r);
    assert!(
        r.iter()
            .all(|row| row.headers["accept"] == "application/vnd.api+json")
    );
    assert_eq!(query(&r[0])["filter[self]"], "true");
    assert_eq!(query(&r[2])["filter[mangaId]"], "n");
    assert!(r[4].line.starts_with("POST /api/edge/library-entries "));
    assert_eq!(
        body(&r[4])["data"]["relationships"]["user"]["data"]["id"],
        "u"
    );
    assert_eq!(body(&r[4])["data"]["attributes"]["ratingTwenty"], 16);
    assert!(
        r[6].line
            .starts_with("PATCH /api/edge/library-entries/entry-6 ")
    );
    assert_eq!(body(&r[6])["data"]["id"], "entry-6");
    assert!(
        body(&r[6])["data"]["attributes"]
            .get("ratingTwenty")
            .is_none()
    );
}

#[test]
fn manga_updates_only_searches_anonymously_and_never_sends_unsupported_fields() {
    let (_dir, db) = library();
    let missing = || Reply(404, vec![], None);
    let ok = r#"{"status":"success"}"#;
    let (_, r) = provider(
        MANGA,
        vec![
            json("[{}]"),
            json(
                r#"{"results":[{"record":{"series_id":724,"title":"Moon","latest_chapter":12}}]}"#,
            ),
            missing(),
            missing(),
            json(ok),
            json(r#"{"series":{"id":724},"list_id":0,"status":{"chapter":4}}"#),
            json(ok),
        ],
        || {
            connect(&db, sign_in(MangaUpdates)).expect("connect");
            link_first(&db, MangaUpdates);
            assert_eq!(
                send(&db, MangaUpdates, 1, Repeating, None),
                Err("tracking.rejected".into())
            );
            assert_eq!(
                send(&db, MangaUpdates, 1, Reading, Some(1)),
                Err("tracking.rejected".into())
            );
            send(&db, MangaUpdates, 4, Reading, None).expect("create");
            send(&db, MangaUpdates, 12, Complete, None).expect("update");
        },
    );
    authenticated(&r[..1]);
    authenticated(&r[2..]);
    assert!(!r[1].headers.contains_key("authorization"));
    assert_eq!(body(&r[1])["search"], "月 & 星");
    assert!(r[4].line.starts_with("POST /v1/lists/series "));
    assert!(r[6].line.starts_with("POST /v1/lists/series/update "));
    assert_eq!(
        body(&r[6]),
        value!([{"series":{"id":724},"list_id":2,"status":{"chapter":12}}])
    );
}

#[test]
fn novel_server_uses_only_the_confirmed_origin_and_checks_remote_identity() {
    let (_dir, db) = library();
    assert_eq!(
        origin("  https://NOVEL.example:443/  ").expect("canonical"),
        NOVEL
    );
    for address in [
        "http://novel.example",
        "https://127.0.0.1",
        "https://localhost",
        "https://user@novel.example",
        "https://novel.example/?token",
        "https://novel.example:444",
        "https://novel.example/other",
        "https://novel.example/#",
        "https://novel.example/../",
        "https://novel.example\\",
        "https://[::1]",
    ] {
        assert_eq!(
            origin(address),
            Err("tracking.rejected".into()),
            "{address}"
        );
    }
    let missing = || Reply(404, vec![], None);
    let (_, r) = provider(
        NOVEL,
        vec![
            json(r#"{"novels":[]}"#),
            json(r#"{"data":{"novels":[{"id":"slug-1","title":"Moon","total_chapters":12}]}}"#),
            missing(),
            missing(),
            json(r#"{"success":true}"#),
            json(
                r#"{"data":{"id":"slug-1","progress":{"status":"reading","current_chapter":3,"score":60}}}"#,
            ),
            json(r#"{"success":true}"#),
            json(r#"{"data":{"id":"slug-2"}}"#),
        ],
        || {
            connect(&db, sign_in(MyNovelList)).expect("connect");
            assert_eq!(
                info(&db, MyNovelList).host.as_deref(),
                Some("novel.example")
            );
            link_first(&db, MyNovelList);
            send(&db, MyNovelList, 3, Reading, Some(6)).expect("create");
            send(&db, MyNovelList, 7, Reading, None).expect("update");
            assert_eq!(
                change(&db, request(&db, MyNovelList, TrackingAction::Refresh)),
                Err("tracking.invalidResponse".into())
            );
        },
    );
    authenticated(&r);
    assert!(r[0].line.starts_with("GET /api/v1/novels?per_page=1 "));
    assert!(
        r[4].line
            .starts_with("POST /api/v1/novels/slug-1/progress ")
    );
    assert!(r[6].line.starts_with("PUT /api/v1/novels/slug-1/progress "));
    assert_eq!(body(&r[4])["score"], 60);
    assert!(body(&r[6]).get("score").is_none());
}
