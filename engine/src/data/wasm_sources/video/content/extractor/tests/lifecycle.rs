//! Exercise the installed registry and real resolution cache with import-free guests.
use super::super::super::fixture_module;
use super::{
    BOOK, CATALOG, END, LINK, MEDIA, OFFLINE, ONLINE, RELAY, VideoResolutionRequest,
    WasmSourceSelection, catalog, film, fixture_installer, offline_profile, rollback_candidate,
    rollback_source, route, server, set_source_enabled, uninstall_source, video,
};
use crate::data::wasm_sources::{
    WasmInstalledSource, host, install_repository_module, map_installed, resolution::Grant,
    source_write_guard,
};
use omnira_source_host::{
    dependencies::Requirement,
    repository::{RepoSourceEntry, ReviewedModule, SourceInstaller, WasmVerification},
    runtime::sha256_hex,
};

const REPO: &str = "https://repository.example.test/index.json";
const BY_HOST: &str = "extract/host/relay.example.test/input";
const MIXED: &[&str] = &[
    "source.content",
    "source.extractor",
    "host.extractor_routing",
];

#[test]
fn revoking_only_the_first_relay_invalidates_a_warm_terminal_choice() {
    let (root, _reset) = offline_profile();
    let dir = root.path().to_str().expect("profile");
    let owner = catalog(dir, BY_HOST);
    let install = fixture_installer(dir, 1);
    let forward = |key| {
        let mut tracks = route(key);
        tracks[0]["download"] = true.into();
        tracks
    };
    let relay = install(
        RELAY,
        LINK,
        "input",
        OFFLINE,
        forward("extract/test.middle/step"),
    );
    install(
        "test.middle",
        "https://middle.example.test",
        "step",
        OFFLINE,
        forward("extract/test.player/output"),
    );
    let end = install(END, MEDIA, "output", ONLINE, film("same"));
    let terminal = Grant::authority(dir, &WasmSourceSelection::from(&end)).expect("terminal");
    let id = server(dir, &owner);
    let review = || {
        let plan = video::resolver::review(dir, &owner, BOOK, &id)
            .expect("review")
            .expect("online terminal");
        assert_eq!(plan.source_id, END);
        assert_eq!(plan.origins, [MEDIA]);
        plan.token
    };
    let fetch = |token, operation: &str| {
        video::resolver::fetch(
            dir,
            &owner,
            VideoResolutionRequest {
                book_url: BOOK.into(),
                choice_id: id.clone(),
                page: 0,
                token,
                operation_id: operation.into(),
            },
            true,
        )
    };
    let select = |key: &str| video::select(dir, &owner, BOOK, key);
    let token = review();
    let old = fetch(token.clone(), "relay.first")
        .expect("approved")
        .choices
        .remove(0);
    let ticket = select(&old.id).expect("warm terminal choice");
    assert!(ticket.uses_source(dir, Some(RELAY)));
    assert!(ticket.offline_identity(dir).is_ok());

    // Stop between the durable revocation and the usual profile-wide eviction.
    // Neither a registry rewrite nor a cache flush may mask missing ancestry.
    {
        let _guard = source_write_guard();
        SourceInstaller::new(dir)
            .clear_session(RELAY, &relay.sha256)
            .expect("withdraw relay");
    }
    assert_eq!(server(dir, &owner), id);
    terminal.current().expect("terminal unchanged");
    assert!(!ticket.still_allowed());
    assert!(ticket.offline_identity(dir).is_err());
    assert!(matches!(select(&old.id), Err(code) if code == video::EXPIRED));
    let fresh = review();
    assert_ne!(token, fresh);
    assert!(matches!(fetch(token, "relay.stale"), Err(code) if code == video::STALE));
    let new = fetch(fresh, "relay.fresh")
        .expect("new consent")
        .choices
        .remove(0);
    assert_ne!(old.id, new.id);
    assert!(matches!(select(&old.id), Err(code) if code == video::STALE));
    let active = select(&new.id).expect("same terminal after review");
    assert_eq!(active.choice.url, ticket.choice.url);
    assert_eq!(active.progress_key(), ticket.progress_key());
    assert!(active.offline_identity(dir).is_ok());
}

fn install_relay(dir: &str, version: u32, roles: &[&str]) -> Result<WasmInstalledSource, String> {
    let bytes = fixture_module(version, &[])(
        RELAY,
        LINK,
        "input",
        roles,
        route("extract/test.player/output"),
    );
    install_repository_module(
        dir,
        ("https://repository.example.test/relay.wasm", None),
        WasmVerification::Repository {
            source_id: RELAY,
            sha256: &sha256_hex(&bytes),
            version,
            abi: 1,
            nsfw: false,
            lang: "en",
        },
        vec![LINK.into()],
        vec![],
        Some(REPO.into()),
        |_, limit| {
            assert!(bytes.len() <= limit);
            Ok(bytes)
        },
    )
}

fn dependent_catalog(dir: &str) -> WasmSourceSelection {
    let installer = SourceInstaller::new(dir);
    let _guard = source_write_guard();
    let reused = installer
        .list_sources()
        .expect("installed")
        .into_iter()
        .find(|row| row.id == RELAY)
        .expect("previously reviewed relay");
    let requirements = [Requirement {
        id: RELAY.into(),
        min_version: 1,
        max_version: Some(2),
        sha256: None,
    }];
    let bytes = fixture_module(1, &requirements)(
        "test.catalog",
        CATALOG,
        "title",
        &[
            "source.content",
            "source.metadata",
            "host.extractor_routing",
        ],
        route(BY_HOST),
    );
    let entry = RepoSourceEntry {
        id: "test.catalog".into(),
        name: "Fixture".into(),
        lang: "en".into(),
        version: 1,
        abi: 1,
        nsfw: false,
        origins: vec![CATALOG.into()],
        cover_origins: vec![],
        wasm_url: "https://repository.example.test/catalog.wasm".into(),
        sha256: sha256_hex(&bytes),
        icon_url: None,
        description: String::new(),
    };
    let module = ReviewedModule {
        entry: &entry,
        requirements: &requirements,
        bytes: &bytes,
    };
    let row = installer
        .install_reviewed_set(host(), REPO, &[module], &[reused])
        .expect("reviewed existing dependency")
        .remove(0);
    WasmSourceSelection::from(&map_installed(row))
}

#[test]
fn independently_updated_relay_cannot_orphan_or_redirect_its_dependent() {
    let (root, _reset) = offline_profile();
    let dir = root.path().to_str().expect("profile");
    let first = install_relay(dir, 1, MIXED).expect("standalone relay");
    let install = fixture_installer(dir, 1);
    install(END, MEDIA, "output", OFFLINE, film("same"));
    install(
        "test.other",
        LINK,
        "input",
        OFFLINE,
        route("extract/test.player/output"),
    );
    let owner = dependent_catalog(dir);
    let select = |id: &str| video::select(dir, &owner, BOOK, id);
    let active = || select(&server(dir, &owner)).expect("required relay");
    let original = active();
    assert!(original.uses_source(dir, Some(RELAY)));
    assert!(!original.uses_source(dir, Some("test.other")));
    let conflict = "source.dependency_conflict";
    assert_eq!(
        uninstall_source(dir, RELAY).expect_err("required"),
        conflict
    );
    assert_eq!(
        set_source_enabled(dir, RELAY, false).expect_err("required"),
        conflict
    );
    assert!(original.still_allowed());

    let second = install_relay(dir, 2, MIXED).expect("compatible independent update");
    assert!(!original.still_allowed());
    assert!(select(&original.quality().id).is_err());
    let updated = active();
    assert_eq!(original.progress_key(), updated.progress_key());
    assert!(
        install_relay(dir, 1, MIXED)
            .expect_err("downgrade")
            .contains("refusing downgrade")
    );
    assert_eq!(
        install_relay(dir, 3, MIXED).expect_err("above ceiling"),
        conflict
    );
    assert!(updated.still_allowed());
    let current = WasmSourceSelection::from(&second);
    let prior = rollback_candidate(dir, &current)
        .expect("review")
        .expect("retained");
    assert_eq!(prior, first);
    assert_eq!(
        rollback_source(dir, &current, prior, true).expect("rollback"),
        first
    );
    assert!(!updated.still_allowed());
    assert!(select(&updated.quality().id).is_err());
    let restored = active();
    assert_eq!(restored.choice.url, original.choice.url);

    set_source_enabled(dir, &owner.source_id, false).expect("pause dependent");
    set_source_enabled(dir, RELAY, false).expect("pause relay");
    assert_eq!(
        set_source_enabled(dir, &owner.source_id, true).expect_err("relay disabled"),
        conflict
    );
    set_source_enabled(dir, RELAY, true).expect("reactivate relay");
    set_source_enabled(dir, &owner.source_id, true).expect("revalidate dependency");
    let enabled = active();
    let selected_server = server(dir, &owner);
    assert!(enabled.uses_source(dir, Some(RELAY)));
    // Same approved host, ID and version as the former v2. The new bytes
    // no longer advertise extraction. Never substitute the unrelated service.
    let replacement = install_relay(dir, 2, &["source.content"]).expect("catalog only");
    assert_ne!(replacement.sha256, second.sha256);
    assert!(!enabled.still_allowed());
    assert!(
        video::catalog(dir, &owner, BOOK)
            .expect("catalog")
            .is_empty()
    );
    assert!(matches!(select(&selected_server), Err(code) if code == "source.unavailable"));
    assert_eq!(
        rollback_source(dir, &current, first.clone(), true).expect_err("stale review"),
        "source.conflict"
    );
    let current = WasmSourceSelection::from(&replacement);
    let reviewed = rollback_candidate(dir, &current)
        .expect("review")
        .expect("retained");
    assert_eq!(reviewed, first);
    rollback_source(dir, &current, reviewed, true).expect("restore mixed role");
    assert!(active().uses_source(dir, Some(RELAY)));
}
