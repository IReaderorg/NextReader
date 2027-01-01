use super::*;
use crate::dependencies::Requirement;
use crate::repository::SourceFeatures;

const HOST: &str = "https://watch.example.test";
const OWNER: &str = "catalog.test";

fn add(registry: &mut RegistryFile, id: &str, dedicated: bool) {
    let row = InstalledWasmSource {
        id: id.into(),
        name: "Synthetic fixture".into(),
        lang: "en".into(),
        version: 2,
        abi: ABI_VERSION,
        nsfw: false,
        enabled: true,
        sha256: "b".repeat(64),
        approved_origins: vec![HOST.into()],
        cover_origins: Vec::new(),
        repository_url: Some("https://repo.example.test".into()),
        wasm_filename: format!("{id}-bbbbbbbbbbbb.wasm"),
        description: String::new(),
    };
    registry.remember(
        &row,
        SourceFeatures {
            content: true,
            extractor: id != OWNER,
            extractor_only: dedicated,
            ..SourceFeatures::default()
        },
    );
    registry.sources.push(row);
}

fn selected(registry: &RegistryFile) -> Result<&str, String> {
    let (target, _) =
        crate::dependencies::extractor_reference("extract/host/watch.example.test/video_3")?;
    registry
        .extractor(OWNER, &target)
        .map(|row| row.id.as_str())
}

#[test]
fn ambiguous_sites_can_still_offer_independent_explicit_installations() {
    let mut registry = RegistryFile::default();
    add(&mut registry, OWNER, false);
    add(&mut registry, "service.a", true);
    add(&mut registry, "service.b", true);
    add(&mut registry, "service.off", true);
    add(&mut registry, "service.old", true);
    registry.sources[3].enabled = false;
    registry.sources[4].sha256 = "c".repeat(64);
    let directory = registry.into_directory(OWNER).expect("extractor directory");
    let site = ExtractorTarget::Origin(HOST.into());
    assert!(directory.find(&site).is_none());
    assert_eq!(
        directory
            .candidates(&site)
            .iter()
            .map(|s| s.id.as_str())
            .collect::<Vec<_>>(),
        ["service.a", "service.b"]
    );
    for id in ["service.a", "service.b"] {
        assert_eq!(
            directory
                .find(&ExtractorTarget::Id(id))
                .expect("installed extractor")
                .id,
            id
        );
    }
    for id in [OWNER, "service.off", "service.old", "service.absent"] {
        assert!(directory.find(&ExtractorTarget::Id(id)).is_none());
    }
}

#[test]
fn offered_origins_match_dispatch_after_install_disable_and_revoke() {
    let mut registry = RegistryFile::default();
    add(&mut registry, OWNER, false);
    assert!(
        registry
            .extractor_origins(OWNER)
            .expect("applicable grants")
            .is_empty()
    );
    add(&mut registry, "service.a", true);
    assert!(
        registry
            .extractor_origins(OWNER)
            .expect("applicable grants")
            .contains(HOST)
    );
    add(&mut registry, "service.b", true);
    assert!(
        registry
            .extractor_origins(OWNER)
            .expect("applicable grants")
            .is_empty()
    );
    registry.sources[2].enabled = false;
    assert!(
        registry
            .extractor_origins(OWNER)
            .expect("applicable grants")
            .contains(HOST)
    );
    registry.sources[1].approved_origins.clear();
    registry.sources[1].cover_origins.push(HOST.into());
    assert!(
        registry
            .extractor_origins(OWNER)
            .expect("applicable grants")
            .is_empty()
    );
    registry.sources[0].enabled = false;
    assert!(registry.extractor_origins(OWNER).is_err());
}

#[test]
fn host_registration_uses_current_grants_and_rejects_ambiguous_matches() {
    let mut registry = RegistryFile::default();
    add(&mut registry, OWNER, false);
    add(&mut registry, "mixed.a", false);
    add(&mut registry, "service.a", true);
    add(&mut registry, "service.b", true);
    assert_eq!(
        selected(&registry).err().as_deref(),
        Some("source.conflict")
    );
    registry.sources[3].enabled = false;
    assert_eq!(
        selected(&registry).expect("one dedicated service"),
        "service.a"
    );
    registry.sources.reverse();
    assert_eq!(
        selected(&registry).expect("stable after reorder"),
        "service.a"
    );
    registry.sources[1].approved_origins = vec!["https://evilwatch.example.test".into()];
    registry.sources[1].cover_origins = vec![HOST.into()];
    assert_eq!(
        selected(&registry).expect("no suffix or cover grants"),
        "mixed.a"
    );
    registry.sources[2].nsfw = true;
    assert!(selected(&registry).is_err());
    registry.sources[2].nsfw = false;
    registry
        .profiles
        .get_mut("mixed.a")
        .expect("profile")
        .digest = "f".repeat(64);
    assert!(selected(&registry).is_err());
}

#[test]
fn a_reviewed_dependency_beats_unrelated_registrations_and_cannot_be_substituted() {
    let mut registry = RegistryFile::default();
    add(&mut registry, OWNER, false);
    add(&mut registry, "service.b", true);
    add(&mut registry, "service.a", true);
    let pin = Requirement {
        id: "service.b".into(),
        min_version: 2,
        max_version: Some(3),
        sha256: Some("b".repeat(64)),
    };
    registry.set_requirements(OWNER, vec![pin]);
    assert_eq!(selected(&registry).expect("pinned dependency"), "service.b");
    registry.sources[1].approved_origins.clear();
    assert!(selected(&registry).is_err());
    registry.sources[1].approved_origins.push(HOST.into());
    registry.sources[1].version = 3;
    registry.sources[1].sha256 = "c".repeat(64);
    assert!(selected(&registry).is_err());
    registry.sources[1].sha256 = "b".repeat(64);
    registry.sources[1].version = 4;
    assert!(selected(&registry).is_err());
    registry.sources[1].version = 2;
    registry.sources[1].enabled = false;
    assert!(selected(&registry).is_err());
    registry.sources[1].enabled = true;
    registry.sources[1].repository_url = Some("https://other.example.test".into());
    assert!(selected(&registry).is_err());
    registry.sources.remove(1);
    assert!(selected(&registry).is_err());
}

#[test]
fn explicit_identity_does_not_fall_back_to_the_service_on_the_same_host() {
    let mut registry = RegistryFile::default();
    add(&mut registry, OWNER, false);
    add(&mut registry, "service.a", true);
    add(&mut registry, "service.b", true);
    let id = ExtractorTarget::Id("service.b");
    assert_eq!(
        registry.extractor(OWNER, &id).expect("exact identity").id,
        "service.b"
    );
    registry.sources[2].enabled = false;
    assert!(registry.extractor(OWNER, &id).is_err());
    for other in ["service.B", OWNER, "missing"] {
        assert!(
            registry
                .extractor(OWNER, &ExtractorTarget::Id(other))
                .is_err()
        );
    }
}

#[test]
fn same_repo_and_higher_version_resolve_extractor_ties() {
    let mut registry = RegistryFile::default();
    add(&mut registry, OWNER, false);
    add(&mut registry, "service.foreign", true);
    add(&mut registry, "service.local", true);
    registry.sources[1].repository_url = Some("https://other-repo.example.test".into());
    // Same-repo extractor beats foreign-repo extractor on the same host.
    assert_eq!(
        selected(&registry).expect("same repo wins"),
        "service.local"
    );

    // When both are from the same repo, higher version wins.
    registry.sources[1].repository_url = Some("https://repo.example.test".into());
    registry.sources[1].version = 5;
    assert_eq!(
        selected(&registry).expect("newer version wins"),
        "service.foreign"
    );
}
