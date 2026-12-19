# Engineering progress and resume point

Use the [phase plan](productivity-roadmap.md) for priorities and the [main roadmap](../engineering-roadmap.md) for engineering goals. Check the current Git status and recent commits before resuming. Keep the two existing Windows Flutter registration changes out of unrelated commits.

## Current owners and handoff

The [two active tracks](productivity-roadmap.md#two-active-tracks) supersede serial execution. All phases 0–32 and their acceptance criteria remain. Keep the [matrix](capability-matrix.md), [parity](../../PARITY.md) and [release evidence](production-readiness.md) current. No release is approved.

| Owner | In progress or ready | Next verification |
| --- | --- | --- |
| Coordinator | Integrate phase 11 under one owner for API, schema, locks, generation and CLI. Reserve build outputs, server port, browser and the isolated Samsung probe. | Complete phase 11 registrations. Run controlled source, download, update and cancellation tests through local and server mode. Validate native, browser and physical behavior. Continue phase 12 gaps, then 13. |
| Rust source and queue | Isolated draft reconciles grant checks, shared catalog, simultaneous owners and stale worker publication. Terminal and browser dispatch in review. | Check compiled WASM, consent and grant changes, WebView challenges, interruption and recovery. No added sources. |
| Product parity and UI | Phase 22 inventory started on the read-only sibling. Remaining localized fallback and reader, speech and lock changes are staged separately. | Trace defaults, Wi-Fi restrictions, notification behavior and any controls that save a preference without applying it. Prioritize a truthful UI and actual lifecycle tests. |
| Data safety | Bound storage summaries and cleanup with preview and stale-selection protection. Preserve unmapped and migrated local text. | Test sparse mappings, same-size replacements and rollback. Review provenance before any schema change. |
| Physical and release checks | ARM64 Samsung API 34 is the current Android target. [Profile rendering](rendering.md#first-physical-android-measurements) on synthetic data exposed slow chapter layout and shelf frames. Reserve one device run at a time. | Repeat after optimizing the measured workload. Add actual startup, SQLite reading, background recovery and OS controls in the isolated app. Discharge and extended tests stay open. |

Continue automated checks on frozen inputs while independent work stays in separate scopes. Keep the working playground and server changes. Preserve deferred drafts for 17, 19 and 21. Prioritize contract, performance, architecture and accessibility gates that catch current regressions. Real provider accounts, consented archives, more hardware, signing, distribution and participants remain external dependencies. Continue safe local work while those gates are open.

## Recent evidence

The [component playground](playground.md) uses 29 entries with one independent launcher. All 61 playground tests passed, including 16 reviewed Windows images. Initial review caught an untranslated online status, a clipped rail hit area and a frozen loading indicator. The real Spanish rail also truncated Updates. Each has a regression test. Chrome exercised Persian E-Ink reading, large text, catalog search, a Spanish paused download fixture, then source pinning and book navigation against the isolated Windows-backed server. The WebView2 server returned the same four books and 73 available chapters.

See the [server comparison](performance-baselines.md#server-readiness) and [transfer checks](web-transfer.md). The idle connection loop now waits for socket readiness. The static server negotiated gzip on approved public files and validated the original representation. Three listener tests passed in 40 consecutive isolated runs. The separate mutual TLS and compiled WASM verification tests also passed.

The application build passed the browser, device and service identity checks on Windows. The reserved server accepted the matching workspace and refused mismatched identity and port checks. Its readiness probe rejected the stopped server. The real browser check distinguished the open and closed browser. The service check distinguished two fixture presets. The reserved workspace was released after the probes. The physical Samsung remains the Android target. The test runner can now report elapsed times to stderr with `-Json -ShowProgress`. Seven focused tests failed before that change and passed after it.

On the Windows-backed release web build, Spanish storage showed four books and 73 available chapters. Previewing removal of one read download and then cancelling preserved all 73 after restart in WebView2. The CLI on that server counted the same four books. Chrome also showed the translated help, About and platform preferences with their current limitations. The [v2 performance comparison](performance-baselines.md) covers 17 CLI cases with 15 warm samples each. The two small HTTP calls suggest a server scheduling delay worth measuring separately.

A4 and A7 include [warm readiness checks](warm-tools.md), [sanitized replay](reproductions.md), [isolated snapshots](fixture-snapshots.md), [14 scenarios](scenarios.md) including the controlled WASM case, [CLI metrics](dev-metrics.md) and [version 2 HTTP benchmarks](benchmarking.md). The executable ran all 14 cases with the compiled module, replayed the reader-settings case with matching revision and three assertions, restored two independent 100-book copies, read three metric groups and measured four HTTP operations. The snapshot tests also restored 10,000 books with 100,000 chapters. The standalone scenarios and external fixture are distinct. A controlled service response provides no live-provider evidence.

The localized storage, platform, About, FAQ and tutorial workflows have eight new widget cases. All eight failed against the inherited labels. All 29 related tests passed after integration, including Arabic and Persian narrow and large-text checks. The platform controls still store several policy choices with no corresponding OS worker. The localized preference notice identifies those limits.

A2, A3, A5 and A6 now include a [pinned integration queue](integration-queue.md), [verification receipts](smart-tests.md#verification-receipts) and [developer metrics](dev-metrics.md). Preserve explicit ownership and the verification gates below. Focused tooling tests cover overlapping and dependent tasks, real detached Git candidates, attribution of failures, staleness during checks, bounded receipts and deterministic reuse. A real four-run synthetic checkout executed all work initially, reused four eligible checks once, ran them again, and refused reuse after a source edit.

[Local diagnostics](diagnostics.md) now link terminal and server operations, capture bounded engine and worker observations, export redacted aggregates, and display saved storage and queue counts in Flutter. Rust passed 643 tests with two ignored by default. The separate mutual TLS and compiled WASM verification runs passed. Formatting, strict Clippy, analyzer, architecture and catalog checks passed. Flutter passed 578 tests, including HTTP. Windows native passed 64 with two skips. The isolated physical Samsung API 34 probe passed all 51 cases with a matching completion marker after the Android launch timer timed out at 11.717 seconds. This measured the debug probe and provides no production startup verdict.

On Windows, Chrome showed the Spanish storage and queue counts and passed the interactive integrity check. CLI queries on that server and a separate WebView2 window server returned one correlated search across five layers and matching aggregate counts. Both exports excluded operation IDs and fixture text and refused an existing destination. Recording was cleared. The [90-sample comparison](diagnostics.md#measurement-example) covers this local count request only. Screen rendering, native gesture correlation and real device power measurements still need separate evidence.

A1 added [resource-aware verification](smart-tests.md#parallel-checks). Eight scheduling tests, 26 planner tests, five wrapper tests and the combined tooling plan passed. The same six diagnostics checks on matching app and engine inputs took 48.506 and 47.606 seconds serially and 28.590 and 39.788 seconds with two jobs. The small warm comparison applies only to that Windows workload. Every milestone check runs afresh. The user selected a connected Samsung Android device for upcoming probe runs. The dedicated emulator is stopped. Continue with A2–A7, finish the active diagnostic milestone and retain the numbered roadmap.

## Recent verified commits

| Commit | Result | Evidence |
| --- | --- | --- |
| f93094e | Workflow inventory and release risks | Compared 33 workflows and 19 reference captures, including the actual Android worker selection. Review is static. B2, D3, N2, S4 and T4 have priority retests. |
| f556193 | Parallel CLI and product readiness | Phase IDs 0–32 and all acceptance text matched the prior roadmap. The active handoff and release matrix distinguish code review from live evidence. |
| 5ec8d45 | Playground, shared navigation, server readiness and compression | All 18 verification steps passed on stable inputs in 321.038 s including the Samsung probe, Windows, Flutter, Rust and rebuilt web client. Chrome and WebView2 checks above. The five-file shell transferred 1,510,702 of 5,289,742 bytes with gzip. The 17 benchmark comparisons passed on two release runs. |
| dfa0223 | Warm resources, private reproduction, fixture snapshots, HTTP benchmarks and localized application workflows | All 18 fresh checks passed in 306.451 s using two jobs. The tested inputs were unchanged. Physical Samsung took 112.425 s and Windows took 22.550 s. Per-step times totalled 469.549 s with overlap. Cache state and build cost changed from the earlier run, so the wall time difference does not isolate a scheduler effect. |
| ecc2853 | Faster clean Git discovery | Five tooling checks passed. Synthetic planning and validation fell from 28 to 16 Git launches with complete independent before and after checks. |
| 3764a2a | Pinned queue, receipts and metrics | All 18 milestone checks passed in 609.275 s with two jobs on Windows. The source and environment fingerprints stayed unchanged. The physical Samsung step took 321.887 s including the first ARM64 build in this Cargo target. |
| cf05167 | Traces and storage snapshots | Full Rust and Flutter checks, interactive Spanish Chrome flow, Windows native, WebView2 server, 51 physical Android probe cases and recording overhead checked. |
| a8d709f | Parallel verification | Eight scheduler tests and an integrated tooling plan passed. The two-run warm sample averaged 34.189 s with two jobs and 48.056 s serially. |
| 1e8ce4b | Production acceptance plan | All 33 phases, the additional priorities, acceptance evidence and 30 local links checked. No platform has received release approval. |
| b19c293 | Ordered acceleration work | Preserved phases 0–21 and recorded the seven immediate priorities, task specialties, verification levels and follow-on work. |
| 80f9b72 | Localized reader and configurable EPUB exports | Chrome, CLI and WebView2 exports matched. The reimport retained both chapters. Rust, Flutter, Windows and Android results are recorded above. |

## Prior integration notes

Existing smart selection, test profiles, workspaces, synthetic services, web build reuse and benchmark baselines are available now. Earlier timings below describe individual runs and do not establish parallel speedup. Drafts remain unverified until combined. The next batches retain coverage of source updates, scenarios, playground, integrations, contracts and releases.

**Batch 3, phases 6–8.** The [CLI foundation](cli-reference.md), [fixtures](fixtures.md), [workspace helper](workspaces.md), [local simulations](services.md), [library commands](library-cli.md) and [file operations](transfer-cli.md) are integrated. The first eight headless scenarios and 13 benchmark cases are available early for later phases. Source-backed `library update` depends on the source permission checks in phase 11. Keep one owner for shared contracts, schemas and generation.

The follow-up localized the book and reader workflows and connected the EPUB options to the shared exporter. Chrome and the CLI produced identical 2,100-byte EPUBs with numbering and extra spacing. All six XML documents parsed, the two chapters reimported, and a separate WebView2 server export matched. The default Rust suite passed 622 tests, the DNS and mutual TLS cases passed separately, and Flutter analysis plus 575 tests passed. Windows had 64 passes and two skips. The isolated API 34 probe passed 51 cases. New Spanish and Arabic tests cover localized choices, text scaling and right-to-left layout. Other inherited text outside these workflows still needs review.

The library and file milestone added a shared compact refresh query, atomic insertion counts, bounded text and chapter pages, category rule previews and guarded private-file transfer. CLI operations check both application vault formats on Windows. The terminal has no interactive unlock. All 620 default Rust tests passed. The separate verification challenge, mutual TLS and offline comparative benchmark passed. Formatting, strict Clippy, architecture and localization checks passed. Flutter analysis and 571 tests passed, with 63 Windows native passes, two platform skips and 50 isolated Android API 34 probe cases. On the Windows server the CLI imported a two-chapter document, filed it, saved its position, exported an EPUB and previewed a backup. Chrome opened the second chapter and the CLI read a bookmark set in Chrome. The Spanish reader still showed inherited English controls.

The integrated `verify -Feature downloads -CompareFull` rerun passed all 11 feature and 18 milestone checks including Flutter, HTTP, web, native Windows and the isolated API 34 probe. No missed failures were reported. The plans took 248.538 s and 351.955 s with shared setup and other builds running. A separate CLI-only plan ran 7 steps in 38.957 s without Flutter. An earlier Windows run during concurrent edits failed and passed on retry. The earlier 142 affected Flutter tests took 119.22 s serially and 83.09 s with three workers. Warmup and other compiler loads differed, so these numbers are indicative.

Workspace verification completed a disposable create, status, verify preview, verification and guarded cleanup with an independent loopback port. All five planned tooling, architecture and localization steps passed. The Python tool suite ran 71 tests with one skip. Reservations are cooperative. Cleanup preserves uncommitted changes and refuses nonempty runtime folders.

The Windows Rust workspace ran 580 passing tests plus one DNS-dependent case verified separately. Mutual TLS passed. Tests exercised the guarded process registration, a conflicting hard link, stale registration, independent profile generations, real console interruption, deadline, rollback, retry and active SQLite ownership. The installed binary ran outside the checkout. The real loopback server and CLI agreed on the isolated three-book, 73-chapter library using auto, server and local modes. Chrome displayed the Spanish library with one category selected and then all three titles.

See the [performance report](performance-baselines.md) for the comparable 15-sample release runs and the noisy earlier run. The ordinary CI and packaging workflows still require real hosted runners for Linux and macOS verification. The remaining phases follow the [execution plan](productivity-roadmap.md). Treat drafts as pending until their evidence is recorded.

## Verified starting point

| Commit | Result | Evidence |
| --- | --- | --- |
| 5e723aa | Shared library pages, counted refresh and file commands | The [API measurement](performance-baselines.md) repeats across 500 synthetic books. The live server and WebView2 session preserved a Chrome bookmark. CLI, Flutter, Windows, emulator, TLS and WASM evidence above. |
| 3450501 | CLI delivery and automation | Installed and extracted Windows executables ran outside the checkout. The Python and PowerShell examples, JSON probes, executable feature checks, packaging and local workflow lint passed. Hosted platforms remain unverified. |
| 2cab29a | Independent CLI, ownership, fixtures, scenarios and performance | Windows verification above. The release executable ran outside the checkout. The WebView2 app, Chrome and all three CLI modes agreed on the isolated library. Two 15-sample release runs passed the comparison thresholds. |
| f43467e | Coordinated workspaces | Creation, status, overlap, isolated verification and confirmation-aware cleanup exercised locally. 70 Python tests passed and one skipped in this batch. |
| 132c640 | Web build reuse | Checked input manifest, invalidation, rebuild and repeat launch. A 44.3 s rebuild became an 85–90 ms cache check. The Windows-backed server and Spanish library filtering passed in Chrome. |
| 85f6f0b | Smart verification and comparison | Planner and wrapper tests including file moves, fallback and argument redaction. Downloads and full results above. All 142 affected Flutter tests passed with bounded parallelism. |
| 93a5f69 | Permanent guidance | Three project guides validated. Added CLI and performance decisions to the shared architecture and agent rules. |
| f0f994c | Build metrics and dependency measurements | 7 unit tests and cold SDK cleanup passed. Single engine edit took 6.699 s with incremental and 18.271 s without. Keep the existing linker and incremental builds. |
| 79c7454 | Development baseline and headless startup probe | 538 workspace tests, separate DNS and TLS cases, 560 Flutter, 63 Windows, API 34 probe, 3 startup checks. Median release launch to first HTTP result 42.773 ms over 7 runs. |
| 91ce9c3 and 8f6c785 | Long-term engineering rules, incremental architecture and localization guards | CI checks cover new direct violations. Older findings still need review. |
| 795b9a8 | Rust shelf download selection with paused-work protection | 500-volume workload moved from 4,034 to 404 ms and from 11,879,529 to 120,420 JSON bytes. |
| 0a3ca0e | Rust streams configured backups and hands off a private Android file | 538 Rust tests, separate DNS and mutual TLS tests, 560 Flutter tests, 63 Windows and 63 emulator integration tests, 31 Android unit tests and 28 Python checks. Chrome, WebView2 and Android document-provider flows verified. |
| 4374da5 | Separate test package and preinstall identity check | Both package mismatches refused. Standalone probe passed on API 34. Saved 5,531-byte archive from restored three-book test library after probe, no staging files left. |
| 86238af | Phase plan and engine baseline | All 22 phases and local links checked. Synthetic shelf, backup, rules, import, startup and diagnostics measured. |

## Baselines and limitations

See [initial measurements](../cli-roadmap.md). The 10,000-book synthetic workload measured a 40.386 ms median local search and 60.855 ms median shelf with 64 summaries. Existing measurements concern engine calls on one Windows machine. The isolated test emulator is not a physical phone. Live provider accounts, other operating systems and a two-machine LAN have not been verified here.

## How to maintain this log

Add the commit identifier after a milestone is committed. Record tests actually run and their fixture, timings, comparison conditions and known gaps. Keep generated output, credentials, personal paths, personal data and build products out of version control. Update the resume point before handing off work.
