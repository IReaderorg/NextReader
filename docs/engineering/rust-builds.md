# Rust build measurements

Use [the development workflow](../../tool/dev.ps1) for application checks. Use [build_metrics.py](../../tool/build_metrics.py) to answer three narrower questions. How much does Cargo rebuild? Which dependencies reach the selected library? How large are the files being shipped?

## Reproduce a measurement

Run from the repository root with Python 3, the [pinned Rust toolchain](../../engine/rust-toolchain.toml) and the locked crates already available locally. The commands work in PowerShell and POSIX shells.

```text
python -B tool/build_metrics.py --json rust --cold --repeat 3 --no-debug-info
python -B tool/build_metrics.py --json rust --package omnira_source_sdk --cold --repeat 2 --no-debug-info
python -B tool/build_metrics.py --json dependencies
python -B tool/build_metrics.py --json sizes --gzip app/build/web/main.dart.js
python -B -m unittest discover -s tool -p test_build_metrics.py
```

- `rust` times `cargo build --lib --locked --offline` in `engine`. The default is two jobs. Use `--package` to choose another library and `--repeat` for one to ten consecutive calls. Each sample includes process startup and Cargo's checks. It reports elapsed milliseconds, counts of compiled and fresh Cargo artifacts, and the final library outputs in bytes.
- `--cold` uses one unique target below the ignored `.local/` directory. Only the first sample starts with an empty target. The utility releases this temporary directory after the sequence, including on build failure or interruption. It leaves the dependency registry, operating system file cache and any external compiler cache alone. Without this option Cargo uses the current target configuration. A cold engine run needs appreciable free disk space.
- `--no-debug-info` explicitly sets `CARGO_PROFILE_DEV_DEBUG=0` for this invocation, matching the workspace default even if the environment requests full symbols. `--release` measures the release profile separately. Keep the profile, features, toolchain, flags and jobs fixed when comparing runs.
- `dependencies` counts distinct package name and version pairs in the selected host tree, including its root and normal and build edges. Repeated edges count once. Inspect individual versions with `cargo tree --locked --offline -p omnira_engine -i NAME@VERSION` in `engine/`.
- `sizes` reports regular files in argument order, without their paths. `--gzip` additionally counts a level-9 gzip stream per file in memory-bounded chunks. Use original bytes for already-compressed packages. Web transfer measurements still need the actual server response and the assets used on first load.
- The version 1 JSON report stays on stdout. Errors use stable codes. For `cargo.failed`, rerun the matching Cargo command locally to inspect compiler diagnostics. The report intentionally omits raw compiler logs. Interruption exits with status 130.

## Development disk use

One Windows checkout grew to 90.6 GiB in `engine/target/debug` and 7.1 GiB in Flutter intermediates with less than 1 GiB free. To reduce manual recovery, project launches, builds and tests through `tool/dev.ps1` and `tool/dev.py` run [cache maintenance](../../tool/build_cache.py) before starting work. The scan runs at most daily per cache, or hourly below 15 GiB free. The low-space check can run immediately after a normal scan. Dry runs and cache status queries skip maintenance.

The scan removes Rust incremental units, Windows hashed test and debug executable/PDB pairs and Flutter build intermediates whose members were last modified over seven days ago. Below 15 GiB free, the cutoff is 24 hours. Busy builds, linked entries and unfamiliar layouts are skipped. The cleaner leaves release outputs, top-level executables, shared dependency libraries, custom targets, reader data and workspace profiles alone. Run `python -B -m unittest discover -s tool -p test_build_cache.py` and check the cache layouts when updating the SDKs.

There is no background service or hard size limit. Direct Cargo and Flutter commands bypass cleanup. Run `python -B tool/build_cache.py` from the checkout to perform the same due checks between builds.

The [engine workspace](../../engine/Cargo.toml) defaults to `debug = 0` for development and tests. Incremental compilation, debug assertions and overflow checks stay enabled. For a source-level debugging session, set `CARGO_PROFILE_DEV_DEBUG=2` in that shell or run `cargo --config profile.dev.debug=2 test --locked -p omnira_source_sdk` from `engine/`. Switching profiles can leave both sets of artifacts on disk.

On Windows MSVC, two fresh targets for `cargo test --lib --locked --offline -p omnira_source_sdk` used 144,610,793 logical bytes with full symbols and 104,110,023 with the new default. Both runs passed 23 tests. Windows still produced smaller PDB files. These totals include hard-linked entries and do not predict the size of a full workspace build.

Changing the default leaves old artifacts in place. If space runs low, stop builds and running debug binaries, confirm the Cargo target directory is disposable, then run `cargo clean --profile dev` from `engine/` to remove development and test outputs. The next build recompiles them. Keep `.local/` separate because it can contain profiles, emulator state and work in progress.

## Measured baseline

Windows x64 build 28000, 16 logical processors, Rust and Cargo 1.98.1, LLVM 22.1.8, MSVC target. The engine sources correspond to `0a3ca0e`. Locked offline builds used two jobs, an unoptimized dev profile and `CARGO_PROFILE_DEV_DEBUG=0`. Wall times include Cargo startup. Other development work ran on the machine, so these observations are unsuitable as absolute CI limits.

| Workload | Observed time | Conditions |
| --- | ---: | --- |
| Engine library | 154.528 s | Fresh target, 271 Cargo compilation messages |
| Engine library, no edit | 1.145 s median | Five runs, range 0.898–4.342 s, no compilations |
| Engine after one-line edit | 6.699 s | Warm dependencies and incremental engine cache |
| Engine after reverting the edit | 7.525 s | Same cache, one crate rebuilt |
| Same edit with incremental disabled | 18.271 s | One crate rebuilt, warm dependencies |
| Same revert with incremental disabled | 17.342 s | One crate rebuilt, warm dependencies |
| Source SDK | 7.417 s | Separate fresh target, default linker |
| Source SDK with bundled Rust LLD | 7.432 s | Separate fresh target, same options |
| Source SDK, no edit | 0.333 s median | Three runs, 18 fresh artifacts each |

The edit probe changed and restored a single internal backup error constant in an isolated engine copy after priming it. That copy contains some independent feature work, so compare only its paired edit runs. Cargo reported a hard-link fallback to file copies. The comparison used the command-line override `--config profile.dev.package.omnira_engine.incremental=false`. The measurements support keeping incremental compilation. No project configuration changed.

The initial clean target contained 1,554,109,693 logical bytes, counting each directory entry even when two paths share storage. The engine DLL measured 40,363,008 bytes and the rlib 91,998,776 bytes. A separate PDB was present. These are development artifacts. Recheck release packages independently.

A separate smoke test of the measurement tool built the SDK in 6.860 s, then reused all 18 artifacts in 0.313 s. Cargo's JSON artifact count includes build-script outputs, so it can exceed the number of human-readable compilation messages.

## Cache and dependency decisions

- Use the same target for repeated compatible builds in a checkout. Give concurrent worktrees separate target directories and share the registry. Run Cargo on each invocation so it verifies the compiler, inputs and flags. Avoid trusting an executable selected only by its filename. Check the fresh and compiled counts before attributing a regression to the compiler.
- For an automatic incremental rebuild-and-restart loop on `omnira_server` alongside Flutter hot reload, see [auto-rebuilding the Rust server during development](../web-server.md#auto-rebuilding-the-rust-server-during-development).
- The bundled `rust-lld.exe` showed no clear advantage on the SDK. The `gcc-ld/lld-link.exe` shim failed with duplicated linker flavor arguments. The SDK workload includes build scripts and a procedural macro, with little final linking. Repeat on the actual shipping target before changing linkers. This host had no `sccache`. On an equipped host compare empty-target rebuilds with and without the wrapper, recording its hits and misses separately from Cargo reuse.
- The engine host tree contained 273 package-version pairs, 14 names with multiple versions and 16 procedural macros. Examples include `base64` via reqwest and ureq, `syn` via bridge and derive macros, and `miniz_oxide` via PNG and flate2. Check both reverse trees and upstream constraints before deduplicating. Cargo already shares reqwest and rustls settings across workspace consumers. The image crate enables PNG and JPEG, and the source host selects explicit wasmi features.
- The largest dependency rlibs included wasmi, lopdf and moxcms. Their intermediate sizes cannot predict final linked bytes. Compare features on representative parsing, source and image tests before removing any capability. Keep development-only dependencies out of mobile builds.

## Android and release follow-up

The [development baseline](development-baseline.md) records the first Windows release sizes and incremental Android probe timings.

The checked-in Android wrapper requests Gradle 9.5.0, Android Gradle Plugin 9.3.1 and Kotlin 2.4.20 with JVM target 17. Project properties cap Gradle workers at three and set a 2 GiB heap. The [Flutter native asset hook](../../app/hook/build.dart) requests three Cargo jobs and the checked-in lock. These are separate concurrency controls.

The project has no explicit override for the build cache, configuration cache, daemon, parallel projects or Kotlin incremental compilation. Inspect the active machine's settings before comparing runs. Keep the JDK, Flutter SDK, ABI and daemon constant. Measure an unchanged build and a one-file Kotlin edit. Try build caching and configuration caching individually. Check the task outcomes and configuration-cache diagnostics, then verify both a normal debug build and the isolated integration package. Retest a Rust edit to catch stale native assets. No Android builds or cache changes were part of this Rust-only measurement.

For release experiments, record the target triple, package, features, profile and artifact bytes. Compare thin LTO, codegen unit count and symbol handling one at a time. Preserve separate debugging symbols and the existing error and unwind behavior. Recheck engine, server, CLI and application artifacts independently before adopting a change.
