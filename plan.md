# NextReader Architecture & Pure Rust WASM Source Plan

## Core Rules

1. **Zero hardcoded sources in the app binary.** No built-in site ports, no hardcoded catalog/repo URLs or presets, and no compiled-in site rules. Every source is installed externally from a user-added HTTPS repository or local `.wasm` file. (`preview.dart` keeps only an in-memory fake library strictly for Chrome UI hot-reload.)
2. **One external source format:** Pure Rust compiled to `wasm32-unknown-unknown` (`.wasm`), executed inside `engine/` by **`wasmi`** (pure-Rust interpreter, **no JIT**, running identically on iOS, Android, Windows, macOS, and Linux).
3. **One clear language boundary:**
   - **Rust (`engine/`):** Persistent SQLite storage, HTTP client + per-source cookie jars, HTML/CSS parsing (`scraper`), `wasmi` source host, external repository/package installer, EPUB/PDF/backup/crypto.
   - **Flutter (`app/`):** Thin UI, navigation, and native platform bridges (TTS, file picker, WebView challenge handoff). No scraping or `package:html` in Dart.

---

## Phase 1 — Delete All Legacy Sources, Hardcoded Ports & Toolchain Bloat

- [x] Remove Rust JS worker crates: `engine/js_runtime/`, `engine/js_host/`, `engine/js_windows_host/`.
- [x] Remove Android isolated JS service: `app/android/app/src/main/kotlin/dev/nextreader/app/extensions/`, `Worker*Test.kt`, the `js_host/android.gradle` hook in `app/android/app/build.gradle.kts`, the isolated `<service>` in `AndroidManifest.xml`, `MainActivity.kt` channel wiring, and the pinned Android NDK `29.0.13846066` / `libclang` build requirement.
- [x] Remove Windows supervisor staging in `app/windows/CMakeLists.txt`.
- [x] Remove legacy tools: `tool/check-source-package.ps1`, `tool/sources/check_ports.dart`.
- [x] Remove obsolete docs (`docs/extension-compatibility.md`, `docs/ireader-js.md`, `docs/js-runtime.md`, `docs/source-format.md`, `docs/source-ports.md`).
- [x] Remove ALL Dart hardcoded ports (108 ports), JS catalogs/workers, Legado, declarative JSON rules, User Sources/Wizard, `package:html` from `pubspec.yaml`, and obsolete source tests. Kept legacy IReader backup restore and book migration.
- [x] Add `wasm32-unknown-unknown` to `engine/rust-toolchain.toml` and update `.github/workflows/verify.yml`, `tool/dev.ps1`, `README.md`, `ARCHITECTURE.md`.

---

## Phase 2 — Core Engine Bottlenecks & AI/Prerequisite Hygiene

- [x] **Persistent SQLite connection pool** (`engine/src/data/sqlite.rs`, `engine/tests/sqlite_pool.rs`): stopped reopening `SqliteLibrary::open(&db)` on every FFI call; added bounded idle connection pool with autocommit validation, `evict_path`, reuse tracking, and multi-threaded reader/writer concurrency tests.
- [x] **AGENTS.md guardrail:** prohibited reading/hand-editing generated `frb_generated.rs` / `frb_generated*.dart`, prohibited hardcoded sources/repos, and required real end-to-end verification alongside synthetic tests.
- [x] Replaced `flutter_secure_storage_windows` (which required Visual Studio C++ ATL) with a native Win32 DPAPI (`crypt32.lib`) vault in `app/windows/runner/vault_store.cpp` + `vault_plugin.cpp` (with pure-Dart package override in `app/packages/flutter_secure_storage_windows/`) and encrypted `nextreader-server`'s Windows vault with Rust DPAPI (`engine/server/src/dpapi.rs`).

---

## Phase 3 — Rust WASM SDK (`source_sdk`) & `wasmi` Host Engine

- [x] Created `engine/source_sdk` (`nextreader_source_sdk`, ABI v1): `abi_version() -> u32` (`1`), `export_source!` macro, IReader-style `Source` trait, `SimpleHtmlSite` helper, and integer-handle host imports (`http`, `html`/`scraper`, `webview`, `settings`).
- [x] Created `engine/source_host` (`nextreader_source_host`, pure-Rust `wasmi 2.0`, zero JIT): 32 MiB `ResourceLimiter`, deterministic fuel metering, deadline & cancellation, compiled `wasmi::Module` caching by SHA-256, pure-Rust `ureq`/`rustls` HTTP + per-source `CookieJar` + hop-by-hop SSRF-checked redirects + bounded `gzip`/`brotli` + `encoding_rs` charset + external CDN covers + host `scraper` HTML handle table + `WebViewFetcher` port + external `index.json` (v1) parser & atomic `SourceInstaller`.
- [x] Created test-only compiled `wasm32-unknown-unknown` fixture crate (`engine/source_examples/fixture_novel`, 150 KB release `.wasm`) and local CLI tester (`engine/source_cli`).
- [x] End-to-end Rust integration tests (`engine/source_host/tests/wasm_e2e.rs`) executing real compiled `.wasm` bytecode against a live local HTTP server.
- [x] Documented ABI v1, `index.json` schema, and authoring workflow in `docs/wasm-sources.md`.

---

## Phase 4 — Bridge Wiring & Dart Cleanup

- [x] Wired `nextreader_source_host` into `engine/Cargo.toml`, `engine/src/data/wasm_sources.rs`, and `engine/src/api.rs` (20 `wasm_*` FFI endpoints).
- [x] Regenerated `flutter_rust_bridge` bindings (`./tool/dev.ps1 generate`) and verified `cargo test --locked`, `cargo clippy --locked --all-targets -- -D warnings`, and `flutter analyze --no-pub` (0 issues).
- [x] Kept `app/lib/preview.dart` and Chrome preview working with zero hardcoded novel sources (`wasm_backend_web.dart`).

---

## Phase 5 — Flutter Sources UI, WebView Handoff & Verification

- [x] Rebuilt `app/lib/features/sources/` around pure external WASM sources:
  - Empty-state-first UX (`SourcesPage`, `AddSourcePage`, `RepositoriesPage`, `editor.dart`) with **zero hardcoded sources or preset repositories**.
  - External HTTPS repository `index.json` review + local `.wasm` file inspection, SHA-256 + explicit origin approval dialogs, `NativeWasmBackend` calling Rust `api.wasm*` endpoints, `WebViewChallengeBridge` cookie-handoff contract (`wasm_source_merge_cookies`).
- [x] Added unit & widget tests in `app/test/sources/wasm_sources_test.dart` and updated `downloads`, `migration`, and `chapters` tests.
- [x] Implemented interactive native WebView challenge screen (Windows WebView2 + Android WebView via `WebViewChallengePage` + `challenge_webview_io.dart`, plus desktop `nextreader-server` native WebView2 challenge window) feeding harvested cookies into `wasmBackend.mergeCookies`, verified with automated Flutter widget tests (`webview_challenge_test.dart`), Rust `nextreader_source_host` E2E tests, and `nextreader_server` challenge integration tests. (Physical Android device run remains.)
