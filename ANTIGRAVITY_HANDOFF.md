# Omnira handoff to Antigravity

This historical handoff uses the previous name NextReader. See [current progress](docs/engineering/progress.md) for recent work.

20 December 2026 · **Paused for reassignment.** The in-flight milestones are closed. No push, publication or release by this session.

## First task when assigned

**Filter Updates by category before pagination.** See the [Updates menu](ireader-images/updates_category_menu.jpg) and [History menu](ireader-images/history_more_menu.jpg).

1. Read [AGENTS.md](AGENTS.md), the [local IReader notes and images](ireader-images/README.md), [94-image map](docs/engineering/ireader-screen-coverage.md), [33 workflow checks](docs/engineering/workflow-inventory.md) and [parity checklist](PARITY.md). Verify active defaults. Images are local only.
2. Confirm both checkouts and preserve unrelated edits, drafts and worktrees.

```powershell
git status --short --branch
git worktree list
git log -5 --oneline
git -C ../nextreader-sources status --short --branch
git -C ../nextreader-sources log -6 --oneline
```

3. Compare [ActivityPage](app/lib/features/library/presentation/activity_page.dart) with IReader. Start with a failing [test](engine/tests/activity.rs) where the only match falls beyond the first page. Cover All, named and uncategorized books, empty results, day grouping, ordering, refresh, pending requests and correct row downloads.
4. Filter before paging in [Rust](engine/src/data/activity.rs) and its [domain](engine/src/domain/activity.rs). Preserve `library_activity` and History behavior. Assess an additive query and [CLI](engine/cli/src/catalog/records.rs) exposure. Use the focused checks below before the combined checks.

```powershell
cargo test --manifest-path engine/Cargo.toml --locked -p nextreader_engine --test activity
Push-Location app
flutter test --no-pub test/activity_test.dart test/updates_download_test.dart test/bridge/http_api_test.dart
Pop-Location
```

## Verified commits and local state

IReaderNext is on `main`. The last product commit is `54cb627`. The handoff itself is a separate documentation change. The observed tracking ref was `aa5866c` before local closeout. Three unrelated edits were left untouched in `.gitignore`, `app/windows/flutter/generated_plugin_registrant.cc` and `app/windows/flutter/generated_plugins.cmake`.

| NextReader commit | Verified work |
| --- | --- |
| `54cb627` | Schema 27 and conditional v15 backup. Source, Date Fetched and Last Updated sorts. Optional Local and Language badges. Completed publication is distinct from Finished reading. Status survives source refresh, reviewed updates, replacement, undo and IReader restore. |
| `aa5866c` | First-frame resume, offline UI fonts, responsive reader controls, tab positions, chapter search and jump, title actions and single-chapter Updates downloads. |
| `aea79aa` | Reviewed IReader missing-text recovery, stale checks, bounded Android documents and backup delivery. |
| `a157a83`, `4288ec7` | Chapter opening, appearance, brightness, speech controls, illustrated reading, EPUB round trips, v14 backups and pending chapter history. |
| `07f6422`, `4dcc2c9` | Compatible source ABI, scoped permissions, icons, media descriptors and reviewed public book updates. |
| `c620da8`, `d5d65f2`, `6f9f466` | Checked categories, navigation, offline text, translation and privacy. |
| `cba1b35`, `b21ef92` | Chapter identity, window recovery, architecture checks and test failure isolation. |
| `f581e24`, `c4bca11`, `01ed699` | Phase 15 data and benchmark milestones, reader shortcuts and display, and Phase 14 contract and verification fixes. |

### Existing sources

[nextreader-sources](../nextreader-sources/README.md) is at `9052e8a` on `main`. The local [source rules](../nextreader-sources/AGENTS.md) are untracked at handoff. Both guests at `4709ab3` built against the public SDK alone. `6a61549` extended the SDK, `aa71137` checked package replacement and `436939a` added the optional factory. `56ef198` migrated Test Source and `10f101c` migrated FreeWebNovel. `9052e8a` removed local paths and reduced download sizes.

| Existing source | Optimized WASM | Gzip |
| --- | ---: | ---: |
| Test Source | 101,070 B | 44,359 B |
| FreeWebNovel | 138,156 B | 57,837 B |

**Do not add sources or publish.** Preserve IDs, grants, ABI 1, independent overrides, delegation and complete factory bypass. The [measurements](docs/engineering/universal-sources.md#measured-migration) show FreeWebNovel still costs 2,770 gzip bytes over the original with its extra parser. Keep dependencies in the host. Novel, manga, manhua, film and serial descriptors exist. Full video playback remains open. Require declared permissions, user-completed challenges and explicit review of bounded anonymous public snapshots. Keep the parser offline. No impersonation or automated solving.

The [shared development contract](AGENTS.md#source-development-contract) requires one-clone authoring with a compatible prebuilt CLI. **No verified standalone distribution yet.** The sibling owns the SDK. The app owns the sandbox and CLI. Review drift and coordinate a pinned SDK migration before changing either copy. Do not copy implementations or assume a sibling checkout in source authoring.

## Verification, performance and blockers

- Both final product milestones passed 19/19 checks with unchanged inputs, including Flutter, Rust, HTTP, web, native Windows and Samsung. `aa5866c` took 725.889 s. One earlier CLI failure did not recur in five focused repeats or the combined rerun. Cause unknown. `54cb627` took 405.349 s after fixture and server assertion corrections.
- The shelf work passed 304 affected Rust, server and CLI cases, 64 UI rechecks, 22 contract checks, 382 active workspace library tests and 19 opt-in cases. The updated server assertion passed with all 80 active server and terminal source tests. New request options require an updated engine. Re-preview pending replacements after upgrade. Older links gain check times on refresh. [Backup v15](docs/backup.md) needs an updated reader. Older formats remain readable.
- Windows server and app modes upgraded a copy of a three-book database. After adding a fourth title, CLI and Chrome agreed on all new sorts. One title matched Completed, zero matched Finished reading. Filters and badges persisted. Saved passage and offline chapter screenshots were byte-identical across upgrade. Database and foreign-key checks passed.
- Both sources passed direct SDK compilation, strict linting, 44 native and 17 package checks. Controlled original-versus-migrated binaries, upgrade, reopen and rollback passed.
- Offline Chrome showed nine previously missing language names. Ten font subsets add 1,254,632 bytes. Book glyph and emoji coverage varies. Recheck narrow 2× stat labels and Read button overlap during scrolling.
- The separate Samsung probe passed file fixtures and media controls. **No speech service was enabled.** Audible speech, headset and lock-screen use, authentic document providers, interruption, process death, older phones and account integrations need real verification. Leave device settings and personal libraries untouched.

| Workload | Measurements and limits |
| --- | --- |
| [Windows software tester](docs/engineering/rendering.md#continuous-reader-resume), 420 paragraphs at 31% | Correct first paint 0 → 32/32. Median delivery to correct frame 42.43 → 37.42 ms. Controls hide/show 21.53 → 20.32 ms across 192 default-mode pairs. No consistent gain on fresh opens. |
| Two Samsung profile runs at 60 Hz with 10,000 synthetic books, bypassing storage | Reader build p95 7.81 / 7.57 ms. No reader interval over 25 ms. Shelf raster p95 19.23 / 18.98 ms, chapter entrance 486 / 465 ms and idle memory 159 / 183 MiB remain concerns. |
| [Windows release CLI](docs/engineering/benchmarking.md), schema 27 | 17/17 comparisons passed. Warm shelf medians 32.737 / 35.816 ms. Initial p95 reached 112.341 ms. Schema 26 timings are incompatible. |


## Remaining work in priority order

Use the [reordered master plan](docs/engineering/productivity-roadmap.md#execution-order), [engineering roadmap](docs/engineering-roadmap.md), [capabilities](docs/engineering/capability-matrix.md) and [release evidence](docs/engineering/production-readiness.md). [Earlier verified commits](docs/engineering/progress.md#recent-verified-commits) have full results.

1. Complete Updates selection, bulk download and deletion, then History grouping, search, resume and deletion. Check all library, category, detail, chapter, reader, navigation, settings and accessibility workflows beyond the screenshots.
2. In parallel, profile older phones for cold and warm opens, input delay, raster and memory. Recheck speech, downloads, file providers, offline access, interruptions, migration, sync conflicts and recovery. Preserve identities and usable local data.
3. Close translation, tracking, community, store and provider gaps after core blockers. Require consent before sending content. Cloud and AI remain optional.
4. Finish package and license audits, upgrades, rollback and long sessions before staged release (20, 25–32). Signing, publishing and account access need authorization. Defer scaffolding, knowledge generation and dashboards (17, 19, 21).

## Development rules

- Read [startup](README.md), [architecture](ARCHITECTURE.md), [design](DESIGN.md) and [local skills](.agents/skills). Keep [IReader](../IReader) and [source-api](../IReader/source-api) read-only. Use CodeGraph first if indexed and codebase-memory for structural exploration.
- Rust owns application rules, processing, persistence, cryptography, network and WASM. Use bounded workers and atomic writes. Flutter owns presentation, transient state and thin adapters. Reuse shared controls and `context.l10n`. Verify RTL, large text, narrow screens and reduced motion.
- One owner per schema, contract, lock or generated output. Review [client coverage](docs/engineering/application-contracts.md). Regenerate after model or signature changes. Never inspect or hand-edit generated FRB files. Test compatibility, malformed inputs, preview, interruption, reopen and undo.
- Start with a failing test. Isolate profiles, ports and outputs. Freeze inputs before full checks and commit only verified scope. Use locked dependencies and official Pub. Exclude private data, device IDs, build outputs and credentials.

## Reproduce the checks

Use PowerShell at this root. These cache settings match the successful builds. Check free space first. Use the connected Samsung only after confirming it is the authorized test device. Use only the isolated probe. Never run raw Flutter tests on Android or target a real reader installation.

```powershell
$env:CARGO_TARGET_DIR = (Resolve-Path .local/migrations-target).Path
$env:CARGO_PROFILE_DEV_DEBUG = '0'
./tool/dev.ps1 generate  # only after contract changes
Push-Location engine
cargo fmt --all --check
cargo test --locked --workspace
cargo clippy --locked --workspace --all-targets -- -D warnings
Pop-Location
Push-Location app
dart format --output=none --set-exit-if-changed lib test integration_test playground
flutter analyze --no-pub
flutter test --no-pub test/bridge/http_api_test.dart
flutter test --no-pub
Pop-Location
python -B tool/architecture.py
python -B tool/l10n/import_catalog.py --local-only --check
$probe = (New-Item -ItemType Directory -Path ".local/probe-$([guid]::NewGuid())").FullName
# Check the live UI and stop each mode before launching the next.
./tool/dev.ps1 serve -Bind 127.0.0.1:18991 -DataDir $probe
./tool/dev.ps1 app -Bind 127.0.0.1:18991 -DataDir $probe
$devices = @(adb devices | Where-Object { $_ -match '\sdevice$' })
if ($devices.Count -ne 1 -or (adb shell getprop ro.product.manufacturer).Trim() -ne 'samsung') {
    throw 'Expected only the authorized Samsung'
}
$device = ($devices[0] -split '\s')[0]
./tool/dev.ps1 native -Device $device
./tool/dev.ps1 verify -Full -Device $device -Jobs 2 -ShowProgress -Json
```

[Repeat controlled source tests](docs/engineering/source-compatibility.md#repeat-the-checks) with the preserved fixtures. Rebuild them after changing inputs.

```powershell
$env:NEXTREADER_TEST_EXTENDED_FIXTURE = (Resolve-Path .local/re31-extended/wasm32-unknown-unknown/release/fixture_novel.wasm).Path
$env:NEXTREADER_ORIGINAL_WASM_DIR = (Resolve-Path .local/re31-original).Path
$env:NEXTREADER_TEST_WASM_DIR = (Resolve-Path .local/re32-packed-guest).Path
$env:NEXTREADER_TEST_REPO = (Resolve-Path .local/re32-packages).Path
cargo test --manifest-path engine/Cargo.toml --locked --workspace --jobs 2 -- --ignored --test-threads=1
```

For sibling changes use a fresh shell, separate output directory and `wasm-opt` for the size test.

```powershell
Push-Location ../nextreader-sources
cargo fmt --all --check
cargo test --locked --workspace
cargo clippy --locked --workspace --target wasm32-unknown-unknown --all-targets -- -D warnings
cargo check --locked -p nextreader_source_sdk --target wasm32-unknown-unknown
cargo build --locked --release --target wasm32-unknown-unknown -p source_en_testsource -p source_en_freewebnovel
python -B -m unittest discover -s tools -p test_build_repo.py
Pop-Location
```

## Preserved drafts and worktrees

All paths below are under `.local/`. Keep drafts, build caches and worktrees intact. Compare each patch to the current commit before reuse.

| Location | Status |
| --- | --- |
| `core11-f556193` at `f556193`, `core12-f93094e` and `core13-f93094e` at `f93094e`, `reader-ctrl` at `1bbe6e1` | Detached with uncommitted changes. |
| `perf-control-dfa0223` at `dfa0223` | Clean detached control. The sources repository has only its main checkout. |
| `resume-recovered.md`, `align15`, `pre15*`, `*-draft`, `cli-drafts` | Historical, partial or superseded. Preserve parked scaffold, knowledge and metrics drafts. |
| `re33release/ORDER.txt`, `re33startuplab/ORDER.txt` | Seven unmerged release checks based on `4288ec7` and six startup probe patches. The later theme optimization is in `aa5866c`. |
| `re33entrylayout`, `re24fontui` | Rejected layout trial and older font work superseded by `re33offlineui`. |
| `re35-combined`, `re37smooth`, `re35shelf/badge`, `re36shelf`, `re37-combined`, `re37legacy`, `re37migration`, `re37pubbackup`, `re37pubui` | Integrated with fixes. Do not replay. |

The opt-in fixture directories above stay local. Some older inactive Rust incremental cache files were losslessly compressed with NTFS for disk space. No cache or draft was removed.
