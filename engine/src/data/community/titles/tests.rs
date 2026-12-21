use super::*;

#[test]
fn legacy_spend_rejects_titles_before_account_or_transport_access() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("not-created.db");
    let attempt = crate::data::community::spend(
        db.to_str().unwrap(),
        crate::domain::community::CommunitySpend {
            item_type: "TITLE".into(),
            item_id: "title_bookworm".into(),
            cost: 100,
        },
    );
    assert_eq!(attempt.unwrap_err(),REJECTED);
    assert!(!db.exists());
}

fn row(id: &str, active: bool) -> Value {
    json!({"user_id":"account-a","title_id":id,"title_name":"An earned title",
        "rarity":"RARE","is_active":active})
}

#[test]
fn equipped_title_uses_active_ownership_even_when_the_legacy_column_disagrees() {
    let active = decode("account-a", vec![row("earned_1", true)]).unwrap();
    assert_eq!(
        display_title(Ok(active), Some("title_bookworm")).unwrap(),
        ("earned_1".into(), "An earned title".into()),
    );
    for result in [Ok(vec![]), Err(UNAVAILABLE.into()), Err(INVALID.into())] {
        assert_eq!(display_title(result, Some("title_bookworm")).unwrap(), (String::new(), String::new()));
    }
    assert_eq!(
        display_title(Err(ABSENT.into()), Some("title_night_owl")).unwrap(),
        ("title_night_owl".into(), "Night Owl".into()),
    );
    assert_eq!(display_title(Err(ABSENT.into()), Some("bad/name")).unwrap(), (String::new(), String::new()));
    assert_eq!(display_title(Err(STALE.into()), None).unwrap_err(), STALE);
}

#[test]
fn legacy_rows_are_sorted_before_binding_and_only_the_owner_is_accepted() {
    let a = row("title_bookworm",true);
    let mut b = row("earned_1",false);
    b["is_active"] = Value::Null;
    let first = decode("account-a",vec![a.clone(),b.clone()]).unwrap();
    let second = decode("account-a",vec![b,a.clone()]).unwrap();
    assert_eq!(first,second);
    assert_eq!(first[0].id,"earned_1");
    assert!(!first[0].active);
    assert!(first[1].active);
    assert_eq!(decode("account-b",vec![a]).unwrap_err(),INVALID);
}

#[test]
fn rejects_duplicate_or_ambiguous_titles_and_unsafe_filter_values() {
    let first = row("title_bookworm",true);
    for other in [row("title_bookworm",false),row("title_night_owl",true)] {
        assert_eq!(decode("account-a",vec![first.clone(),other]).unwrap_err(),"community.conflict");
    }
    for id in ["","a,b","*","a&user_id=eq.b","x\n"] {
        assert_eq!(decode("account-a",vec![row(id,false)]).unwrap_err(),INVALID);
    }
    assert_eq!(decode("account-a",vec![first;MAX_TITLES+1]).unwrap_err(),LIMIT);
}

#[test]
fn review_is_bound_to_account_destination_revision_ownership_and_availability() {
    let origin = "https://one.example";
    let owned = decode("account-a",vec![row("title_bookworm",true)]).unwrap();
    let baseline = scope("account-a",origin,7,&owned,true).unwrap();
    assert_eq!(baseline.len(),64);
    let mut inactive = owned.clone();
    inactive[0].active = false;
    for different in [
        scope("account-b",origin,7,&owned,true),
        scope("account-a","https://two.example",7,&owned,true),
        scope("account-a",origin,8,&owned,true),
        scope("account-a",origin,7,&[],true),
        scope("account-a",origin,7,&inactive,true),
        scope("account-a",origin,7,&owned,false),
    ] {
        assert_ne!(different.unwrap(),baseline);
    }
}

#[test]
fn only_signed_v1_probe_and_integer_balances_allow_success() {
    assert!(supported(&json!({"version":1,"user_id":"account-a"}),"account-a"));
    for response in [
        json!({"version":1,"user_id":"account-b"}),
        json!({"version":2,"user_id":"account-a"}),
        json!({"ok":true,"balance":330}),
        Value::Null,
    ] {
        assert!(!supported(&response,"account-a"));
    }
    assert_eq!(balance(&json!({"ok":true,"balance":0})).unwrap(),0);
    for response in [
        json!({"ok":true}),json!({"ok":true,"balance":-1}),
        json!({"ok":true,"balance":3.5}),json!({"balance":20}),
    ] {
        assert_eq!(balance(&response).unwrap_err(),PARTIAL);
    }
    assert_eq!(balance(&json!({"ok":false,"reason":"ALREADY_OWNED"})).unwrap_err(),STALE);
    assert_eq!(balance(&json!({"ok":false,"reason":"INVALID_ITEM"})).unwrap_err(),REJECTED);
    assert_eq!(balance(&json!({"ok":false,"reason":"INSUFFICIENT_STONES"})).unwrap_err(),"community.spend");
}

#[test]
fn only_the_eight_shop_entries_have_prices() {
    for (name,price) in [
        ("bookworm",100),("night_owl",150),("speed_reader",300),
        ("literary_legend",500),("reading_deity",1000),("streak_master",200),
        ("chapter_hunter",50),("genre_explorer",75),
    ] {
        assert_eq!(OwnedTitle::price(&format!("title_{name}")),Some(price));
    }
    assert_eq!(OwnedTitle::price("earned_1"),None);
    assert_eq!(OwnedTitle::price("title_bookworm "),None);
}
