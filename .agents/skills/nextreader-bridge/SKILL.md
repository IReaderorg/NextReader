---
name: nextreader-bridge
description: Regenerate and validate NextReader Flutter Rust Bridge bindings, Rust build hooks and Android or Windows native packaging. Use when a Rust API shape, native asset or toolchain changes.
---

# NextReader Bridge

Compare engine/Cargo.toml, app/pubspec.yaml and flutter_rust_bridge_codegen --version. Keep all bridge packages on the same exact version. Edit the Rust API and app/lib/bridge/native_library.dart, then run the generate command described in README.md. Never patch generated files manually.

Run the engine and widget tests, then flutter test integration_test -d windows from app. Use a device with permission for Android testing. Inspect the APK for the right ABI and libnextreader_engine.so. A browser test cannot verify native loading. Ensure the Flutter hook still tracks engine sources and the lockfile.

Verify applicable success and error cases through all three clients, including the versioned CLI contract. Keep headless builds independent of generated bridge and desktop window dependencies. Check the HTTP model generator and update the capability matrix after public changes. Use tool/dev.ps1 native for Windows and native -Device for a selected Android probe.
