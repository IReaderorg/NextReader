# Unsigned iPhone and iPad build

Keep the manual **Unsigned Omnira iOS device build** workflow local. On a Mac use a clean, disposable checkout with Xcode, Flutter 3.50.3 with Swift Package Manager enabled, Python 3.11 or later, CocoaPods for plugins that need it and Rust 1.98.1. Run from the repository root. Do not run another Flutter command or open the workspace in Xcode during this build.

```sh
set -e
xcodebuild -version
python3 -B tool/test_ios_package.py
export RUSTUP_TOOLCHAIN=1.98.1 IPHONEOS_DEPLOYMENT_TARGET=15.0
rustup toolchain install "$RUSTUP_TOOLCHAIN" --profile minimal --target aarch64-apple-ios
cargo fetch --manifest-path engine/Cargo.toml --locked --target aarch64-apple-ios
(
  cd app
  flutter pub get --enforce-lockfile
  version=$(ruby -ryaml -e 'puts YAML.safe_load(File.read("pubspec.yaml")).fetch("version").split("+", 2).first')
  python3 -B ../tool/ios_package.py --build-version "$version" \
    build/ios/iphoneos/Runner.app build/ios/unsigned/Omnira-unsigned.ipa
  test "$(plutil -extract CFBundleShortVersionString raw -o - build/ios/iphoneos/Runner.app/Info.plist)" = "$version"
  (cd build/ios/unsigned && shasum -a 256 -c Omnira-unsigned.ipa.sha256)
)
git diff --exit-code -- engine/Cargo.lock app/pubspec.lock
```

Flutter 3.50.3 includes development plugins on iOS even in release builds. The wrapper stages the generated iOS registration and Swift package without `integration_test` for the unsigned build, then restores the originals. After a forced termination rerun the locked Pub step in a fresh checkout. The final checks require iOS 15.0, a release Flutter engine, compatible arm64 device binaries and a matching Rust framework and native asset binding. Keep the build log and checksum separate from signing and installation evidence.

The Flutter native asset hook builds and embeds the locked ARM64 Rust engine, including SQLite and the interpreted WASM source host. The app uses the iOS application support directory and device-only Keychain storage. Keep the same bundle identity and signing team across upgrades if you need continuity of app data and Keychain access.

The artifact contains an unsigned device IPA and its SHA-256 checksum. Flutter may add ad hoc signatures to embedded frameworks. Before installation, use your own authorized Apple identity to provision the app and sign both the embedded code and the app locally. No signing credentials belong in this repository or workflow. Installing updates also requires signing the next IPA.

## Xcode and device checks

1. After the unsigned checks, open `app/ios/Runner.xcworkspace` and select the Runner scheme. Run RunnerTests with an authorized team on a dedicated iPhone. Keep this test build separate from the re-signed release IPA. Record Xcode and OS versions, build mode and test outcomes without device identifiers.
2. Test a fresh install of the signed release and an upgrade with the same identity. Import a book and a permitted WASM package from Files, cancel a second pick and reopen offline. Check the library, app lock, Face ID and Keychain after relaunch. Grant a backup folder, export twice, then revoke access and verify a recoverable error. Check direct transfer by address with Local Network allowed and denied.
3. With an approved sample, verify source execution and page rendering. Complete any required site verification manually. Test back, reload, closing during a load and a new isolated session. Check deep links on cold and warm launch.
4. Confirm advancing video on iPhone, switch between portrait and landscape, background and resume, then exit during rotation. Check that the previous screen follows system rotation again and playback stops. Repeat on iPad in a multitasking window where the OS controls orientation.

The unsigned build does not request a multicast entitlement. Use direct address pairing when broadcast discovery is unavailable. Background jobs, Android-specific integrations and screenshot blocking remain unavailable. The app covers its switcher snapshot in the background.

Speech uses the current Flutter passage cursor for local speech and server audio. Passage offsets are memory-only and do not survive process termination. Test a brief interruption with and without system permission to resume. Confirm one restart at most, and none after stop, seeking while paused, sleep expiry or headphone removal. Repeat with incognito and statistics disabled. The lock screen should show only the app name.
