use super::{NetworkPolicy, Url};
use crate::content::{MetadataValue, Segment, Track, VERSION, image_origin_for_review};

fn review(raw: &str) -> Result<String, String> {
    NetworkPolicy::reviewable_origin(&Url::parse(raw).expect("valid URL fixture"))
}

#[test]
fn media_review_names_only_the_exact_canonical_origin() {
    for target in [
        "https://CDN-1.Media.Example.test:443/video.mp4?variant=low",
        "https://cdn-1.media.example.test/other/part.ts",
    ] {
        assert_eq!(
            review(target).expect("media origin"),
            "https://cdn-1.media.example.test"
        );
    }
    assert_eq!(
        review("https://child.cdn-1.media.example.test/part.ts").expect("exact child host"),
        "https://child.cdn-1.media.example.test"
    );
}

#[test]
fn review_rejects_non_public_and_ambiguous_authorities() {
    for target in [
        "http://media.example.test/file",
        "https://viewer@media.example.test/file",
        "https://media.example.test/file#part",
        "https://media.example.test:8443/file",
        "https://localhost/file",
        "https://stream.localhost/file",
        "https://stream.local/file",
        "https://stream.internal/file",
        "https://stream.lan/file",
        "https://stream.home/file",
        "https://stream.home.arpa/file",
        "https://stream.onion/file",
        "https://127.0.0.1/file",
        "https://[::1]/file",
        "https://169.254.169.254/file",
        "https://8.8.8.8/file",
        "https://[2606:4700:4700::1111]/file",
        "https://intranet/file",
        "https://cdn.example.test./file",
        "https://cdn..example.test/file",
        "https://edge_1.example.test/file",
        "https://-edge.example.test/file",
        "https://edge-.example.test/file",
    ] {
        assert!(review(target).is_err(), "{target}");
    }
}

#[test]
fn review_enforces_label_domain_and_full_url_bounds() {
    let label = "a".repeat(63);
    let host = format!("{label}.{label}.{label}.{}.test", "b".repeat(56));
    assert_eq!(host.len(), 253);
    assert_eq!(
        review(&format!("https://{host}/")).expect("maximum domain length"),
        format!("https://{host}")
    );
    assert!(review(&format!("https://{host}x/")).is_err());
    assert!(review(&format!("https://{label}a.example.test/")).is_err());

    let base = "https://media.example.test/";
    let longest = format!("{base}{}", "a".repeat(4096 - base.len()));
    assert!(review(&longest).is_ok());
    assert!(review(&format!("{longest}a")).is_err());
}

#[test]
fn nominating_an_origin_never_expands_catalog_or_cover_permissions() {
    let catalog = "https://books.example.test";
    let cover = "https://covers.example.test";
    let media = "https://media.example.test/file.mp4";
    let policy = NetworkPolicy::strict(vec![catalog.into()]).with_cover_origins(vec![cover.into()]);

    assert_eq!(
        review(media).expect("reviewable media origin"),
        "https://media.example.test"
    );
    assert_eq!(review(cover).expect("reviewable cover origin"), cover);
    assert!(policy.validate_cached_response(catalog, "").is_ok());
    assert!(policy.validate_cached_url(cover, true).is_ok());
    assert!(policy.validate_cached_response(cover, "").is_err());
    assert!(policy.validate_cached_response(catalog, media).is_err());
    assert!(policy.validate_cached_response(media, "").is_err());
    // Any public HTTPS image/cover URL is allowed, while private hosts stay blocked.
    assert!(policy.validate_cached_url(media, true).is_ok());
    assert!(
        policy
            .validate_cached_url("https://127.0.0.1/art.jpg", true)
            .is_err()
    );
    assert_eq!(policy.approved_origins, [catalog]);
    assert_eq!(policy.cover_origins, [cover]);
    assert!(!policy.allow_loopback);
}

#[test]
fn illustrated_review_still_requires_one_explicit_direct_canonical_page() {
    let mut page = Segment {
        kind: "image".into(),
        tracks: vec![Track {
            kind: "image".into(),
            url: Some("https://pages.example.test:443/book/1.jpg".into()),
            ..Track::default()
        }],
        ..Segment::default()
    };
    assert_eq!(
        image_origin_for_review(&page).expect("undeclared origin"),
        None
    );
    page.metadata.insert(
        "omnira.illustrated".into(),
        MetadataValue {
            version: VERSION,
            values: [("origin".into(), "review".into())].into(),
        },
    );
    assert_eq!(
        image_origin_for_review(&page)
            .expect("declared image origin")
            .as_deref(),
        Some("https://pages.example.test")
    );

    for raw in [
        "https://pages.example.test/book/1.jpg?variant=low",
        "https://pages.example.test/",
        "https://pages.example.test/book//1.jpg",
        "https://pages.example.test/book/../1.jpg",
        "https://pages.example.test/book%2F1.jpg",
        "https://PAGES.example.test/book/1.jpg",
    ] {
        assert!(review(raw).is_ok());
        page.tracks[0].url = Some(raw.into());
        assert!(image_origin_for_review(&page).is_err(), "{raw}");
    }
    page.tracks[0].url = Some("https://edge-.example.test/book/1.jpg".into());
    assert!(image_origin_for_review(&page).is_err());
    page.tracks[0].url = Some("https://pages.example.test/book/1.jpg".into());
    assert!(image_origin_for_review(&page).is_ok());
    page.tracks[0].deferred_key = Some("asset".into());
    assert!(image_origin_for_review(&page).is_err());
    page.tracks[0].deferred_key = None;
    page.tracks.push(page.tracks[0].clone());
    assert!(image_origin_for_review(&page).is_err());
}
