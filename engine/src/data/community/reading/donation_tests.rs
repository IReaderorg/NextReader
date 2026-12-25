use super::*;
use crate::domain::sync_config::SyncProject::{Analytics, Single};

#[test]
fn donor_rank_and_badges_are_private_to_the_requested_account() {
    let lib = signed();
    assert_eq!(
        own_donation(&lib.db, "other").expect_err("reject invalid request to read donation rank"),
        STALE
    );
    let totals = value!([{
        "user_id":USER, "username":"Reader", "total_donation_amount":"25.00",
        "badge_count":"1", "highest_badge_rarity":"epic", "rank":14,
    }]);
    let badges = value!([
        {"badge_id":"donor_gold","badge_name":"Gold","badge_icon":"🏅",
         "badge_rarity":"epic","badge_price":"25.00","earned_at":"2026-01-02 03:04:05.67+00"},
        {"badge_id":"other","user_id":"someone-else","badge_name":"Wrong account","badge_price":3},
        {"badge_id":"bad","badge_name":"Bad price","badge_price":"NaN"},
        {"badge_id":"duplicate","badge_name":"Negative","badge_price":-1},
        {"badge_id":"donor_gold","badge_name":"Repeated","badge_price":25}
    ]);
    let replies = vec![json(&totals.to_string()), json(&badges.to_string())];
    let (result, requests) = provider(AUTH, replies, || own_donation(&lib.db, USER));
    let donor = result.expect("personal query").expect("account");
    assert!(donor.is_current_user);
    assert_eq!(donor.rank, 14);
    assert_eq!(donor.total_donation_amount, 25.0);
    assert_eq!(donor.badge_count, 1);
    let items = donor.badges.expect("badge lookup");
    assert_eq!(items.len(), 1);
    assert_eq!(items[0].badge_name, "Gold");
    assert_eq!(items[0].badge_icon, "🏅");
    assert_eq!(items[0].price, 25.0);
    assert_eq!(items[0].earned_at, "2026-01-02 03:04:05.67+00");
    for (request, method) in requests
        .iter()
        .zip(["get_user_donation_rank", "get_user_donation_badges"])
    {
        assert!(
            request
                .line
                .starts_with(&format!("POST /rest/v1/rpc/{method} "))
        );
        assert_eq!(body(request), value!({"p_user_id":USER}));
        bearer(request, SESSION);
    }
}

#[test]
fn donor_lookup_cannot_send_a_user_id_to_another_project() {
    let lib = library(&[
        (Single, AUTH, PUBLIC_KEY),
        (Analytics, OTHER, "other-project"),
    ]);
    save(&lib.db, Some(&session(AUTH, 0)));
    assert_eq!(
        own_donation(&lib.db, USER).expect_err("reject invalid request to read donation rank"),
        ORIGIN
    );
}

#[test]
fn legacy_donor_ranking_needs_an_unambiguous_match_and_badges_are_optional() {
    let lib = signed();
    let donor = value!([{"user_id":USER,"total_donation_amount":3.5,"badge_count":1}]);
    for (rows, expected) in [
        (value!([{"user_id":"a"},{"user_id":USER}]), 2),
        (value!([{"user_id":"a"}]), 0),
        (value!([{"user_id":USER},{"user_id":USER}]), 0),
        (value!([{},{"user_id":USER}]), 0),
    ] {
        let replies = vec![
            json(&donor.to_string()),
            reply(404),
            json(&rows.to_string()),
        ];
        let (result, requests) = provider(AUTH, replies, || own_donation(&lib.db, USER));
        let ranking = result.expect("optional badge RPC").expect("donor ranking");
        assert_eq!(ranking.rank, expected);
        assert!(ranking.badges.is_none());
        assert_eq!(body(&requests[2]), value!({"p_limit":1000,"p_offset":0}));
        assert!(requests[2].line.contains("/rpc/get_donation_leaderboard"));
    }
    let mut donors: Vec<_> = (0..1000)
        .map(|id| value!({"user_id":id.to_string()}))
        .collect();
    donors.push(value!({"user_id":USER}));
    let replies = vec![
        json(&donor.to_string()),
        json("[]"),
        json(&Value::Array(donors).to_string()),
    ];
    let (result, _) = provider(AUTH, replies, || own_donation(&lib.db, USER));
    let ranking = result
        .expect("load donor data")
        .expect("donor rank present");
    assert_eq!(ranking.rank, 0);
    assert!(ranking.badges.expect("get donor badges").is_empty());
}

#[test]
fn donor_identity_and_amount_must_be_valid_before_detail_fetches() {
    let lib = signed();
    let replies = vec![
        json("[]"),
        json(r#"[{"user_id":"other","total_donation_amount":5}]"#),
        json(&value!([{"user_id":USER,"total_donation_amount":-9}]).to_string()),
        json(&value!([{"user_id":USER,"total_donation_amount":"Infinity"}]).to_string()),
    ];
    provider(AUTH, replies, || {
        assert!(
            own_donation(&lib.db, USER)
                .expect("read donation rank")
                .is_none()
        );
        for _ in 0..3 {
            assert_eq!(
                own_donation(&lib.db, USER)
                    .expect_err("reject invalid request to read donation rank"),
                INVALID
            );
        }
    });
}

#[test]
fn public_donor_refresh_fetches_only_one_page_without_badge_calls() {
    let lib = signed();
    let rows = value!([
        {"user_id":USER,"total_donation_amount":"3.5","rank":325,"badge_count":1,
         "badges":[{"badge_id":"not-public"}],"avatar_url":"https://127.0.0.1/x"},
        {"user_id":"malformed","total_donation_amount":"NaN"},
    ]);
    let (result, requests) = provider(AUTH, vec![json(&rows.to_string())], || {
        donation_leaderboard(&lib.db, 20, 200)
    });
    let page = result.expect("load donor data");
    assert_eq!(page.len(), 1);
    assert!(page[0].is_current_user && page[0].badges.is_none());
    assert_eq!(page[0].rank, 325);
    assert_eq!(page[0].total_donation_amount, 3.5);
    assert!(page[0].avatar_url.is_empty());
    assert_eq!(body(&requests[0]), value!({"p_limit":20,"p_offset":200}));
}
