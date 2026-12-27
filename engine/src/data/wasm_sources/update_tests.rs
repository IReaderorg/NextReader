//! Interleave real registry mutations during an in-memory repository transfer.
//! The existing compiled guest is never allowed to contact a service here.
use super::{browser_tests::fixture, *};

const ID: &str = "test.fixture.novel";
const ORIGIN: &str = "https://fixture.example.test";
const REPOSITORY: &str = "https://repository.example.test/index.json";

fn transfer(dir: &str, legacy: bool, during: impl FnOnce()) -> Result<WasmInstalledSource, String> {
    let mut guest = fixture();
    guest.extend_from_slice(&[0, 1, 0]); // empty custom section, same guest and version
    let digest = sha256_hex(&guest);
    let review = if legacy {
        WasmVerification::Digest(&digest)
    } else {
        WasmVerification::Repository {
            source_id: ID,
            sha256: &digest,
            version: 1,
            abi: 1,
            nsfw: false,
            lang: "en",
        }
    };
    install_repository_module(
        dir,
        ("https://repository.example.test/module.wasm", None),
        review,
        vec![ORIGIN.into()],
        vec![],
        Some(REPOSITORY.into()),
        |_, limit| {
            assert!(guest.len() <= limit);
            during();
            Ok(guest)
        },
    )
}

#[test]
fn removing_a_source_or_its_repository_wins_over_the_pending_transfer() {
    for legacy in [false, true] {
        let root = tempfile::tempdir().expect("profile");
        let dir = root.path().to_str().expect("path");
        add_repository(dir, REPOSITORY).expect("save repo");
        install_from_bytes(dir, &fixture(), vec![ORIGIN.into()], vec![]).expect("install");
        let original = list_sources(dir).expect("installed");
        let late = transfer(dir, legacy, || {
            remove_repository(dir, REPOSITORY).expect("remove repo");
        });
        assert_eq!(late.expect_err("withdrawn repo"), "source.conflict");
        assert_eq!(list_sources(dir).expect("source"), original);
        assert!(list_repositories(dir).expect("repos").is_empty());
        add_repository(dir, REPOSITORY).expect("save again");
        let late = transfer(dir, legacy, || {
            uninstall_source(dir, ID).expect("uninstall")
        });
        assert_eq!(late.expect_err("withdrawn source"), "source.conflict");
        assert!(list_sources(dir).expect("removed").is_empty());
    }
}

#[test]
fn the_same_guest_reinstalled_after_removal_is_a_new_approval() {
    let root = tempfile::tempdir().expect("profile");
    let dir = root.path().to_str().expect("path");
    add_repository(dir, REPOSITORY).expect("save repo");
    let install =
        || install_from_bytes(dir, &fixture(), vec![ORIGIN.into()], vec![]).expect("install");
    let old = install();
    let installed = SourceInstaller::new(dir)
        .list_sources()
        .expect("active")
        .remove(0);
    std::fs::OpenOptions::new()
        .write(true)
        .open(root.path().join("wasm").join(&installed.wasm_filename))
        .expect("binary")
        .set_modified(std::time::UNIX_EPOCH + Duration::from_secs(1_700_000_000))
        .expect("distinct previous revision");
    let transfer = transfer(dir, false, || {
        uninstall_source(dir, ID).expect("remove original");
        assert_eq!(install(), old);
    });
    assert_eq!(transfer.expect_err("replaced approval"), "source.conflict");
    assert_eq!(list_sources(dir).expect("current"), vec![old]);
}

#[test]
fn changed_grants_and_disable_win_over_a_pending_update_but_a_fresh_retry_can_commit() {
    let root = tempfile::tempdir().expect("profile");
    let dir = root.path().to_str().expect("path");
    add_repository(dir, REPOSITORY).expect("save repo");
    let original =
        install_from_bytes(dir, &fixture(), vec![ORIGIN.into()], vec![]).expect("install");
    let changed = transfer(dir, false, || {
        install_from_bytes(
            dir,
            &fixture(),
            vec![ORIGIN.into()],
            vec!["https://images.example.test".into()],
        )
        .expect("change cover approval without changing module");
    });
    assert_eq!(changed.expect_err("new grants"), "source.conflict");
    let active = list_sources(dir).expect("installed").remove(0);
    assert_eq!(active.sha256, original.sha256);
    assert_eq!(active.cover_origins, ["https://images.example.test"]);
    let disabled = transfer(dir, false, || {
        set_source_enabled(dir, ID, false).expect("disable");
    });
    assert_eq!(
        disabled.expect_err("disabled while pending"),
        "source.conflict"
    );
    let disabled = list_sources(dir).expect("disabled").remove(0);
    assert!(!disabled.enabled);
    assert_eq!(disabled.sha256, original.sha256);
    assert_eq!(disabled.cover_origins, active.cover_origins);
    let saved = transfer(dir, false, || {}).expect("new review");
    assert!(!saved.enabled);
    assert!(saved.cover_origins.is_empty());
    assert_ne!(saved.sha256, original.sha256);
    assert_eq!(list_sources(dir).expect("retry committed"), vec![saved]);
}
