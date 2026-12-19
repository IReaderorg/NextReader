# Development baseline before the CLI

Measured at 4374da5 on Windows x64 build 28000 with 16 logical processors, Rust and Cargo 1.98.1, Flutter 3.50.3, Dart 3.14.3 and Python 3.14. The [initial engine measurements](../cli-roadmap.md) describe the separate 10,000-book workload. The [execution plan](productivity-roadmap.md) defines the priorities.

## Feedback loop

All times below are wall seconds from process invocation through exit. Cargo used the checked-in lock, two jobs, an isolated target and dev profile with debug info off unless specified. The clean build had a fresh target and cached registry. Other steps reused local SDK and build caches. A clean Rust measurement and Flutter verification ran concurrently. These are development observations under load. Compare repeated measurements on equivalent hosts and builds before setting thresholds.

| Check | Seconds | Conditions and result |
| --- | ---: | --- |
| Clean Rust engine build | 154.528 | `cargo build --offline --locked --jobs 2 -p nextreader_engine --lib`, 271 compiling entries |
| Warm no-change engine build | 1.145 | Median of five with no compiler events, range 0.898–4.342 |
| Single-line engine edit | 6.699 | Private error constant changed in an isolated lab copy, dependencies warm. Reverting took 7.525. Disabling incremental took 18.271 for the edit. |
| Cargo format | 1.361 | Entire workspace |
| Cargo check | 10.007 | Engine, existing build cache |
| Download integration target | 20.071 | 15 passed. Immediate repeated invocation after warming the specific target took 2.445, with 1.95 in test bodies. |
| HTTP integration target | 14.519 | 48 passed, one online preflight explicitly run separately. Different feature combinations can cause relinks. |
| Rust workspace | 91.372 | 538 passed, one ignored. Separately ran the ignored preflight and the mutual TLS test, both passed. |
| Rust Clippy | 1.800 | Entire workspace, all targets, warnings denied, warm |
| Locked Flutter dependencies | 2.908 | Official registry, cached |
| Dart format | 5.316 | `lib hook test integration_test`, check only |
| Flutter analysis | 5.668 | No issues, dependencies already resolved |
| Focused Flutter downloads | 9.837 | Queue, 13 passed |
| Flutter HTTP client | 5.746 | 31 passed |
| Flutter suite | 122.844 | 560 passed, 3 concurrent suites |
| Flutter web release | 43.975 | `flutter build web --no-pub` with existing build tree |
| Windows debug build | 88.341 | Existing CMake tree, reader entry point after integration build |
| Windows native integration | 30.954 | 63 passed, 2 platform-specific skips, includes dependency check and entry point change |
| Android debug build | 28.2 | Incremental Gradle assemble for isolated x86_64 probe |
| Android probe end to end | 46.823 | Includes build, verified package, deployment, cold launch and 50 recorded probe cases on API 34 |
| Rust release engine and server | 370.325 | Fresh release profile, locked offline, two jobs |

## Startup, memory and sizes

Run `python -B tool/measure_startup.py engine/target/release/nextreader-server.exe --repeat 7` after building the release server. The probe launches its own headless process on an assigned loopback port, makes two list requests, verifies the empty synthetic database and discards it. Fresh process and fresh database with warm OS caches. Medians in milliseconds are computed separately for each column.

| Build | Temp directory | Launch to listen | First HTTP list including SQLite initialization | Warm list | Launch to first result |
| --- | ---: | ---: | ---: | ---: | ---: |
| Dev, no debug info | 0.254 | 25.914 | 35.480 | 18.249 | 62.660 |
| Release | 0.230 | 12.044 | 31.181 | 2.585 | 42.773 |

The release DLL measured 19,960,832 bytes and the server executable 20,676,608 bytes with separate PDBs. The web release `main.dart.js` measured 5,252,825 bytes or 1,470,376 bytes gzip-compressed at level 9. That number excludes the renderer, loader, fonts, assets and network headers.

On the isolated Android API 34 x86_64 emulator the debug reader with three synthetic books recorded cold Activity launches of 2,345, 2,207 and 2,275 ms and hot resumes of 324, 298 and 264 ms via Activity Manager. One memory snapshot after the last resume reported PSS 389,136 KiB and RSS 505,488 KiB. These are debug emulator observations subject to host load and debugger overhead. Time to a usable reader, scrolling and release performance on a physical device require their own measurements.

## What to improve first

Use the [Rust build guide](rust-builds.md) to repeat the compilation, dependency and artifact measurements with isolated targets.

- The development script resolved packages even for commands that only inspect the engine. A focused Rust check should not start Flutter. The old web skip switch accepted stale assets. Reuse an artifact only after validating its configuration, sources and outputs.
- Workspace and package-level tests can compile different feature combinations. Keep the Cargo cache shared when compatible, preserve incremental compilation and use separate target directories where a worker owns the executable. The SDK linker comparison did not show a gain. Keep the default linker.
- Existing CI repeats workspace tests after the combined check. Preserve the dedicated compiled WASM and local mutual TLS checks while eliminating duplicate work. CI should exercise the same resolver as local verification.
- Existing HTTP and Dart model generation and incremental architecture guards are useful. Extend them for capability inventory, more exact dependency checks and freshness. A generated type alone proves no workflow.
- Source catalog pagination, cross-call refresh counts and some policy checks still require Flutter orchestration. Move work into reusable Rust operations in the relevant feature phases. Keep system permissions, window presentation, text layout and playback lifecycle in the platform or UI.
