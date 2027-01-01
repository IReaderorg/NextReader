use super::*;
use crate::data::service_fixture::{Reply, provider};
use ring::signature::{Ed25519KeyPair, KeyPair};

const APK: &str = "Omnira-v2.0.0-android-arm64.apk";
const BODY: &[u8] = b"synthetic release bytes";
const ID: &str = "12121212121212121212121212121212";

fn signer() -> Ed25519KeyPair {
    Ed25519KeyPair::from_seed_unchecked(&[17; 32]).expect("synthetic signing key")
}

fn manifest(name: &str) -> Vec<u8> {
    use std::fmt::Write as _;
    let mut hash = String::new();
    for byte in Sha256::digest(BODY) {
        write!(&mut hash, "{byte:02x}").expect("write digest");
    }
    format!("{hash}  {name}\n").into_bytes()
}

#[test]
fn approval_and_exact_newer_release_are_required_before_io() {
    assert_eq!(
        super::super::check("1.0.0", false).expect_err("no approval"),
        "update.consent"
    );
    assert_eq!(
        download(ID, "", "1.0.0", "2.0.0", false).expect_err("no download approval"),
        "update.consent"
    );
    assert_eq!(
        install(ID, "2.0.0", "", false).expect_err("no installation approval"),
        "update.consent"
    );
    for invalid in [
        "1.0.0",
        "0.9.9",
        "2.0.0-beta.2",
        "2.0.0+other",
        "v2.0.0",
        "2.0.0/../foreign",
    ] {
        assert!(newer("1.0.0+3", invalid).is_err(), "{invalid}");
    }
    assert!(newer("1.0.0+3", "2.0.0").is_ok());
    assert!(download("../escape", "", "1.0.0", "2.0.0", true).is_err());
    assert!(install(ID, "2.0.0", "", true).is_err());
}

#[test]
fn an_approved_launch_only_requests_metadata_and_compares_the_installed_version_locally() {
    let release = crate::data::service_fixture::json(
        r#"{"tag_name":"v2.0.0","draft":false,"prerelease":false,"body":"Notes","assets":[{"url":"https://untrusted.invalid/app.apk"}]}"#,
    );
    let (result, received) = provider("https://api.github.com", vec![release], || {
        super::super::check("1.7.4+1234", true)
    });
    let update = result.expect("new stable metadata");
    assert!(update.update_available);
    assert_eq!(update.version, "2.0.0");
    assert_eq!(received.len(), 1);
    assert!(
        received[0]
            .line
            .starts_with("GET /repos/IReaderorg/Omnira/releases/latest ")
    );
    assert!(!received[0].headers.contains_key("authorization"));
    assert!(!received[0].headers.contains_key("cookie"));
    assert!(received[0].bytes.is_empty());
}

#[test]
fn matching_or_newer_installed_versions_report_no_update_available() {
    for installed in ["1.0.3", "v1.0.3", "1.0.3+5", "1.0.3.5", "1.0.4", "2.0.0"] {
        let release = crate::data::service_fixture::json(
            r#"{"tag_name":"v1.0.3","draft":false,"prerelease":false,"body":"Notes"}"#,
        );
        let (result, _) = provider("https://api.github.com", vec![release], || {
            super::super::check(installed, true)
        });
        let check = result.expect("valid release check");
        assert_eq!(check.version, "1.0.3");
        assert!(
            !check.update_available,
            "installed {installed} should not see v1.0.3 as an update"
        );
    }
}

#[test]
fn metadata_never_selects_packages_from_a_different_release_tag() {
    // Installed Flutter versions may contain a build number. Published
    // packages are signed for exactly the lowercase vX.Y.Z tag.
    for tag in ["2.0.0", "V2.0.0", "v2.0.0 ", "v2.0.0+7", "v2.0.0-rc.1"] {
        let reply = crate::data::service_fixture::json(
            &serde_json::json!({
                "tag_name": tag, "draft": false, "prerelease": false
            })
            .to_string(),
        );
        let (result, requests) = provider("https://api.github.com", vec![reply], || {
            super::super::check("1.0.0+3", true)
        });
        assert_eq!(
            result.expect_err("unpublished tag shape"),
            "update.response"
        );
        assert_eq!(requests.len(), 1);
    }
}

#[test]
fn a_signed_checksum_binds_one_exact_target_and_release() {
    let key = signer();
    let signed = manifest(APK);
    let signature = key.sign(&signed);
    let digest = signed_digest(&signed, signature.as_ref(), key.public_key().as_ref(), APK)
        .expect("signed selected artifact");
    assert_eq!(digest, <[u8; 32]>::from(Sha256::digest(BODY)));
    assert_eq!(
        release_key().expect("embedded public signing key").len(),
        32
    );
    assert!(
        signed_digest(
            &signed,
            signature.as_ref(),
            &release_key().expect("key"),
            APK
        )
        .is_err()
    );
    assert!(
        signed_digest(
            &signed,
            signature.as_ref(),
            key.public_key().as_ref(),
            "Omnira-v2.0.0-windows-x64.zip"
        )
        .is_err()
    );
    for bad in [&signed[..signed.len() - 1], b"invalid"] {
        assert!(signed_digest(bad, signature.as_ref(), key.public_key().as_ref(), APK).is_err());
    }
    let repeated = signed.repeat(2);
    assert!(
        signed_digest(
            &repeated,
            key.sign(&repeated).as_ref(),
            key.public_key().as_ref(),
            APK
        )
        .is_err()
    );
}

#[test]
fn only_the_release_asset_cdn_can_receive_a_redirect() {
    let allowed = "https://release-assets.githubusercontent.com/github-production-release-asset/123/asset?value=synthetic";
    assert!(asset_location(allowed));
    for bad in [
        "https://release-assets.githubusercontent.com/other",
        "https://release-assets.githubusercontent.com.evil.invalid/github-production-release-asset/1",
        "https://somebody@release-assets.githubusercontent.com/github-production-release-asset/1",
        "https://release-assets.githubusercontent.com:123/github-production-release-asset/1",
        "http://release-assets.githubusercontent.com/github-production-release-asset/1",
        "https://github.com/other",
    ] {
        assert!(!asset_location(bad));
    }
}

#[test]
fn a_signature_redirect_may_have_a_longer_body_than_the_signature() {
    let cache = tempfile::tempdir().expect("isolated cache");
    let session = Transfer::new(ID, "2.0.0");
    let key = signer();
    let sums = manifest(APK);
    let cdn = "https://release-assets.githubusercontent.com";
    let redirect = format!("{cdn}/github-production-release-asset/1/synthetic");
    let signed = key.sign(&sums).as_ref().to_vec();
    let replies = vec![
        Reply(200, sums, None),
        Reply(302, vec![b'x'; 512], Some(redirect)),
        Reply(200, BODY.to_vec(), None),
    ];
    let ((result, assets), requests) = provider("https://github.com", replies, || {
        provider(cdn, vec![Reply(200, signed, None)], || {
            fetch(&session, cache.path(), APK, key.public_key().as_ref())
        })
    });
    let verified = result.expect("signed release after one allowed redirect");
    assert_eq!(requests.len(), 3);
    assert_eq!(assets.len(), 1);
    assert!(
        assets[0]
            .line
            .starts_with("GET /github-production-release-asset/1/synthetic ")
    );
    assert!(!assets[0].headers.contains_key("cookie"));
    assert!(!assets[0].headers.contains_key("authorization"));
    let name = verified
        .file
        .file_name()
        .expect("staged name")
        .to_str()
        .expect("ASCII");
    assert!(name.starts_with("omnira-update-"));
    let digest = crate::domain::hex_digest(&Sha256::digest(BODY));
    assert!(name.ends_with(&format!("-{digest}.apk")));
}

#[test]
fn an_oversized_signature_still_stops_before_the_package() {
    let cache = tempfile::tempdir().expect("isolated cache");
    let session = Transfer::new(ID, "2.0.0");
    let key = signer();
    let sums = manifest(APK);
    let mut signature = key.sign(&sums).as_ref().to_vec();
    signature.push(0);
    let (result, requests) = provider(
        "https://github.com",
        vec![Reply(200, sums, None), Reply(200, signature, None)],
        || fetch(&session, cache.path(), APK, key.public_key().as_ref()),
    );
    assert!(matches!(result, Err(code) if code == "update.signature"));
    assert_eq!(requests.len(), 2);
    assert_eq!(cache.path().read_dir().expect("read cache").count(), 0);
}

#[test]
fn signed_download_rechecks_staged_bytes_and_cleans_up_on_cancel() {
    let cache = tempfile::tempdir().expect("isolated cache");
    let session = Transfer::new(ID, "2.0.0");
    let key = signer();
    let sums = manifest(APK);
    let replies = vec![
        Reply(200, sums.clone(), None),
        Reply(200, key.sign(&sums).as_ref().to_vec(), None),
        Reply(200, BODY.to_vec(), None),
    ];
    let (result, requests) = provider("https://github.com", replies, || {
        fetch(&session, cache.path(), APK, key.public_key().as_ref())
    });
    let verified = result.expect("verified synthetic release");
    let path = verified.file.to_path_buf();
    assert_eq!(requests.len(), 3);
    for (request, name) in requests.iter().zip(["SHA256SUMS", "SHA256SUMS.sig", APK]) {
        assert!(request.line.starts_with(&format!(
            "GET /IReaderorg/Omnira/releases/download/v2.0.0/{name} "
        )));
        assert!(!request.headers.contains_key("authorization"));
        assert!(!request.headers.contains_key("cookie"));
    }
    assert!(verified.reopen(&session).is_ok());
    std::fs::write(&path, b"substituted bytes").expect("simulate replacement");
    assert_eq!(
        verified.reopen(&session).expect_err("changed package"),
        "update.signature"
    );
    session.cancelled.store(true, Ordering::Release);
    assert_eq!(
        verified.reopen(&session).expect_err("cancelled"),
        "update.cancelled"
    );
    drop(verified);
    assert!(!path.exists());
}

#[test]
fn bad_signatures_stop_before_package_transfer_and_bad_bytes_are_not_retained() {
    let cache = tempfile::tempdir().expect("isolated cache");
    let session = Transfer::new(ID, "2.0.0");
    let key = signer();
    let sums = manifest(APK);
    for authentic in [false, true] {
        let mut replies = vec![
            Reply(200, sums.clone(), None),
            Reply(
                200,
                key.sign(if authentic { &sums } else { b"different" })
                    .as_ref()
                    .to_vec(),
                None,
            ),
        ];
        if authentic {
            replies.push(Reply(200, b"wrong package".to_vec(), None));
        }
        let (result, requests) = provider("https://github.com", replies, || {
            fetch(&session, cache.path(), APK, key.public_key().as_ref())
        });
        assert_eq!(requests.len(), if authentic { 3 } else { 2 });
        assert!(matches!(result, Err(code) if code == "update.signature"));
        assert_eq!(cache.path().read_dir().expect("read cache").count(), 0);
    }
}

#[test]
fn verified_apk_is_reused_without_redownload_after_permission_restart() {
    let cache = tempfile::tempdir().expect("isolated cache");
    let key = signer();
    let sums = manifest(APK);
    let sig = key.sign(&sums).as_ref().to_vec();

    // First run downloads manifest, signature, and APK, then drops (e.g. Android
    // restarted the Activity after granting "Install unknown apps").
    let first_session = Transfer::new(ID, "2.0.0");
    let (first_result, first_requests) = provider(
        "https://github.com",
        vec![
            Reply(200, sums.clone(), None),
            Reply(200, sig.clone(), None),
            Reply(200, BODY.to_vec(), None),
        ],
        || fetch(&first_session, cache.path(), APK, key.public_key().as_ref()),
    );
    let first_verified = first_result.expect("first verified download");
    let cached_path = first_verified.file.to_path_buf();
    assert_eq!(first_requests.len(), 3);
    let first_progress = first_session.snapshot();
    assert!(!first_progress.cached);
    assert_eq!(first_progress.received_bytes as usize, BODY.len());
    assert_eq!(first_progress.total_bytes as usize, BODY.len());
    drop(first_verified);
    assert!(
        cached_path.exists(),
        "verified APK must remain cached after drop"
    );

    // Second run verifies manifest + signature and reuses the cached APK
    // without requesting the APK asset again.
    let second_session = Transfer::new(ID, "2.0.0");
    let (second_result, second_requests) = provider(
        "https://github.com",
        vec![Reply(200, sums, None), Reply(200, sig, None)],
        || {
            fetch(
                &second_session,
                cache.path(),
                APK,
                key.public_key().as_ref(),
            )
        },
    );
    let second_verified = second_result.expect("cached APK reused");
    assert_eq!(second_requests.len(), 2);
    assert_eq!(second_verified.file, cached_path);
    let second_progress = second_session.snapshot();
    assert!(second_progress.cached);
    assert_eq!(second_progress.received_bytes as usize, BODY.len());
    assert_eq!(second_progress.total_bytes as usize, BODY.len());
    assert!(second_verified.reopen(&second_session).is_ok());
    drop(second_verified);

    // Cache stats report the cached APK, prune keeps it while installed < 2.0.0,
    // and auto-prunes it once installed >= 2.0.0.
    let cache_dir = cache.path().to_str().expect("utf8 path");
    let stats = cache_stats(cache_dir, false).expect("stats");
    assert_eq!(stats.file_count, 1);
    assert_eq!(stats.total_bytes as usize, BODY.len());
    assert_eq!(prune_cache(cache_dir, "1.4.0").expect("keep newer"), 0);
    assert!(cached_path.exists());
    assert_eq!(prune_cache(cache_dir, "2.0.0").expect("prune installed"), 1);
    assert!(!cached_path.exists());
    let after = cache_stats(cache_dir, false).expect("empty stats");
    assert_eq!(after.file_count, 0);
    assert_eq!(after.total_bytes, 0);

    // Manual clear removes cached packages even when newer than installed.
    std::fs::write(&cached_path, BODY).expect("recreate cached apk");
    let cleared = cache_stats(cache_dir, true).expect("clear stats");
    assert_eq!(cleared.file_count, 0);
    assert_eq!(cleared.total_bytes, 0);
    assert!(!cached_path.exists());
}
