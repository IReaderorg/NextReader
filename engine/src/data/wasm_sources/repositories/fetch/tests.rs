use super::super::SourceInstaller;
use super::*;
use crate::data::wasm_sources::{add_repository, remove_repository, repositories::review};
use serde_json::{Value, json};

// These tests intentionally reserve and revoke a global transport slot.
pub(super) static REFRESH: Mutex<()> = Mutex::new(());

const ROOT: &str = "https://8.8.8.8/index.json";

fn catalog(ids: &[&str]) -> Value {
    let rows = ids
        .iter()
        .map(|id| {
            json!({
                "id": format!("org.omnira.{id}"), "name": id, "lang": "en",
                "abi": 1, "version": 1, "sha256": "a".repeat(64),
                "origins": ["https://books.example.test"],
                "wasm_url": format!("https://8.8.8.8/{id}.wasm")
            })
        })
        .collect::<Vec<_>>();
    json!({"repo_version": 1, "name": "Fixture", "sources": rows})
}

fn group(dir: &str, child: &Value) -> Value {
    let bytes = serde_json::to_vec(child).expect("group JSON");
    json!({"path":format!("{dir}/index.min.json"), "size":bytes.len(),"sha256":sha256_hex(&bytes)})
}

fn response(body: &Value) -> Result<RawHttpResponse, String> {
    Ok(RawHttpResponse {
        status: 200,
        headers: vec![],
        body: serde_json::to_vec(body).expect("catalog JSON"),
    })
}

#[test]
fn one_parent_refreshes_all_groups_and_retains_failed_rows_only_for_display() {
    let _slot = REFRESH.lock().expect("refresh test slot");
    let profile = tempfile::tempdir().expect("isolated profile");
    let dir = profile.path().to_str().expect("profile path");
    add_repository(dir, ROOT).expect("register parent");
    let mut parent = catalog(&["parent"]);
    let first = catalog(&["first", "moved"]);
    let second = catalog(&["second"]);
    let third = catalog(&["third"]);
    parent["source_indexes"] = json!([
        group("en", &first),
        group("asia", &second),
        group("world", &third)
    ]);
    let mut calls = Vec::new();
    let mut refresh = |root: &Value, en: &Value, asia: &Value| {
        let pending = fetch_with(dir, ROOT, Purpose::Review, |url, _| {
            calls.push(url.to_string());
            match url {
                ROOT => response(root),
                "https://8.8.8.8/en/index.min.json" => response(en),
                "https://8.8.8.8/asia/index.min.json" => response(asia),
                "https://8.8.8.8/world/index.min.json" => response(&third),
                _ => panic!("unapproved address"),
            }
        })
        .expect("fixture review");
        review::review_pending(dir, pending).expect("fixture review")
    };
    let initial = refresh(&parent, &first, &second);
    assert_eq!(initial.index_count, 4);
    assert!(!initial.partial);
    let tokens = initial
        .releases
        .iter()
        .map(|row| row.release.as_str())
        .collect::<std::collections::BTreeSet<_>>();
    assert_eq!(tokens.len(), 5);
    assert_eq!(
        initial
            .releases
            .iter()
            .filter(|row| row.child_index_url.is_none())
            .count(),
        1
    );
    assert!(initial.releases.iter().any(|row| row.name == "second"
        && row.child_index_url.as_deref() == Some("https://8.8.8.8/asia/index.min.json")));
    assert_eq!(
        SourceInstaller::new(dir)
            .list_repositories()
            .expect("saved pins"),
        vec![ROOT]
    );
    for row in &initial.releases {
        assert_eq!(
            review::selected_id(dir, ROOT, &row.release).expect("fixture review"),
            (row.id.clone(), ROOT.to_owned())
        );
    }

    let changed = catalog(&["new"]);
    let expanded = catalog(&["second", "moved"]);
    parent["source_indexes"] = json!([
        group("en", &changed),
        group("asia", &expanded),
        group("world", &third)
    ]);
    let partial = refresh(&parent, &catalog(&["untrusted"]), &expanded);
    assert!(partial.partial && !partial.unchanged);
    assert_eq!(partial.releases.len(), 5);
    let cached = partial
        .releases
        .iter()
        .find(|row| row.name == "first")
        .expect("first child");
    assert!(cached.cached_only && !cached.compatible && cached.release.is_empty());
    assert!(
        partial
            .releases
            .iter()
            .any(|row| row.name == "moved" && !row.cached_only)
    );
    assert!(!partial.releases.iter().any(|row| row.name == "untrusted"));
    let old = &initial
        .releases
        .iter()
        .find(|row| row.name == "first")
        .expect("first child")
        .release;
    assert_eq!(
        review::selected_id(dir, ROOT, old).expect_err("expired review"),
        STALE
    );

    let complete = refresh(&parent, &changed, &expanded);
    assert!(!complete.partial && !complete.unchanged);
    assert!(
        complete
            .releases
            .iter()
            .any(|row| row.name == "new" && row.compatible)
    );
    assert!(!complete.releases.iter().any(|row| row.cached_only));
    let unchanged = refresh(&parent, &changed, &expanded);
    assert!(!unchanged.partial && unchanged.unchanged);
    assert_eq!(calls.len(), 4 + 3 + 2 + 1);
}

#[test]
fn duplicate_groups_and_revocation_cannot_supply_install_receipts() {
    let _slot = REFRESH.lock().expect("refresh test slot");
    let profile = tempfile::tempdir().expect("isolated profile");
    let dir = profile.path().to_str().expect("profile path");
    add_repository(dir, ROOT).expect("register parent");
    let mut parent = catalog(&["first"]);
    let conflicting = catalog(&["first"]);
    let extra = catalog(&["other"]);
    parent["source_indexes"] = json!([group("en", &conflicting), group("asia", &extra)]);
    let pending = fetch_with(dir, ROOT, Purpose::Review, |url, _| {
        if url == ROOT {
            response(&parent)
        } else if url.contains("/en/") {
            response(&conflicting)
        } else {
            response(&extra)
        }
    })
    .expect("fixture review");
    let partial = review::review_pending(dir, pending).expect("fixture review");
    assert!(partial.partial);
    assert_eq!(partial.releases.len(), 2);
    let mut requests = 0;
    parent["source_indexes"] = json!([group("first", &extra), group("second", &extra)]);
    let cancelled = fetch_with(dir, ROOT, Purpose::Review, |url, _| {
        requests += 1;
        if url == ROOT {
            return response(&parent);
        }
        remove_repository(dir, ROOT).expect("remove root");
        response(&extra)
    });
    assert_eq!(cancelled.err().as_deref(), Some(STALE));
    assert_eq!(requests, 2);
    assert_eq!(current(dir, ROOT).err().as_deref(), Some(STALE));
}

#[test]
fn each_index_keeps_its_own_bound_and_a_legacy_parent_drops_the_groups() {
    let _slot = REFRESH.lock().expect("refresh test slot");
    let profile = tempfile::tempdir().expect("isolated profile");
    let dir = profile.path().to_str().expect("profile path");
    let ids = (0..500).map(|i| format!("book{i}")).collect::<Vec<_>>();
    let child = catalog(&ids.iter().map(String::as_str).collect::<Vec<_>>());
    let mut parent = catalog(&["root"]);
    parent["source_indexes"] = json!([group("en", &child)]);
    let fetch_parent = |root: &Value, page: &Value| {
        let pending = fetch_with(dir, ROOT, Purpose::Review, |url, _| {
            if url == ROOT {
                response(root)
            } else {
                response(page)
            }
        })
        .expect("fetch");
        review::review_pending(dir, pending).expect("review")
    };
    let review = fetch_parent(&parent, &child);
    assert_eq!(review.releases.len(), 501);
    assert!(!review.partial);
    let mut over = child.clone();
    over["sources"]
        .as_array_mut()
        .expect("rows")
        .push(catalog(&["extra"])["sources"][0].clone());
    parent["source_indexes"] = json!([group("en", &over)]);
    let partial = fetch_parent(&parent, &over);
    assert!(partial.partial);
    assert_eq!(
        partial
            .releases
            .iter()
            .filter(|row| row.cached_only)
            .count(),
        500
    );
    let root_only = fetch_parent(&catalog(&["root"]), &over);
    assert!(!root_only.partial);
    assert_eq!(root_only.index_count, 1);
    assert_eq!(root_only.releases.len(), 1);
}

#[test]
fn malformed_parents_and_untrusted_locations_cannot_trigger_child_requests() {
    let _slot = REFRESH.lock().expect("refresh test slot");
    let profile = tempfile::tempdir().expect("isolated profile");
    let dir = profile.path().to_str().expect("profile path");
    for path in [
        "https://unrelated.example/index.min.json",
        "../index.min.json",
        "other/index.json?token=value",
    ] {
        let mut parent = catalog(&["root"]);
        let mut entry = group("en", &catalog(&["child"]));
        entry["path"] = json!(path);
        parent["source_indexes"] = json!([entry]);
        assert!(
            fetch_with(dir, ROOT, Purpose::Review, |url, _| {
                assert_eq!(url, ROOT);
                response(&parent)
            })
            .is_err()
        );
    }
    let mut parent = catalog(&["root", "root"]);
    parent["source_indexes"] = json!([group("en", &catalog(&["child"]))]);
    assert!(
        fetch_with(dir, ROOT, Purpose::Review, |url, _| {
            assert_eq!(url, ROOT);
            response(&parent)
        })
        .is_err()
    );
}

#[test]
fn signed_children_keep_the_parent_policy_and_never_advance_on_partial_reads() {
    let _slot = REFRESH.lock().expect("refresh test slot");
    let profile = tempfile::tempdir().expect("isolated profile");
    let dir = profile.path().to_str().expect("profile path");
    let mut policy = preferences::policy(dir, ROOT).expect("policy");
    policy.public_key = Some("b".repeat(64));
    let mirror = "https://8.8.4.4/repo/index.json";
    policy.mirror_url = Some(mirror.to_owned());
    let policy = preferences::configure(dir, ROOT, policy, true).expect("pin");
    let saved = preferences::load(dir, ROOT).expect("read pin");
    let mut parent = catalog(&["root"]);
    let child = catalog(&["signed"]);
    parent["source_indexes"] = json!([group("en", &child)]);
    let raw = serde_json::to_vec(&parent).expect("fixture");
    let flight = Flight::begin(dir, &scope(dir, ROOT)).expect("flight");
    let pages = Groups::load(&saved, &raw, None, &flight, |target| {
        assert_eq!(target, "https://8.8.4.4/repo/en/index.min.json");
        response(&child)
    })
    .expect("complete");
    // Signature verification is covered at the host. Exercise the profile
    // ownership and sequence floor after a complete, verified projection.
    let protected = pages.protected().expect("covered identities");
    assert_eq!(protected, vec![vec!["org.omnira.signed".to_owned()]]);
    preferences::accept(
        dir,
        &saved,
        7,
        &sha256_hex(&raw),
        vec!["org.omnira.root".to_owned()],
        protected,
    )
    .expect("accept");
    let saved = preferences::load(dir, ROOT).expect("reopen");
    assert!(preferences::check_owner(dir, None, "org.omnira.SIGNED").is_err());
    assert!(preferences::check_owner(dir, Some(ROOT), "org.omnira.signed").is_ok());
    let failed = Groups::load(&saved, &raw, None, &flight, |_| {
        response(&catalog(&["wrong"]))
    });
    assert_eq!(failed.err().as_deref(), Some("repository.integrity"));
    assert_eq!(
        preferences::load(dir, ROOT).expect("reopen").sequence,
        Some(7)
    );
    assert!(preferences::accept(dir, &saved, 6, &"d".repeat(64), vec![], vec![]).is_err());
    assert!(preferences::check_owner(dir, None, "org.omnira.signed").is_err());
    drop(flight);
    let mut unpinned = policy;
    unpinned.public_key = None;
    unpinned.mirror_url = None;
    preferences::configure(dir, ROOT, unpinned, true).expect("explicit unpin");
    assert!(preferences::check_owner(dir, None, "org.omnira.signed").is_ok());
}
