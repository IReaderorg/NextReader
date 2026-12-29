use super::{
    Approvals, DENIED, Instant, LIMIT, MAX_DECISIONS, NetworkPolicy, REVIEW_TIME, Review, STALE,
    Url,
};

const CDN: &str = "https://cdn.example.test";
const OTHER: &str = "https://edge.cdn.example.test";

#[test]
fn storage_replicas_must_serve_the_selected_archive_file() {
    let movie =
        Url::parse("https://archive.org/download/example/folder/film%20A.mp4").expect("movie");
    let selected = super::archive_download(&movie, false).expect("direct file");
    assert!(super::archive_download(&movie, true).is_none());
    for suffix in ["srt", "vtt"] {
        let origin = Url::parse(&format!("https://archive.org/download/example/fr.{suffix}"))
            .expect("caption");
        let file = super::archive_download(&origin, true).expect("subtitle");
        let replica = Url::parse(&format!("https://ia000123.us.archive.org/2/items/{file}"))
            .expect("replica");
        assert!(super::archive_replica(&replica, file));
        assert!(!super::archive_replica(&replica, selected));
        assert!(super::archive_download(&origin, false).is_none());
    }
    let replica = |prefix: &str| {
        Url::parse(&format!("{prefix}/items/{selected}")).expect("synthetic redirect")
    };
    for prefix in [
        "https://ia000123.us.archive.org/8",
        "https://ia999001.us.archive.org/17",
        "https://dn000123.us.archive.org/4",
        "https://dn999001.ca.archive.org/23",
    ] {
        let mut url = replica(prefix);
        assert!(super::archive_replica(&url, selected));
        assert!(!super::archive_replica(&url, "other/folder/film%20A.mp4"));
        url.set_query(Some("preview=1"));
        assert!(!super::archive_replica(&url, selected));
    }
    for prefix in [
        "http://ia000123.us.archive.org/8",
        "https://ia000123.us.archive.org:9000/8",
        "https://ia000123.us.archive.org.example.test/8",
        "https://ia00012a.us.archive.org/8",
        "https://dn00012a.us.archive.org/8",
        "https://dn000123.eu.archive.org/8",
        "https://dn000123.ca.archive.org.example.test/8",
        "https://dn000123.ca.archive.org:8443/8",
        "https://ia000123.ca.archive.org/8",
        "http://dn000123.us.archive.org/8",
        "https://dn000123.us.archive.org/8/extra",
        "https://dn123.ca.archive.org/8",
        "https://extra.ia000123.us.archive.org/8",
        "https://ia000123.us.archive.org/8/elsewhere",
    ] {
        assert!(!super::archive_replica(&replica(prefix), selected));
    }
    for url in [
        "https://archive.org/download/example/folder%2Ffilm.mp4",
        "https://archive.org/download/example/film.mp4?preview=1",
        "https://archive.org/download/example/film.mp4#preview",
        "https://archive.org/download/example/playlist.m3u8",
        "https://archive.org.example.test/download/example/film.mp4",
    ] {
        assert!(super::archive_download(&Url::parse(url).expect("URL"), false).is_none());
    }
}

#[test]
fn pending_redirect_is_stable_until_an_exact_decision() {
    let mut review = Review::default();
    assert_eq!(review.pending(), None);
    assert_eq!(review.decide(CDN, true), Err(STALE.into()));

    assert_eq!(review.allow(CDN.into(), true), Err(DENIED.into()));
    assert_eq!(review.pending(), Some(CDN));
    let first = review.pending.clone();
    for target in [CDN, OTHER] {
        assert_eq!(review.allow(target.into(), true), Err(DENIED.into()));
        assert_eq!(review.pending, first);
    }
    for changed in [
        OTHER,
        "https://cdn.example.test/",
        "https://cdn.example.test:8443",
    ] {
        assert_eq!(review.decide(changed, true), Err(STALE.into()));
        assert_eq!(review.pending(), Some(CDN));
    }

    assert_eq!(review.decide(CDN, true), Ok(()));
    assert_eq!(review.pending(), None);
    assert_eq!(review.decide(CDN, false), Err(STALE.into()));
    assert_eq!(review.allow(CDN.into(), true), Ok(()));
    assert_eq!(review.allow(OTHER.into(), true), Err(DENIED.into()));
    assert_eq!(review.decide(CDN, true), Err(STALE.into()));
    assert_eq!(review.pending(), Some(OTHER));
}

#[test]
fn denial_is_final_for_this_playback_and_does_not_replace_another_prompt() {
    let mut review = Review::default();
    assert_eq!(review.allow(CDN.into(), true), Err(DENIED.into()));
    assert_eq!(review.decide(CDN, false), Ok(()));
    assert_eq!(review.allow(CDN.into(), true), Err(DENIED.into()));
    assert_eq!(review.pending(), None);
    assert_eq!(review.decide(CDN, true), Err(STALE.into()));

    assert_eq!(review.allow(OTHER.into(), true), Err(DENIED.into()));
    assert_eq!(review.allow(CDN.into(), true), Err(DENIED.into()));
    assert_eq!(review.pending(), Some(OTHER));
    assert_eq!(review.decide(OTHER, true), Ok(()));
    assert_eq!(review.allow(OTHER.into(), false), Ok(()));
    assert_eq!(review.allow(CDN.into(), false), Err(DENIED.into()));
}

#[test]
fn playlist_references_can_use_but_never_request_a_redirect_approval() {
    let mut review = Review::default();
    assert_eq!(review.allow(CDN.into(), false), Err(DENIED.into()));
    assert_eq!(review.pending(), None);

    assert_eq!(review.allow(CDN.into(), true), Err(DENIED.into()));
    assert_eq!(review.allow(CDN.into(), false), Err(DENIED.into()));
    assert_eq!(review.allow(OTHER.into(), false), Err(DENIED.into()));
    assert_eq!(review.pending(), Some(CDN));
    assert_eq!(review.decide(CDN, true), Ok(()));
    assert_eq!(review.allow(CDN.into(), false), Ok(()));
    assert_eq!(review.allow(OTHER.into(), false), Err(DENIED.into()));
    assert_eq!(review.pending(), None);
}

#[test]
fn expired_prompts_cannot_be_answered_and_do_not_consume_decisions() {
    let mut review = Review::default();
    for _ in 0..MAX_DECISIONS {
        assert_eq!(review.allow(CDN.into(), true), Err(DENIED.into()));
        review.pending.as_mut().expect("pending review").1 = Instant::now() - REVIEW_TIME;
        // The decision itself must check expiry, even without another UI poll.
        assert_eq!(review.decide(CDN, true), Err(STALE.into()));
        assert_eq!(review.pending(), None);
        assert_eq!(review.allow(CDN.into(), false), Err(DENIED.into()));
    }
    assert_eq!(review.allow(CDN.into(), true), Err(DENIED.into()));
    review.pending.as_mut().expect("last pending review").1 = Instant::now() - REVIEW_TIME;
    assert_eq!(review.allow(OTHER.into(), true), Err(DENIED.into()));
    assert_eq!(review.decide(CDN, false), Err(STALE.into()));
    assert_eq!(review.pending(), Some(OTHER));
}

#[test]
fn limit_counts_both_answers_without_revoking_prior_decisions() {
    let mut review = Review::default();
    for index in 0..MAX_DECISIONS {
        let origin = format!("https://edge-{index}.example.test");
        assert_eq!(review.allow(origin.clone(), true), Err(DENIED.into()));
        assert_eq!(review.decide(&origin, index % 2 == 0), Ok(()));
    }
    assert_eq!(review.allow(CDN.into(), false), Err(DENIED.into()));
    assert_eq!(review.allow(CDN.into(), true), Err(LIMIT.into()));
    assert_eq!(review.pending(), None);
    assert_eq!(review.decide(CDN, true), Err(STALE.into()));
    assert_eq!(
        review.allow("https://edge-0.example.test".into(), true),
        Ok(())
    );
    assert_eq!(
        review.allow("https://edge-1.example.test".into(), true),
        Err(DENIED.into())
    );
    assert_eq!(review.pending(), None);
}

#[test]
fn catalog_access_and_each_playback_have_separate_review_scopes() {
    let catalog = NetworkPolicy::strict(vec![CDN.into()]);
    let url = Url::parse("https://cdn.example.test/movie.mp4?variant=low").expect("media URL");
    assert!(catalog.validate_cached_response(url.as_str(), "").is_ok());
    let origin = NetworkPolicy::reviewable_origin(&url).expect("reviewable media origin");

    let first = Approvals::default();
    let mut selected = first.0.lock().expect("first lease");
    assert_eq!(selected.allow(origin.clone(), true), Err(DENIED.into()));
    assert_eq!(selected.pending(), Some(CDN));
    assert_eq!(selected.decide(CDN, true), Ok(()));
    assert_eq!(selected.allow(OTHER.into(), true), Err(DENIED.into()));
    assert_eq!(selected.decide(OTHER, false), Ok(()));

    let next = Approvals::default();
    let mut fresh = next.0.lock().expect("replacement lease");
    assert_eq!(fresh.pending(), None);
    assert_eq!(fresh.allow(origin, false), Err(DENIED.into()));
    assert_eq!(fresh.allow(OTHER.into(), true), Err(DENIED.into()));
    assert_eq!(fresh.pending(), Some(OTHER));
    assert_eq!(fresh.decide(OTHER, true), Ok(()));

    assert_eq!(selected.allow(CDN.into(), false), Ok(()));
    assert_eq!(selected.allow(OTHER.into(), false), Err(DENIED.into()));
    assert_eq!(fresh.allow(OTHER.into(), false), Ok(()));
    assert!(catalog.validate_cached_response(OTHER, "").is_err());
}
