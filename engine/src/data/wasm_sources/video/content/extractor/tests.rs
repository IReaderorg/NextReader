use super::super::{fixture_installer, offline_profile};
use super::{Budget, DENIED, LIMIT, Lookup, jobs};
use crate::data::wasm_sources::{
    WasmSourceSelection, clear_session, rollback_candidate, rollback_source, set_source_enabled,
    uninstall_source, video,
};
use crate::domain::video::VideoResolutionRequest;
use serde_json::{Value, json};
use std::{
    sync::Arc,
    time::{Duration, Instant},
};

mod lifecycle;

const CATALOG: &str = "https://catalog.example.test";
const BOOK: &str = "https://catalog.example.test/title";
const LINK: &str = "https://relay.example.test";
const MEDIA: &str = "https://media.example.test";
const RELAY: &str = "test.relay";
const END: &str = "test.player";
const OFFLINE: &[&str] = &[
    "source.content",
    "source.extractor",
    "source.extractor_only",
    "host.extractor_routing",
];
const ONLINE: &[&str] = &[
    "source.content",
    "source.extractor",
    "source.extractor_only",
    "host.extractor_routing",
    "source.resolve",
];

fn route(handle: &str) -> Value {
    json!([{"key":"forward","kind":"video","label":"Selected","deferred_key":handle,
        "seekable":true,"cast":false,"download":false}])
}

fn film(path: &str) -> Value {
    json!([{"key":"hd","kind":"video","label":"HD","url":format!("{MEDIA}/{path}.mp4"),
        "seekable":true,"cast":true,"download":true}])
}

fn catalog(dir: &str, handle: &str) -> WasmSourceSelection {
    let row = fixture_installer(dir, 1)(
        "test.catalog",
        CATALOG,
        "title",
        &[
            "source.content",
            "source.metadata",
            "host.extractor_routing",
        ],
        json!([{"key":"source","kind":"video","label":"Watch","deferred_key":handle,
            "seekable":true,"cast":true,"download":true}]),
    );
    WasmSourceSelection::from(&row)
}

fn server(dir: &str, catalog: &WasmSourceSelection) -> String {
    video::catalog(dir, catalog, BOOK).expect("public catalog")[0].choices[0]
        .id
        .clone()
}

#[test]
fn host_dispatch_and_forwarding_require_opt_in_but_direct_ids_are_unchanged() {
    let (root, _reset) = offline_profile();
    let dir = root.path().to_str().expect("profile");
    let install = fixture_installer(dir, 1);
    let old = &["source.content", "source.metadata"];
    let host_only = install(
        "test.legacy",
        CATALOG,
        "title",
        old,
        route("extract/host/media.example.test/output"),
    );
    let old_selection = WasmSourceSelection::from(&host_only);
    install(END, MEDIA, "output", OFFLINE, film("direct"));
    assert!(matches!(
        video::catalog(dir, &old_selection, BOOK),
        Err(code) if code == "source.invalid_response"
    ));
    let owner = catalog(dir, "extract/test.relay/input");
    install(
        RELAY,
        LINK,
        "input",
        &[
            "source.content",
            "source.extractor",
            "source.extractor_only",
        ],
        route("extract/test.player/output"),
    );
    let id = server(dir, &owner);
    assert!(matches!(
        video::options(dir, &owner, BOOK, &id, 0),
        Err(code) if code == "source.invalid_response"
    ));
    let direct = install(
        "test.direct",
        CATALOG,
        "title",
        old,
        route("extract/test.player/output"),
    );
    let selected = WasmSourceSelection::from(&direct);
    let id = server(dir, &selected);
    assert_eq!(
        video::options(dir, &selected, BOOK, &id, 0)
            .expect("legacy ID")
            .choices
            .len(),
        1
    );
}

#[test]
fn host_routing_keeps_all_grants_and_intersects_rights_through_upgrades() {
    let (root, _reset) = offline_profile();
    let dir = root.path().to_str().expect("profile");
    let install = fixture_installer(dir, 1);
    let owner = catalog(dir, "extract/host/relay.example.test/input");
    let relay = install(
        RELAY,
        LINK,
        "input",
        OFFLINE,
        route("extract/test.player/output"),
    );
    let end = install(END, MEDIA, "output", OFFLINE, film("first"));
    let listings = video::catalog(dir, &owner, BOOK).expect("host selector");
    assert_eq!(listings[0].choices[0].host, "relay.example.test");
    // Keep the original selection across changes. An unavailable resolver
    // disappears from discovery, but an open picker can still hold its ID.
    let selected_server = &listings[0].choices[0].id;
    let options = || video::options(dir, &owner, BOOK, selected_server, 0);
    let selected = |id: &str| video::select(dir, &owner, BOOK, id);
    let first = options()
        .expect("two independent installations")
        .choices
        .remove(0);
    assert!(first.seekable && !first.cast_allowed && !first.download_allowed);
    let ticket = selected(&first.id).expect("ordered handoff");
    assert_eq!(ticket.choice.url, format!("{MEDIA}/first.mp4"));
    assert!(ticket.uses_source(dir, Some(RELAY)) && ticket.uses_source(dir, Some(END)));
    assert!(ticket.offline_identity(dir).is_err());
    clear_session(dir, RELAY, &relay.sha256).expect("revoke intermediate grant");
    assert!(!ticket.still_allowed());
    assert!(selected(&first.id).is_err());
    let current = options().expect("new route").choices.remove(0);
    assert_ne!(current.id, first.id);
    let updated = fixture_installer(dir, 2)(END, MEDIA, "output", OFFLINE, film("second"));
    assert!(selected(&current.id).is_err());
    let changed = options().expect("new version").choices.remove(0);
    assert_eq!(
        selected(&changed.id).expect("update").choice.url,
        format!("{MEDIA}/second.mp4")
    );
    let expected = WasmSourceSelection::from(&updated);
    let previous = rollback_candidate(dir, &expected)
        .expect("review")
        .expect("retained");
    assert_eq!(previous.sha256, end.sha256);
    assert!(rollback_source(dir, &expected, previous.clone(), false).is_err());
    rollback_source(dir, &expected, previous, true).expect("reviewed rollback");
    assert!(selected(&changed.id).is_err());
    let restored = options().expect("restored").choices.remove(0);
    assert_eq!(
        selected(&restored.id).expect("restore").choice.url,
        format!("{MEDIA}/first.mp4")
    );
    set_source_enabled(dir, END, false).expect("disable independent service");
    assert!(options().is_err());
    set_source_enabled(dir, END, true).expect("fresh activation");
    assert!(options().is_ok());
    uninstall_source(dir, RELAY).expect("remove independent service");
    assert!(
        video::catalog(dir, &owner, BOOK)
            .expect("catalog")
            .is_empty()
    );
    assert!(options().is_err());
}

#[test]
fn provider_handoff_retains_the_grant_without_inheriting_its_network_scope() {
    let (root, _reset) = offline_profile();
    let dir = root.path().to_str().expect("profile");
    let owner = catalog(dir, "extract/test.player/output");
    fixture_installer(dir, 1)(END, MEDIA, "output", OFFLINE, film("permitted"));
    let catalog_grant = super::Grant::authority(dir, &owner).expect("catalog");
    let provider = super::Grant::authority(dir, &owner).expect("provider approval");
    let step = super::Step::Links {
        wasm: &[],
        handle: "links.v1.builtin.sample.movie.tt1",
        service: Some(provider),
        choices: false,
    }
    .follow(&catalog_grant, "extract/test.player/output", None)
    .expect("handoff");
    let next = step.grant(&catalog_grant);
    assert_eq!(next.policy.approved_origins, [MEDIA]);
    assert!(next.playback_session().is_none());
    assert!(
        next.uses_source(&owner.source_id),
        "revocation must find the provider"
    );
    assert!(next.current().is_ok());
    set_source_enabled(dir, &owner.source_id, false).expect("revoke provider");
    assert!(next.current().is_err(), "lost the original service grant");
}

#[test]
fn a_catalog_choice_cannot_silently_follow_a_replaced_or_disabled_root() {
    let (root, _reset) = offline_profile();
    let dir = root.path().to_str().expect("profile");
    let install = fixture_installer(dir, 1);
    let row = install(
        "test.catalog",
        CATALOG,
        "title",
        &[
            "source.content",
            "source.metadata",
            "host.extractor_routing",
            "host.extractor_choices",
        ],
        json!([
            {"key":"a","kind":"video","label":"Watch","deferred_key":"extract/test.player/output"},
            {"key":"b","kind":"video","label":"Watch","deferred_key":"extract/test.second/output"},
            {"key":"c","kind":"video","label":"Watch","deferred_key":"extract/host/media.example.test/output"}
        ]),
    );
    let owner = WasmSourceSelection::from(&row);
    install(END, MEDIA, "output", OFFLINE, film("one"));
    install("test.second", MEDIA, "output", OFFLINE, film("two"));
    let menu = || {
        video::catalog(dir, &owner, BOOK)
            .expect("catalog")
            .remove(0)
            .choices
    };
    let original = menu();
    assert_eq!(original.len(), 4);
    assert_eq!(original[2].server.as_deref(), Some(END));
    assert_eq!(original[3].server.as_deref(), Some("test.second"));
    let a = &original[0].id;
    let b = &original[1].id;
    assert_ne!(a, b);
    let open = |id: &str| video::options(dir, &owner, BOOK, id, 0);
    assert!(open(a).is_ok());
    assert!(open(b).is_ok());
    assert!(open(&original[2].id).is_ok());
    assert!(open(&original[3].id).is_ok());
    fixture_installer(dir, 2)(END, MEDIA, "output", OFFLINE, film("changed"));
    let updated = menu();
    assert_ne!(updated[0].id, *a);
    assert_eq!(updated[1].id, *b);
    assert!(open(a).is_err());
    set_source_enabled(dir, END, false).expect("disable first");
    let remaining = menu();
    assert!(!remaining.iter().any(|choice| choice.id == updated[0].id));
    assert!(remaining.iter().any(|choice| choice.id == *b));
    assert!(open(b).is_ok());
}

#[test]
fn a_large_catalog_keeps_direct_siblings_and_expands_ties_only_on_selection() {
    let (root, _reset) = offline_profile();
    let dir = root.path().to_str().expect("profile");
    let install = fixture_installer(dir, 1);
    let mut tracks: Vec<_> = (0..64)
        .map(|i| {
            json!({
                "key":format!("s{i}"),"kind":"video","label":"A",
                "deferred_key":"extract/host/media.example.test/output"
            })
        })
        .collect();
    tracks.push(json!({
        "key":"direct","kind":"video","label":"Direct","url":format!("{CATALOG}/local.mp4")
    }));
    let source = install(
        "test.catalog",
        CATALOG,
        "title",
        &[
            "source.content",
            "host.extractor_routing",
            "host.extractor_choices",
        ],
        Value::Array(tracks),
    );
    let owner = WasmSourceSelection::from(&source);
    install(END, MEDIA, "output", OFFLINE, film("one"));
    install("test.second", MEDIA, "output", OFFLINE, film("two"));
    let catalog = video::catalog(dir, &owner, BOOK).expect("catalog");
    let rows = &catalog[0].choices;
    assert_eq!(rows.len(), 65);
    assert!(!rows[64].deferred);
    assert!(video::select(dir, &owner, BOOK, &rows[64].id).is_ok());
    let open = |key: &str| video::options(dir, &owner, BOOK, key, 0);
    assert!(video::select(dir, &owner, BOOK, &rows[0].id).is_err());
    let choices = open(&rows[0].id).expect("installed choices").choices;
    assert_eq!(choices.len(), 2);
    assert!(
        choices
            .iter()
            .all(|v| v.deferred && v.id.starts_with(&rows[0].id))
    );
    assert_ne!(choices[0].id, choices[1].id);
    assert!(open(&choices[0].id).is_ok());
    assert!(open(&choices[1].id).is_ok());
    let forged = format!("{}{}", rows[1].id, &choices[0].id[64..]);
    assert!(open(&forged).is_err());
    set_source_enabled(dir, END, false).expect("revoke first");
    assert!(open(&choices[0].id).is_err());
    assert!(open(&choices[1].id).is_ok());
}

#[test]
fn one_hostname_after_a_lookup_requires_a_specific_installation_when_tied() {
    let (root, _reset) = offline_profile();
    let dir = root.path().to_str().expect("profile");
    let owner = catalog(dir, "extract/test.relay/input");
    let install = fixture_installer(dir, 1);
    let mut roles = OFFLINE.to_vec();
    roles.push("host.extractor_choices");
    install(
        RELAY,
        LINK,
        "input",
        &roles,
        route("extract/host/media.example.test/output"),
    );
    install("test.second", MEDIA, "output", OFFLINE, film("second"));
    install(END, MEDIA, "output", OFFLINE, film("first"));
    let id = server(dir, &owner);
    let choices = video::options(dir, &owner, BOOK, &id, 0)
        .expect("choice")
        .choices;
    assert_eq!(choices.len(), 2);
    assert!(video::select(dir, &owner, BOOK, &id).is_err());
    for (service, path) in [(END, "first"), ("test.second", "second")] {
        let candidate = choices
            .iter()
            .find(|item| item.server.as_deref() == Some(service))
            .expect("installed service");
        let page = video::options(dir, &owner, BOOK, &candidate.id, 0).expect("service");
        let asset = video::select(dir, &owner, BOOK, &page.choices[0].id).expect("rendition");
        assert_eq!(asset.choice.url, format!("{MEDIA}/{path}.mp4"));
    }
    set_source_enabled(dir, END, false).expect("revoke one");
    assert!(video::options(dir, &owner, BOOK, &choices[0].id, 0).is_err());
}

#[test]
fn one_part_keeps_direct_and_independent_online_mirrors_without_sharing_approval() {
    let (root, _reset) = offline_profile();
    let dir = root.path().to_str().expect("profile");
    let install = fixture_installer(dir, 1);
    let owner = catalog(dir, "extract/test.relay/input");
    let other = "https://other.example.test";
    let mut roles = ONLINE.to_vec();
    roles.push("host.extractor_choices");
    install(
        RELAY,
        LINK,
        "input",
        &roles,
        json!([
            {"key":"a","kind":"video","label":"Mirror","deferred_key":"extract/test.player/output"},
            {"key":"b","kind":"video","label":"Mirror","deferred_key":"extract/host/other.example.test/e2"},
            {"key":"sd","kind":"video","label":"SD","url":format!("{LINK}/direct.mp4")}
        ]),
    );
    install(END, MEDIA, "output", ONLINE, film("one"));
    install(
        "test.second",
        other,
        "e2",
        ONLINE,
        json!([
            {"key":"high","kind":"video","label":"HD","url":format!("{other}/two.mp4")}
        ]),
    );
    let id = server(dir, &owner);
    let plan = |id: &str| {
        video::resolver::review(dir, &owner, BOOK, id)
            .expect("plan")
            .expect("review")
    };
    let fetch = |id: &str, token: &str, op: &str| {
        video::resolver::fetch(
            dir,
            &owner,
            VideoResolutionRequest {
                book_url: BOOK.into(),
                choice_id: id.into(),
                page: 0,
                token: token.into(),
                operation_id: op.into(),
            },
            true,
        )
    };
    let parent = plan(&id);
    let options = fetch(&id, &parent.token, "menu.parent")
        .expect("parent")
        .choices;
    assert_eq!(options.len(), 3);
    assert!(video::select(dir, &owner, BOOK, &id).is_err());
    let left = options
        .iter()
        .find(|c| c.host == "media.example.test")
        .expect("first");
    let right = options
        .iter()
        .find(|c| c.host == "other.example.test")
        .expect("second");
    let direct = options.iter().find(|c| !c.deferred).expect("direct");
    assert_ne!(left.id, right.id);
    let left_plan = plan(&left.id);
    let right_plan = plan(&right.id);
    assert_eq!(left_plan.origins, [MEDIA]);
    assert_eq!(right_plan.origins, [other]);
    assert_ne!(left_plan.token, right_plan.token);
    assert!(fetch(&left.id, &right_plan.token, "menu.wrong").is_err());
    let a = fetch(&left.id, &left_plan.token, "menu.left").expect("first");
    let b = fetch(&right.id, &right_plan.token, "menu.right").expect("second");
    let open = |choice: &str| video::select(dir, &owner, BOOK, choice);
    let one = open(&a.choices[0].id).expect("first rendition");
    assert_eq!(one.choice.url, format!("{MEDIA}/one.mp4"));
    assert_eq!(
        open(&b.choices[0].id).expect("second").choice.url,
        format!("{other}/two.mp4")
    );
    set_source_enabled(dir, END, false).expect("one extractor removed");
    assert!(!one.still_allowed());
    assert!(open(&a.choices[0].id).is_err());
    let remaining = fetch(&id, &plan(&id).token, "menu.remaining").expect("siblings");
    assert!(remaining.choices.iter().any(|c| c.id == right.id));
    assert!(remaining.choices.iter().any(|c| c.id == direct.id));
    assert!(!remaining.choices.iter().any(|c| c.id == left.id));
    // One digest per extractor step, plus a final rendition when terminal.
    let max = omnira_source_host::dependencies::MAX_EXTRACTORS;
    assert!(video::selection_path(&"a".repeat(64 * (max + 1)), true));
    assert!(!video::selection_path(&"a".repeat(64 * (max + 1)), false));
    assert!(!video::selection_path(&"a".repeat(64 * (max + 2)), true));
}

#[test]
fn selected_movie_keeps_public_cdn_and_captions_scoped_to_the_ticket() {
    let (root, _reset) = offline_profile();
    let dir = root.path().to_str().expect("profile");
    let owner = catalog(dir, "extract/host/relay.example.test/input");
    let tracks = json!([
        {"key":"main","kind":"video","label":"1080p","url":format!("{MEDIA}/film.mp4"),"seekable":true},
        {"key":"en","kind":"subtitle","label":"English","language":"en","url":"https://cc.example.test/en.vtt"}
    ]);
    fixture_installer(dir, 1)(RELAY, LINK, "input", ONLINE, tracks);
    let id = server(dir, &owner);
    let plan = video::resolver::review(dir, &owner, BOOK, &id)
        .expect("resolver review")
        .expect("review plan");
    assert_eq!(plan.origins, [LINK]);
    let choices = video::resolver::fetch(
        dir,
        &owner,
        VideoResolutionRequest {
            book_url: BOOK.into(),
            choice_id: id,
            page: 0,
            token: plan.token,
            operation_id: "movie.cdn".into(),
        },
        true,
    )
    .expect("public renditions");
    let ticket = video::select(dir, &owner, BOOK, &choices.choices[0].id).expect("playback ticket");
    assert_eq!(ticket.choice.url, format!("{MEDIA}/film.mp4"));
    assert_eq!(ticket.subtitles(), 1);
    assert_eq!(ticket.policy().approved_origins, [MEDIA]);
    for raw in [
        "https://cc.example.test/en.vtt",
        "https://mirror.example.test/film.mp4",
    ] {
        ticket
            .media_origin(&url::Url::parse(raw).expect("public media url"), true)
            .expect("no extra prompt");
    }
    assert!(
        ticket
            .pending_redirect()
            .expect("pending redirect")
            .is_none()
    );
    assert!(
        ticket
            .media_origin(
                &url::Url::parse("https://127.0.0.1/private").expect("private media url"),
                true
            )
            .is_err()
    );
    assert!(!ticket.destination_allowed());
    assert!(ticket.offline_identity(dir).is_err());
    set_source_enabled(dir, RELAY, false).expect("disable relay");
    assert!(!ticket.still_allowed());
}

#[test]
fn a_new_network_identity_requires_its_own_review_before_resolution() {
    let (root, _reset) = offline_profile();
    let dir = root.path().to_str().expect("profile");
    let install = fixture_installer(dir, 1);
    let owner = catalog(dir, "extract/test.relay/input");
    install(
        RELAY,
        LINK,
        "input",
        ONLINE,
        route("extract/host/media.example.test/output"),
    );
    install(END, MEDIA, "output", ONLINE, film("permitted"));
    let id = server(dir, &owner);
    let review = || {
        video::resolver::review(dir, &owner, BOOK, &id)
            .expect("review")
            .expect("online")
    };
    let fetch = |token: String, op: &str, allow: bool| {
        video::resolver::fetch(
            dir,
            &owner,
            VideoResolutionRequest {
                book_url: BOOK.into(),
                choice_id: id.clone(),
                page: 0,
                token,
                operation_id: op.into(),
            },
            allow,
        )
    };
    let first = review();
    assert_eq!(first.source_id, RELAY);
    assert_eq!(first.origins, [LINK]);
    assert!(fetch(first.token.clone(), "fixture.net.denied", false).is_err());
    assert_eq!(review().token, first.token);
    assert!(
        matches!(fetch(first.token.clone(), "fixture.net.a", true), Err(code) if code == DENIED)
    );
    assert!(video::options(dir, &owner, BOOK, &id, 0).is_err());
    let second = review();
    assert_eq!(second.source_id, END);
    assert_eq!(second.origins, [MEDIA]);
    assert_ne!(second.token, first.token);
    assert!(fetch(second.token.clone(), "fixture.net.b.denied", false).is_err());
    let resolved = fetch(second.token.clone(), "fixture.net.b", true).expect("second approval");
    let ticket = video::select(dir, &owner, BOOK, &resolved.choices[0].id).expect("cached choice");
    assert_eq!(ticket.choice.url, format!("{MEDIA}/permitted.mp4"));
    assert!(!ticket.destination_allowed());
    set_source_enabled(dir, RELAY, false).expect("withdraw first approval");
    assert!(!ticket.still_allowed());
    assert!(fetch(second.token, "fixture.net.stale", true).is_err());
}

#[test]
fn loops_changing_asset_keys_and_long_chains_do_not_reach_the_destination() {
    let (root, _reset) = offline_profile();
    let dir = root.path().to_str().expect("profile");
    let install = fixture_installer(dir, 1);
    let owner = catalog(dir, "extract/test.relay/input");
    install(
        RELAY,
        LINK,
        "input",
        OFFLINE,
        route("extract/test.player/output"),
    );
    install(
        END,
        MEDIA,
        "output",
        OFFLINE,
        route("extract/test.relay/different"),
    );
    let resolve = || video::options(dir, &owner, BOOK, &server(dir, &owner), 0);
    assert!(matches!(resolve(), Err(code) if code == "source.permission"));
    fixture_installer(dir, 2)(
        END,
        MEDIA,
        "output",
        OFFLINE,
        route("extract/test.hop2/hop2"),
    );
    // relay → player → hop2 → … → hop(max - 1). Every one of the `max`
    // extractors forwards again, so the chain stops before one more hop.
    let max = omnira_source_host::dependencies::MAX_EXTRACTORS;
    for n in 2..max {
        let next = format!("extract/test.hop{}/hop{}", n + 1, n + 1);
        install(
            &format!("test.hop{n}"),
            MEDIA,
            &format!("hop{n}"),
            OFFLINE,
            route(&next),
        );
    }
    assert!(matches!(resolve(), Err(code) if code == LIMIT));
}

#[test]
fn exhausted_operation_stops_offline_and_online_modules_before_invocation() {
    let (root, _reset) = offline_profile();
    let dir = root.path().to_str().expect("profile");
    let selection = catalog(dir, "extract/test.relay/input");
    let install = fixture_installer(dir, 1);
    install(RELAY, MEDIA, "input", OFFLINE, film("permitted"));
    install(END, MEDIA, "input", ONLINE, film("permitted"));
    // Installation advances the registry generation. Take the selection
    // snapshot only after both fixtures have been installed.
    let owner = super::Grant::authority(dir, &selection).expect("catalog");
    for id in [RELAY, END] {
        let module = super::Extraction::registered(&owner, &format!("extract/{id}/input"))
            .expect("registered extractor");
        let stop = Arc::new(std::sync::atomic::AtomicBool::new(false));
        assert_eq!(
            module
                .video_page(None, stop, Instant::now())
                .err()
                .as_deref(),
            Some("source.timeout")
        );
    }
}

#[test]
fn revocation_and_deadline_apply_to_every_intermediate_step() {
    let (root, _reset) = offline_profile();
    let dir = root.path().to_str().expect("profile");
    let owner = catalog(dir, "extract/test.relay/input");
    let job = jobs::Job::start(dir, &owner, "fixture.revocation").expect("registered");
    let mut lookup = Lookup::Approved {
        token: "a".repeat(64),
        page: 0,
        started: Instant::now(),
        cancelled: Arc::clone(&job.0),
    };
    jobs::using_video_extractor(&job.0, RELAY).expect("first");
    jobs::using_video_extractor(&job.0, END).expect("second");
    if let Lookup::Approved { started, .. } = &mut lookup {
        *started -= Duration::from_secs(13);
    }
    let budget = Budget::new(&lookup);
    assert_eq!(budget.check().err().as_deref(), Some("source.timeout"));
    jobs::cancel_for(dir, Some(RELAY));
    assert_eq!(budget.check().err().as_deref(), Some("source.cancelled"));
}

#[test]
fn expanded_installation_choices_leave_the_direct_rendition_selectable() {
    let (profile, _reset) = offline_profile();
    let dir = profile.path().to_str().expect("profile");
    let owner = catalog(dir, "extract/test.relay/input");
    let install = fixture_installer(dir, 1);
    let mut roles = OFFLINE.to_vec();
    roles.push("host.extractor_choices");
    let mut tracks = (0..16)
        .map(|index| {
            json!({
                "key": format!("branch{index}"), "kind":"video", "label":"Mirror",
                "deferred_key":"extract/host/media.example.test/output"
            })
        })
        .collect::<Vec<_>>();
    tracks.push(json!({
        "key":"direct", "kind":"video", "label":"SD", "url":format!("{LINK}/direct.mp4")
    }));
    install(RELAY, LINK, "input", &roles, Value::Array(tracks));
    for (id, path) in [
        (END, "first"),
        ("test.b", "b"),
        ("test.c", "c"),
        ("test.d", "d"),
    ] {
        install(id, MEDIA, "output", OFFLINE, film(path));
    }
    let root = server(dir, &owner);
    let open = |id: &str| video::options(dir, &owner, BOOK, id, 0);
    let rows = open(&root).expect("complete menu").choices;
    assert_eq!(rows.len(), 65);
    assert_eq!(rows.iter().filter(|row| row.deferred).count(), 64);
    let unique = rows
        .iter()
        .map(|row| &row.id)
        .collect::<std::collections::HashSet<_>>();
    assert_eq!(unique.len(), 65);
    let direct = rows
        .iter()
        .find(|row| !row.deferred)
        .expect("direct sibling");
    let asset = video::select(dir, &owner, BOOK, &direct.id).expect("direct");
    assert_eq!(asset.choice.url, format!("{LINK}/direct.mp4"));
    let child = rows
        .iter()
        .rfind(|row| row.server.as_deref() == Some(END))
        .expect("mirror");
    let rendition = open(&child.id)
        .expect("chosen installation")
        .choices
        .remove(0);
    assert!(rendition.id.starts_with(&child.id));
    let asset = video::select(dir, &owner, BOOK, &rendition.id).expect("child");
    assert_eq!(asset.choice.url, format!("{MEDIA}/first.mp4"));
    set_source_enabled(dir, END, false).expect("disable selected installation");
    assert!(open(&child.id).is_err());
    assert!(video::select(dir, &owner, BOOK, &rendition.id).is_err());
    let fresh = open(&root).expect("remaining mirrors").choices;
    assert_eq!(fresh.len(), 49);
    assert!(fresh.iter().any(|row| !row.deferred && row.id == direct.id));
}

#[test]
fn a_menu_after_a_legacy_handoff_keeps_its_direct_track_but_not_a_return_route() {
    let (profile, _reset) = offline_profile();
    let dir = profile.path().to_str().expect("profile");
    let owner = catalog(dir, "extract/test.relay/input");
    let install = fixture_installer(dir, 1);
    install(
        RELAY,
        LINK,
        "input",
        OFFLINE,
        route("extract/test.player/output"),
    );
    let mut roles = OFFLINE.to_vec();
    roles.push("host.extractor_choices");
    install(
        END,
        MEDIA,
        "output",
        &roles,
        json!([
            {"key":"back","kind":"video","label":"Loop","deferred_key":"extract/test.relay/other"},
            {"key":"missing","kind":"video","label":"Missing","deferred_key":"extract/test.other/a"},
            {"key":"local","kind":"video","label":"Direct","url":format!("{MEDIA}/local.mp4"),
             "cast":true,"download":true}
        ]),
    );
    let root = server(dir, &owner);
    let rows = video::options(dir, &owner, BOOK, &root, 0)
        .expect("direct fallback")
        .choices;
    assert_eq!(rows.len(), 1);
    let only = &rows[0];
    assert!(!only.deferred && !only.cast_allowed && !only.download_allowed);
    assert!(video::select(dir, &owner, BOOK, &root).is_err());
    let asset = video::select(dir, &owner, BOOK, &only.id).expect("explicit rendition");
    assert_eq!(asset.choice.url, format!("{MEDIA}/local.mp4"));
}
