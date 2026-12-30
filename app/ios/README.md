# Unsigned iPhone and iPad build

Use the manual **Unsigned Omnira iOS device build** workflow on a macOS runner, or install Xcode, Flutter 3.50.3, Python 3.11 or later, CocoaPods for plugins that need it and Rust 1.98.1 on a Mac. Run from the repository root.

```sh
python3 -B tool/test_ios_package.py
export RUSTUP_TOOLCHAIN=1.98.1 IPHONEOS_DEPLOYMENT_TARGET=15.0
rustup toolchain install "$RUSTUP_TOOLCHAIN" --profile minimal --target aarch64-apple-ios
(
  set -e
  cd app
  flutter pub get --enforce-lockfile
  version=$(ruby -ryaml -e 'puts YAML.safe_load(File.read("pubspec.yaml")).fetch("version").split("+", 2).first')
  flutter build ios --no-pub --release --no-codesign --dart-define="APP_VERSION=$version"
  test "$(plutil -extract CFBundleShortVersionString raw -o - build/ios/iphoneos/Runner.app/Info.plist)" = "$version"
)
python3 -B tool/ios_package.py app/build/ios/iphoneos/Runner.app app/build/ios/unsigned/Omnira-unsigned.ipa
```

The Flutter native asset hook builds and embeds the locked ARM64 Rust engine, including SQLite and the interpreted WASM source host. The app uses the iOS application support directory and device-only Keychain storage. Keep the same bundle identity and signing team across upgrades if you need continuity of app data and Keychain access.

The artifact contains an unsigned device IPA and its SHA-256 checksum. Flutter may add ad hoc signatures to embedded frameworks. Before installation, use your own authorized Apple identity to provision the app and sign both the embedded code and the app locally. No signing credentials belong in this repository or workflow. Installing updates also requires signing the next IPA.

Before release, test signing, fresh launch and upgrade on a dedicated device. Exercise Files import and folder backup, direct local transfer by address with Local Network allowed and denied, reopen, a permitted WASM source, user-completed site verification, page and video playback, spoken audio, interruptions, lock-screen controls, deep links, app lock and Face ID. The unsigned build does not request a multicast entitlement. Use direct address pairing when broadcast discovery is unavailable. Background jobs, Android-specific integrations and screenshot blocking remain unavailable. The app covers its switcher snapshot in the background.

Speech uses the current Flutter passage cursor for local speech and server audio. Passage offsets are memory-only and do not survive process termination. Test a brief interruption with and without system permission to resume. Confirm one restart at most, and none after stop, seeking while paused, sleep expiry or headphone removal. Repeat with incognito and statistics disabled. The lock screen should show only the app name.
