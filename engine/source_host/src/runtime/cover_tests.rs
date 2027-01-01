use super::{SourceResponse, http, retain_catalog_covers};
use crate::capabilities::{self, COVER_ORIGINS, Capability, Negotiation};
use crate::discovery::{self, Choice, Query, Request, Response, Schema};
use crate::policy::NetworkPolicy;
use serde_json::json;

const SITE: &str = "https://books.test";
const ART: &str = "https://art.test";
const IMAGE: &str = "https://art.test/posters/123.jpg";

fn policy() -> NetworkPolicy {
    NetworkPolicy::strict(vec![SITE.into()]).with_cover_origins(vec![ART.into()])
}

#[test]
fn optional_support_is_versioned_and_never_grants_access() {
    let feature = |version| Capability {
        id: COVER_ORIGINS.into(),
        version,
        required: false,
    };
    let current = capabilities::negotiate([feature(1)]).expect("known contract");
    let next = capabilities::negotiate([feature(2)]).expect("unknown optional revision");
    assert!(current.optional_covers());
    assert!(!next.optional_covers());
    assert!(!Negotiation::default().optional_covers());
    let contract = http::Contract::new("books".into(), None, &current);
    assert!(contract.optional_covers);
    let grants = policy();
    assert!(grants.validate_cached_url(IMAGE, true).is_ok());
    assert!(grants.validate_cached_url(IMAGE, false).is_err());
    assert!(grants.validate_cached_response(IMAGE, "").is_err());
}

#[test]
fn listing_and_search_keep_the_same_books_after_revocation() {
    // Both operations return the same ABI 1 BookPage.
    let mut reply: SourceResponse = serde_json::from_value(json!({
        "kind":"book_page",
        "page":{"has_next_page":true,"books":[
            {"key":"a","title":"One","cover_url":IMAGE},
            {"key":"b","title":"Two","cover_url":"https://elsewhere.test/art.jpg"}
        ]}
    }))
    .expect("catalog reply");
    let mut grants = policy();
    retain_catalog_covers(&mut reply, &grants);
    let SourceResponse::BookPage { page } = &reply else {
        panic!("listing expected");
    };
    assert_eq!(page.books[0].cover_url.as_deref(), Some(IMAGE));
    assert_eq!(
        page.books[1].cover_url.as_deref(),
        Some("https://elsewhere.test/art.jpg")
    );
    grants.cover_origins.clear();
    retain_catalog_covers(&mut reply, &grants);
    let SourceResponse::BookPage { page } = reply else {
        panic!("listing expected");
    };
    assert!(page.has_next_page);
    assert_eq!(page.books.len(), 2);
    assert_eq!(page.books[0].key, "a");
    assert_eq!(page.books[1].title, "Two");
    assert!(page.books.iter().all(|book| book.cover_url.is_some()));
}

#[test]
fn details_never_retain_a_private_credentialed_or_malformed_poster() {
    let mut grants = policy();
    grants.cover_origins.push("https://127.0.0.1".into());
    for raw in [
        "https://art.test@other.test/poster.jpg",
        "https://user@art.test/poster.jpg",
        "https://127.0.0.1/poster.jpg",
        "not a URL",
    ] {
        let mut reply: SourceResponse = serde_json::from_value(json!({
            "kind":"book_details","details":{"key":"a","title":"One","cover_url":raw}
        }))
        .expect("detail reply");
        retain_catalog_covers(&mut reply, &grants);
        let SourceResponse::BookDetails { details } = reply else {
            panic!("details expected");
        };
        assert_eq!(details.title, "One");
        assert!(details.cover_url.is_none());
    }
    // Public CDN covers (including signed query strings) are retained.
    for raw in [
        "https://art.test.other.test/poster.jpg",
        "https://art.test/poster.jpg?signature=fixture",
    ] {
        let mut reply: SourceResponse = serde_json::from_value(json!({
            "kind":"book_details","details":{"key":"a","title":"One","cover_url":raw}
        }))
        .expect("detail reply");
        retain_catalog_covers(&mut reply, &grants);
        let SourceResponse::BookDetails { details } = reply else {
            panic!("details expected");
        };
        assert_eq!(details.cover_url.as_deref(), Some(raw));
    }
}

#[test]
fn only_a_negotiated_cover_is_optional_during_discovery() {
    let mut grants = policy();
    let request = Request::query(
        Schema {
            sections: vec![Choice {
                key: "top".into(),
                kind: "home".into(),
                label: "Top".into(),
            }],
            ..Schema::default()
        },
        Query {
            section: "top".into(),
            ..Query::default()
        },
        &grants,
    )
    .expect("discovery query");
    let mut value = json!({
        "kind":"discovery","version":1,
        "page":{"items":[{
            "key":"a","kind":"anime","title":"One",
            "book_url":"https://books.test/anime/123","cover_url":IMAGE
        }]}
    });
    let read = |v: &serde_json::Value, policy: &NetworkPolicy, optional| {
        discovery::checked_response(v.to_string().as_bytes(), &request, policy, optional)
    };
    let Response::Page(page) = read(&value, &grants, true).expect("allowed cover") else {
        panic!("discovery page expected");
    };
    assert_eq!(page.items[0].cover_url.as_deref(), Some(IMAGE));
    grants.cover_origins.clear();
    // Public HTTPS covers work during discovery even without explicit cover_origins,
    // while book_url and chapter_url remain restricted to approved origins.
    let Response::Page(page) = read(&value, &grants, false).expect("public cover") else {
        panic!("discovery page expected");
    };
    assert_eq!(page.items[0].cover_url.as_deref(), Some(IMAGE));
    let Response::Page(page) = read(&value, &grants, true).expect("public cover") else {
        panic!("discovery page expected");
    };
    assert_eq!(page.items[0].key, "a");
    assert_eq!(page.items[0].cover_url.as_deref(), Some(IMAGE));
    for field in ["book_url", "chapter_url"] {
        let mut wrong = value.clone();
        wrong["page"]["items"][0][field] = json!(IMAGE);
        assert_eq!(
            read(&wrong, &policy(), true).err().as_deref(),
            Some("source.permission")
        );
    }
    value["page"]["items"][0]["cover_url"] = json!({"malformed":true});
    assert_eq!(
        read(&value, &grants, true).err().as_deref(),
        Some("source.invalid_response")
    );
}
