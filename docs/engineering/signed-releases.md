# Signed GitHub releases

[Signed Omnira release](../../.github/workflows/release.yml) creates a **draft** for a version tag. Publication is a separate GitHub release review. Keep the [release gates](production-readiness.md#release-checklist) open until the candidate has passed them.

## Prepare a candidate

1. Update the version and Android build number across `app/pubspec.yaml`, `app/windows/runner/Runner.rc` and `app/lib/features/more/presentation/info_pages.dart` with `python -B tool/bump_version.py <patch|minor|major|build|X.Y.Z[+BUILD]>` (preview first with `--dry-run`, or verify alignment with `--check`). Commit to main and review the exact revision, including the workflow and packaging scripts.
2. Open [Signed Omnira release](https://github.com/IReaderorg/Omnira/actions/workflows/release.yml), choose **Run workflow** on **main** and enter the release tag. Use the app version, for example `v1.0.0` or `v1.0.0-rc.1`. The optional suffix may use `alpha`, `beta` or `rc` with a numeric counter. This creates a public Git tag on the selected commit. It reuses an existing tag only on that same commit. Follow the link in the **Prepare** run summary to the **Build and sign** run. The second run uses the tag so the environment's tag-only rule stays in force. A direct tag push also starts that run. To retry a tag after main advances, select the tag in Actions and enter its exact name.
3. The tag run skips test suites and does not wait for branch checks. It builds three Android APKs (ARM64, ARMv7 and x86-64) in parallel, the portable Windows x64 reader and Windows and Linux CLI ZIPs. If the same commit's `main` push already produced a macOS ARM64 CLI ZIP, the Linux job can include it after checking its digest. It never queues a macOS runner. Only the signing job uses the protected `android-release` environment. Review its tag, commit and inputs before approving it.
4. The workflow verifies every APK's contents, signature and alignment, checks each CLI digest, then signs and verifies all packages and `SHA256SUMS`. GitHub also attests these assets and their detached signatures. The draft job cannot access the signing secrets. It refuses to replace an existing release.
5. Review the draft, release notes and verified assets on the exact candidate. Mark prereleases appropriately. Publish only after the separate release decision. GitHub creates its own source archives outside this signing process.

## Build caches

The Android verification build on `main` warms Gradle and Cargo caches for all three ABIs on the same Ubuntu image as release builds. Pull requests still build ARM64. App and CLI tests continue to run on branch pushes to `main` and pull requests. A tag can reuse caches from the default branch or a retry of that tag. A new tag cannot read a previous tag's private caches. A cold build or an early tag can take longer. Check the cache restore steps and the slowest APK job to measure the effect. Each runner rebuilds its APK and uploads its own symbols. Signing keys and the temporary build configuration stay outside the cache paths.

## Verify a download

Obtain [release-signing.pub](../../release-signing.pub) from an independently trusted revision. Use OpenSSL 3 and download the matching `.sig` alongside the file.

```sh
file=Omnira-v1.0.0-android-arm64.apk
openssl pkeyutl -verify -pubin -inkey release-signing.pub -rawin -in "$file" -sigfile "$file.sig"
gh attestation verify "$file" --repo IReaderorg/Omnira --signer-workflow IReaderorg/Omnira/.github/workflows/release.yml
```

Use the same OpenSSL command for a ZIP or `SHA256SUMS`. With all packages present, run `sha256sum --check SHA256SUMS` after verifying its signature. Android SDK users can additionally run `apksigner verify --verbose --print-certs "$file"` and compare the certificate to a trusted prior build.

## Credentials and scope

Keep the environment restricted to reviewed `v*` tags. Store the existing keystore in `ANDROID_KEYSTORE_BASE64`, with `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD`. Preserve the Android signing identity for upgrades. The build runs without these secrets and signs the inspected APK in a separate job.

`RELEASE_ED25519_PRIVATE_KEY` holds a PEM Ed25519 key matching the pinned public key. For rotation, update the protected secret and the reviewed public key together and communicate the new fingerprint independently. Retain the previous public key for older downloads. Keep private backups outside version control.

The detached signatures verify the downloaded bytes. Windows Authenticode publisher trust and Apple Developer ID signing and notarization require separate issuer credentials. The workflow does not publish to app stores or crates.io.
