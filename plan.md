# NextReader Architecture & Pure Rust WASM Source Plan

## Core Rules

1. **Zero hardcoded sources in the app binary.** No built-in site ports, no hardcoded catalog/repo URLs or presets, and no compiled-in site rules. Every source is installed externally from a user-added HTTPS repository or local `.wasm` file. (`preview.dart` keeps only an in-memory fake source strictly for Chrome UI hot-reload.)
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
- [x] Add `wasm32-unknown-unknown` to `engine/rust-toolchain.toml` and update `.github/workflows/verify.yml`, `README.md`, `ARCHITECTURE.md`.
- [ ] *(Requires Flutter 3.50.3 / Dart 3.14.3 SDK for verification)* Remove Dart hardcoded ports, JS catalogs, Legado, declarative JSON rules, and User Sources/Wizard (`app/lib/features/sources/data/ports/`, `reviewed_ports.dart`, `js_catalog/`, `js_worker/`, `script_files/`, `extension_index.dart`, `html_catalog.dart`, `rule_documents.dart`, `selector_detector.dart`, `source_codec.dart`, `user_*`, obsolete `app/test/sources/**`, `app/integration_test/source_worker_test.dart`, and `package:html` from `pubspec.yaml`). Keep legacy IReader backup restore and book migration.

---

## Phase 2 — Core Engine Bottlenecks & AI/Prerequisite Hygiene

- [x] **Persistent SQLite connection pool** (`engine/src/data/sqlite.rs`, `engine/tests/sqlite_pool.rs`): stopped reopening `SqliteLibrary::open(&db)` on every FFI call; added bounded idle connection pool with autocommit validation, `evict_path`, reuse tracking, and multi-threaded reader/writer concurrency tests.
- [x] **AGENTS.md guardrail:** prohibited reading/hand-editing generated `frb_generated.rs` / `frb_generated*.dart`, prohibited hardcoded sources/repos, and required real end-to-end verification alongside synthetic tests.
- [ ] *(Optional follow-up)* Replace `flutter_secure_storage` on Windows with native Rust DPAPI/Credential Manager to drop the C++ ATL Visual Studio prerequisite.

---

## Phase 3 — Rust WASM SDK (`source_sdk`) & `wasmi` Host Engine

- [x] Created `engine/source_sdk` (`nextreader_source_sdk`, ABI v1):
  - `abi_version() -> u32` (`1`), `export_source!` macro, and IReader-style `Source` trait (`manifest`, `listings`, `filters`, `get_book_list`, `search`, `get_book_details`, `get_chapters`, `get_chapter_content` with typed `ChapterPageContent`: `Text`, `Html`, `ImageUrl`).
  - `SimpleHtmlSite` & extraction helpers for concise HTML sources.
  - Integer-handle host imports (`http`, `html`/`scraper`, `webview`, `settings`).
- [x] Created `engine/source_host` (`nextreader_source_host`, powered by pure-Rust `wasmi 2.0`, zero JIT):
  - Linear memory cap (32 MiB via `ResourceLimiter`), deterministic **fuel metering**, deadline & cancellation, compiled `wasmi::Module` caching by SHA-256.
  - Pure-Rust `ureq`/`rustls` HTTP broker + per-source isolated `CookieJar` + hop-by-hop SSRF-checked redirects + bounded `gzip`/`brotli` decompression + `encoding_rs` charset decoding + external CDN cover fetching.
  - Bounded host HTML handle table backed by `scraper`.
  - Clean `WebViewFetcher` host trait merging harvested cookies into the source's Rust cookie jar.
  - External repository `index.json` (v1) parser & atomic `SourceInstaller` (SHA-256 verification, ABI == 1 & manifest inspection inside zero-network sandbox, zero hardcoded sources/repos).
- [x] Created test-only compiled `wasm32-unknown-unknown` fixture crate (`engine/source_examples/fixture_novel`, 150 KB release `.wasm` before `wasm-opt`) and local CLI tester (`engine/source_cli`).
- [x] End-to-end Rust integration tests (`engine/source_host/tests/wasm_e2e.rs`) executing real compiled `.wasm` bytecode against a live local HTTP server (gzip, redirects, `__NEXT_DATA__` SSR hydration, cookies, WebView cookie handoff, CDN covers, fuel exhaustion, memory bomb trapping, SSRF/origin denial, cancellation, SHA-256 install/uninstall).
- [x] Documented ABI v1, `index.json` schema, and authoring workflow in `docs/wasm-sources.md`.

---

## Phase 4 — Bridge Wiring & Dart Cleanup *(Needs Flutter 3.50.3 + `flutter_rust_bridge_codegen` 2.13.0)*

- [ ] Wire `nextreader_source_host` into `engine/src/api.rs` and regenerate `flutter_rust_bridge` bindings (`./tool/dev.ps1 generate`).
- [ ] Complete Phase 1 Dart deletions (`ports/`, `js_catalog/`, `js_worker/`, `user_*`, `package:html`) and verify with `./tool/dev.ps1 check`.
- [ ] Keep `app/lib/preview.dart` working with an in-memory fake source adapter.

---

## Phase 5 — Flutter Sources UI, Native WebView Handoff & Device Verification

- [ ] Rebuild `app/lib/features/sources/` around pure external WASM sources:
  - Empty-state-first UX: **Add Repository URL** or **Install Local `.wasm`** (zero preinstalled sources).
  - Repositories, Extensions (install/update/remove/settings/origin grants), Discover, Global Search, Book Details, Downloads, and Book Migration wired to the Rust bridge.
- [ ] Wire native platform `WebViewFetcher` implementations (Android + Windows first, iOS/macOS/Linux-ready contract).
- [ ] Run full verification (`./tool/dev.ps1 check`, `./tool/dev.ps1 native`, `./tool/dev.ps1 apk`) and smoke-test real external `.wasm` sources on Windows and Android.
