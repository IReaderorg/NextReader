# Signed GitHub releases

[Signed Omnira release](../../.github/workflows/release.yml) creates a **draft** for a version tag. Publication is a separate GitHub release review. Keep the [release gates](production-readiness.md#release-checklist) open until the candidate has passed them.

## Prepare a candidate

1. Update the version and Android build number in `app/pubspec.yaml`. Commit to main and review the exact revision, including the workflow and packaging scripts.
2. Open [Signed Omnira release](https://github.com/IReaderorg/Omnira/actions/workflows/release.yml), choose **Run workflow** on **main** and enter the release tag. Use the app version, for example `v1.0.0` or `v1.0.0-rc.1`. The optional suffix may use `alpha`, `beta` or `rc` with a numeric counter. This creates a public Git tag on the selected commit. It reuses an existing tag only on that same commit. Follow the link in the **Prepare** run summary to the **Build and sign** run. The second run uses the tag so the environment's tag-only rule stays in force. A direct tag push also starts that run. To retry a tag after main advances, select the tag in Actions and enter its exact name.
3. The workflow runs the app and CLI checks, builds the Android ARM64 APK and portable Windows x64 ZIP, and collects the Windows, Linux and macOS CLI ZIPs. Only the signing job uses the protected `android-release` environment. Review its tag, commit and inputs before approving it.
4. The workflow verifies the APK signature and alignment, checks each CLI digest, then signs and verifies each of the five packages and `SHA256SUMS`. GitHub also attests these assets and their detached signatures. The draft job cannot access the signing secrets. It refuses to replace an existing release.
5. Review the draft, release notes and verified assets on the exact candidate. Mark prereleases appropriately. Publish only after the separate release decision. GitHub creates its own source archives outside this signing process.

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
