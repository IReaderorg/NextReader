# NextReader developer productivity roadmap

[Progress and resume point](progress.md) · [Engineering priorities](../engineering-roadmap.md) · [CLI design and engine baseline](../cli-roadmap.md) · [Architecture](../../ARCHITECTURE.md) · [Contributor rules](../../AGENTS.md)

## Two active tracks

Phase IDs 0–32 and the acceptance checks below remain stable. The batch numbers group related work. They do not impose a global sequence. The core CLI and release evidence have equal priority now. Keep the existing playground, visual tests, diagnostics, fixtures, benchmarks, queue and web-server improvements. Integrate and verify work already in progress before changing its inputs.

### A. Shared Rust and core CLI

1. **Phase 11**. Complete sources, downloads and library update together. Exercise approved and revoked origins, changed installations, challenges, worker ownership, bounded concurrency, cancellation, resume after exit, offline behavior and stale updates. Preserve the existing source executable. Check compiled modules over controlled HTTP.
2. **Phase 12**. Close file, health, import, export, backup and recovery gaps found in the reading journey. Verify streamed bounds, interruption, restore preview, explicit confirmation, historical compatibility, atomic writes and retained progress on safe copies.
3. **Phase 13**. Cover translation, speech, tracking and sync with consent, secure credentials, redacted errors and explicit platform limits. Keep current providers functional. Defer expansion of provider choices unless it unblocks v1.
4. Use the existing phases 0–10 foundation and bring forward targeted contract verification (14), repeatable before/after measurement (15), architecture checks (16) and high-risk visual and accessibility coverage (18) whenever they improve these workflows. Keep versioned CLI JSON, meaningful exit codes and matching native and HTTP outcomes. The CLI must run without Flutter.

### B. Product readiness

Start phases 22–29 immediately. Prioritize the following evidence and fixes, overlapping independent work when safe. Use the [platform record](production-readiness.md) to track the status of each item.

1. Audit actual IReader workflows and defaults against source, screenshots and running NextReader clients. Classify blocking gaps and deliberate differences. Keep IReader strictly read-only.
2. Profile an isolated production-like build on the authorized physical Samsung. Measure cold and warm starts, shelf, chapter opening, jank, memory, battery and long-session behavior. Record build and fixture conditions.
3. Verify background downloads, process death, restart, offline reading, audible speech, lock-screen and headset controls. Test interruptions and recovery on the actual OS.
4. Exercise persistence, safe migrations, EPUB, PDF, TXT and Markdown, document providers and backup/restore. Compare preview with apply after concurrent edits or interruption. Preserve progress, notes and local text.
5. Check every setting and visible action for an observable result. Implement missing behavior or give a localized explanation of unavailable functionality. Retain screen-reader, keyboard, E-Ink, RTL and scaled-layout coverage.
6. Verify existing WASM modules and ABI using controlled HTTP fixtures for API and HTML content, filters, pagination, non-English text, RTL, authentication, cookies, WebView challenges, permission changes and retry. Do not add sources.
7. Exercise stability, large queues, low storage, interrupted networks and concurrent edits. Retain reproducible cases and distinguish synthetic, physical, live-provider and release evidence.

Protect the core v1 library, sources, downloads, reading, TTS, offline access, migration, backup and recovery first. Preserve existing Community Hub, Feature Store and multi-provider functionality. Schedule optional expansion later. Keep Windows native, Windows-backed web and WebView2 checks active throughout. Phases 30–32 still require packaging, signing and upgrade evidence, authorized participant testing and a per-platform release decision. A missing credential or external approval blocks only its own evidence.

### Allocation and tool selection

Use roughly 40% for product features and parity, 25% for Rust and the core CLI, 25% for device and readiness work and 10% for tooling as flexible planning guidance. Adjust to evidence, ownership and available hardware. Apply the [tooling rule](../../AGENTS.md#core-product-and-verification-priorities) to each addition. Preserve drafts for phases 17, 19 and 21 and defer general scaffolding, automated knowledge generation and the optional dashboard until core readiness or after release. Pull forward only small pieces that resolve a current measurable need.

## Priority update for the current work

A1–A7 remain operating practices for both tracks. Reuse the selection runner, web manifest, deterministic profiles, workspace reservations, benchmarks, receipts, replay and loopback simulators. Finish in-flight checks and preserve their evidence. Continue work on the next core feature or release risk in an independent scope. Record results in [progress](progress.md).

| Order | Work | Acceptance check |
| --- | --- | --- |
| A1 | Continuous verification | Capture a lightweight serial baseline. Run independent Rust, Flutter, HTTP and architecture or localization checks concurrently when CPU, memory, disk, target locks and outputs permit. Encode prerequisites and resource locks. Serialize SDK and device jobs that conflict. Compare elapsed time, coverage, failures and resource pressure with the equivalent serial plan. |
| A2 | Ready work and stable ownership | Keep a ready queue with one coordinator for shared contracts, schemas and generation, and separate Rust, Flutter/localization and tooling/verification owners. Reserve files or worktrees, profiles, ports and target directories. Hand off prerequisites, tests, limitations and the next task. Run focused tests independently within the resource budget. |
| A3 | Overlap development and checks | Pin the exact revision and working inputs being verified. Develop independent work in disjoint scopes or separate worktrees. Detect mid-run edits, reject stale evidence and retest the integrated result. |
| A4 | Warm tools and services | Reuse compatible build caches, server, browser, emulator, Gradle and synthetic services after checking identity, health, profile isolation and input freshness. Restart only owned stale resources. Protect private profiles and avoid racing installers or generated output. |
| A5 | Integrate compatible batches | Associate tasks with base revisions and dependencies. Assemble independent scopes, flag overlaps and conflicts, isolate failures, preserve successful work and test the combined revision before each coherent local commit. |
| A6 | Exact evidence and safe reuse | Key focused evidence and artifacts by relevant source, dependencies, tools, flags, fixtures, target and environment. Record every check against the precise integrated tree. Treat missing or uncertain inputs as a miss. Always run complete milestone tests afresh. |
| A7 | Private reproduction | Provide `nextreader dev reproduce <id>` for isolated failures. Record revision, fixture version and seed, safe configuration, operation ID, redacted trace, assertions and only approved synthetic screenshots. Test deterministic replay, malformed artifacts, refusal of private inputs and bounded retention. |

Use four feedback levels. Aim for 1–5 seconds for immediate editing checks, 5–30 seconds for focused behavior, 1–3 minutes for integrated checks and 4–10 minutes for the complete milestone. These ranges guide measurement. A slow check still needs to finish and pass.

### Follow-on improvements

Keep these goals and their existing drafts. Follow the [current allocation](#allocation-and-tool-selection) when scheduling them. A deferred tooling feature is independent of the product release gates.

1. Automate compatible integration sets, conflict and dependency checks, combined tests, failure attribution and per-revision evidence. Keep user changes and failed candidate branches intact.
2. Reuse verified, immutable synthetic fixture snapshots with independent writable copies. Cover empty, 100-book, 10,000-book, 100,000-chapter, interrupted, historical, damaged, offline, RTL and large-text profiles. Verify isolation, tamper detection and recovery.
3. Build feature and component generation on reviewed contracts for Rust, persistence, FFI, HTTP, CLI, Flutter, localization, tests and docs. Keep migrations, permissions and business choices explicit. Exercise the generated example across both transports.
4. Expand replay and add `dev metrics builds`, `tests`, `bottlenecks` and `compare`. Measure build and test latency, lock contention, cache hits, duplicate work, failures, retries, flaky outcomes, verification lead time and idle waits. Compare equivalent inputs and publish limitations alongside measured gains.
5. Refresh project knowledge from source, tests and the queue. Cover ownership, shared adapters and controls, contracts, schemas, capability and test coverage, decisions, common failures, limitations and active tasks.
6. Build the optional local developer dashboard and advanced analytics after their underlying tools are stable. Keep production independent and restrict actions to explicit safe operations.

Retain the complete Rust, Flutter, HTTP, architecture, localization, Windows-backed web, WebView2, native Windows, isolated Android probe, controlled compiled WASM and platform-specific checks. Measure UI and headless workflows separately. Do not equate synthetic service results with live integrations or CI configuration with a platform pass. Never substitute a cached result for a mandatory full run.

## Execution plan

| Batch | Phase | Work and acceptance evidence |
| --- | --- | --- |
| 1 | 0. Audit | Map the workspace, engine, source CLI, server, bridge, build scripts, generators, tests, localization, CI and historical formats. Record clean and incremental builds, focused and full checks, server and application startup, fixture and DB creation, resource and binary sizes. Identify application decisions left in Dart. |
| 1 | 1. Faster checks | Extend `tool/dev.ps1` and a portable runner with changed, feature, explicit suite and full runs. Cover added, deleted, moved and untracked paths, explicit bases and shared dependencies. Emit a dry-run explanation and versioned JSON. Compare focused plans and failures with the full inventory. Unknown ownership broadens testing. |
| 1 | 2. Build performance | Measure warm and cold Cargo, Flutter, Windows, web and Gradle costs, symbol levels, build jobs, feature duplication, linkers and compiler caching. Reuse artifacts only with valid inputs and toolchains. Provide inspection and safe cleanup for tool-owned caches. Keep normal debugging and release reproducibility. |
| 2 | 3. CLI foundation | Add the standalone `nextreader` Cargo binary, doctor, diagnostics, typed safe configuration, read-only database inspection, global options, completion, localized output, a versioned JSON contract, stable errors and cancellation. Verify explicit profile and transport selection, locks, migrations and damaged files. Preserve `nextreader-source`. |
| 2 | 4. Environments | Create, list, inspect and reset strictly owned isolated profiles. Provide deterministic custom books, chapters, categories and seeds. Cover empty, small, large, RTL, offline, migration, corruption, downloads, conflicts, accessibility, reader, translation and speech presets. Keep worker, credential, port, log, storage and temporary state separate. Test refusal on foreign or active data. |
| 2 | 5. Agent workspaces | Track task owners, scopes, branches or file reservations, unique profiles and ports, build outputs, shared dependency caches and test resources. Provide create, status, verify and guarded cleanup. Protect uncommitted changes, unrelated worktrees, shared contracts, generated bindings, migrations, emulators and browsers. |
| 3 | 6. Library CLI | Add paginated, searchable, sortable and filterable shelves, export, update, book information and reading, progress, categories and rules, bulk edits, history, stats, achievements, annotations, quotes and bookmarks. Use shared bounded Rust refresh and count operations. Check concurrent edits, destructive confirmation, preview and transport parity. |
| 3 | 7. Diagnostics | Reuse read-only probes. Add opaque operation IDs, bounded local traces, timings, outcomes, payload and cache counts, worker status and diagnostic export. Check CLI, server and native correlation, stable safe causes, redaction and overhead. Sharing stays explicit. |
| 3 | 8. Service fixtures | Build on controlled loopback HTTP for translation, speech, sync, Drive, tracking, community, authorization and existing source fixtures. Support isolated start, status and stop with success, offline, slow, timeout, rate limit, invalid, partial, expired, failed, conflicting and retryable responses. Preserve production network policy. |
| 4 | 9. Scenarios | Use typed helpers for targeted and complete runs. Verify import, selection, restart, progress, offline reader, downloads, interrupted jobs, source replacement, backups, translation, sync conflicts and speech. Check negative cases and retry. Keep platform lifecycle and interaction tests. |
| 4 | 10. Flutter playground | Compare Widgetbook and a separate lightweight entry point. Reuse the production design system, foundations, controls, compositions and feature previews with synthetic data. Switch state, locale, RTL, theme, E-Ink, viewport, keyboard and text scale. Deep-link to examples. Keep preview code separate. |
| 4 | 11. Sources and downloads | Reuse the installed module and approval API, controlled compiled WASM tests and durable Rust queue. Add discovery, inspection, installation, enablement, queries, diagnosis, comparison, update, enqueue and control. Verify interruption, ownership, restart, challenges and server delegation. No additional sources. |
| 5 | 12. Files and recovery | Import books, export EPUB and supported formats, create, inspect, preview and restore backups, scan health and inspect recovery. Stream and bound data. Test legacy fixtures, expansion limits, refusal to overwrite, interruption, rollback and agreement between preview and apply. |
| 5 | 13. Integrations | Translation queue and retry, glossary and rules, speech profiles and synthesis, sync and conflicts, tracking. Use shared providers, secure credential storage, explicit consent and cancellation. Return real capability errors. Test controlled endpoints and distinguish live checks. |
| 5 | 14. Contracts | Verify Rust DTOs, generated FFI and HTTP models, endpoints, enums, optional and unknown fields, error cases and CLI coverage. Provide [contract verify](application-contracts.md), coverage and diff, generated freshness checks and a tested capability matrix. Keep remote exposure explicitly reviewed. |
| 6 | 15. Benchmarks | Share fixtures from phase 4. Measure startup, library, search, DB, imports, backup, downloads, translation and rules. Include cold and warm runs, median and tails, CPU, peak memory, bytes, cache, throughput and binary size where meaningful. Save, compare and reject incompatible baselines. Gate regressions in dedicated CI. |
| 6 | 16. Architecture | Use the shared [architecture checks](architecture-checks.md) for check, report and dependency views. Track inherited findings separately. Cover changes to layering, vendors, UI literals, imports, contracts, formats, generated models, dependencies and size. Explain exceptions. |
| 6 | 17. Scaffolding | Provide feature and component generation with file previews, selectable layers, localization, ownership, test and CLI guidance. Refuse collisions, compile examples and avoid pretend implementations or unnecessary classes. |
| 7 | 18. Visual checks | Add deterministic Flutter goldens and semantics, focus and interaction tests for reusable controls, library, reader, details, chapters, downloads, sources, settings, navigation, dialogs and states. Exercise languages, direction, sizes, fonts, themes and E-Ink. Review differences deliberately and verify server-backed workflows. |
| 7 | 19. Project knowledge | Link authoritative guides and automate reference generation, ownership, coverage, dependency, example and benchmark checks where useful. Check links and index freshness. Respect local indexing decisions. |
| 7 | 20. Release | Measure stripped and optimized Rust packages, CLI and headless server, Flutter assets and fonts, web compression, Android architecture splits and shrinking, Windows and Linux packaging. Check feature graphs, debug symbols and install outside the checkout. Preserve supported targets and signing boundaries. |
| 8 | 21. Optional dashboard | Only after tools stabilize, provide a local developer view of status, profiles, fixtures, tests, scenarios, builds, benchmarks, diagnostics, traces, architecture, playground and freshness. Reuse explicit operations with restricted arguments, local access controls, redaction and confirmation. No arbitrary shell or production dependency. |

## Product readiness and release gates

Run phases 22–29 in parallel with the core CLI and shared engine. Prepare phases 30–32 as their actual prerequisites become available. Keep signing, rollout and final acceptance in order. Use the [platform release record](production-readiness.md) for proof, blockers and approvals, [parity](../../PARITY.md) for actual workflows and [progress](progress.md) for the next executable step. Keep unblocked work moving when hardware, accounts or participation are unavailable. A missing prerequisite leaves its gate open. Each phase needs a reviewed local milestone commit, exact test revision, reproducible steps and results by platform.

| Batch | Phase | Work and acceptance evidence |
| --- | --- | --- |
| 9 | 22. Parity audit | Compare active IReader defaults, screenshots, interactions and outcomes on each supported platform. Inventory every workflow in the release record. Link each row to proof or a classified gap, intended difference, blocker and regression risk. Use the sibling only as a read-only reference. |
| 9 | 23. Missing features and Rust ownership | Reproduce and close confirmed gaps, incomplete actions and remaining business logic in Flutter. Require shared engine tests plus FFI, HTTP and CLI cases where applicable. Exercise offline, bounded jobs, retries, cancellation and permission refusal. Preserve NextReader identity. Do not add sources. |
| 9 | 24. UI, accessibility and localization | Audit every screen and release locale. Eliminate app-authored UI literals. Verify visual states, focus, keyboard, screen readers, large text, narrow phones, tablet, desktop, E-Ink and RTL. Review goldens and test interactions for loading, success, empty and failure states. |
| 10 | 25. Live compatibility | With authorized test accounts, verify existing external WASM repository upgrades, sign-in and challenges, translation, tracking, two-device cloud sync, production Supabase access policies, community, mail, payment reconciliation and moderator workflows where supported. Record refusal and recovery as well as success. Keep simulation and live evidence separate. |
| 10 | 26. Physical performance | Measure startup, shelf, search, chapter open, frame times and jank, idle and background CPU, heat, battery and long-session memory on representative lower-end hardware. Agree targets per device and build using a baseline. Repeat after fixes with identical data and conditions. |
| 10 | 27. Data safety and security | Restore consented copies of representative IReader archives and large datasets. Test EPUB, PDF, TXT, Markdown and layout limits, document providers, preview accuracy, interrupted writes, rollback, corruption, lock, credential and transfer behavior. Reopen, compare durable data and repeat. Review dependency inventory, licenses, privacy and defaults. |
| 10 | 28. Platforms and lifecycle | Exercise actual Android hardware, Windows native, Windows-backed web and WebView2, plus each additional supported operating system and browser. Verify scheduling, download recovery, notifications, storage, permissions, playback and hardware controls, sleep/resume, process death, restart, offline and cross-device behavior. Record platform limits. |
| 11 | 29. Stability and stress | Run long reading sessions, large libraries and queues, low storage, repeated imports, network loss, sync conflicts, concurrent operations and worker restarts. Collect bounded memory samples, crash count, integrity results and replay recipes. Retest each fix. |
| 11 | 30. Release artifacts and upgrades | Check production packages, sizes, CI, signing boundaries, clean install, upgrade from each supported predecessor, data preservation, rollback and recovery. Exclude developer assets and secrets. Prepare notes, user guides, license notices, privacy and store disclosures for review, plus opt-in, redacted crash reporting. |
| 11 | 31. Private alpha and public beta | Prepare builds, consent, test instructions, private feedback intake, severity triage and retest process. Require authorized distribution and actual participants for both stages. Record results, fixes and regression runs with identifying details removed. |
| 11 | 32. Final acceptance | Review each platform against the complete release record. Require functional actions, no open critical data loss, security or crash blockers, recovery and offline reading, verified downloads and audio, physical performance, long-session stability, parity, accessibility, localization, upgrades and completed beta validation. Publish an internal go/no-go decision with remaining limitations for review. |

Planning and local verification do not authorize any push, publication, tester contact, external data sharing, account charges, signing with private keys or irreversible external action. Request specific authorization when required and retain safe alternatives.

## Development rules

- The engine owns application behavior and durable work. FFI, server and CLI share operations. Keep UI, native lifecycle and developer helpers in their own layers. Consider the CLI for every data, automation, debugging or job feature. UI-only behavior stays in Flutter.
- One integrator owns public contracts, schemas, dependency locks and generated code. Assign independent files or worktrees, isolated databases and unique runtime resources. Never touch the sibling IReader project or assume another checkout is disposable.
- Start with a failing behavior check. Verify the smallest useful workflow, then the combined milestone. Use fast, feature, milestone and release verification levels. Run full Rust format, tests and Clippy, Dart formatting, analysis, Flutter tests, architecture and localization checks for integrated software. Verify changed bridge behavior through HTTP, the real Windows-backed UI, Windows native and the isolated Android probe.
- Use isolated temporary state and synthetic credentials. Keep secrets, personal paths and text out of diagnostics, logs and benchmark exports. Require explicit destructive consent. Do not initialize a damaged database or silently discard data.
- Every verified milestone gets a local commit. Keep CI validation, distribution, platform checks and live external checks distinct. Do not push or publish without authorization.

## Measurement targets

Track warm focused Rust under 5 s, Flutter under 10 s, incremental Rust under 10 s, profile reset under 2 s and preview update under 3 s. Measure engine opens under 100 ms, shelf of 10,000 under 300 ms and local search under 100 ms. Evaluate application startup under 1.5 s cold and 500 ms warm, 60 and 120 Hz frame budgets, less than 1% jank, idle memory under 150 MB, low idle CPU and sustained-session stability on each real platform.

Investigate ARM64 APK under 35 MB, compressed store download under 25 MB, installed Windows under 60 MB, compressed installer under 30 MB, first web download under 5 MB and standalone server under 20 MB. These are investigation targets. Always report hardware, build, fixture, samples and known limits. Keep measurements from engine, HTTP, CLI, Flutter, physical devices and browser separate.
