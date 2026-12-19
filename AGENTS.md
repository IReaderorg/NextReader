# NextReader

This is the independent Flutter + Rust project. Use README.md for launch commands, ARCHITECTURE.md for ownership, DESIGN.md for product intent and PARITY.md for migration coverage. The sibling IReader project is a read-only reference. Keep its working tree, app IDs, data and signing keys separate.

## Reference and parity

- Preserve the original IReader UI, fonts, screen structure, workflows and behavior unless a user requests a change. Keep NextReader branding and package identity. Trace the active screen and its actual default preferences first. Consult `docs/ireader-ui-reference/` (screenshots + `README.md` index) when designing or updating UI screens, components, sheets, and themes. Record differences in PARITY.md. Never mark a feature complete merely because a route, setting or index entry exists.
- Use the checked-in dependency locks and official Pub registry. Run tool/dev.ps1 for consistent SDK setup. Keep user-specific mirrors and machine paths outside the repository.

## Development loop

- Check git status and preserve unrelated changes. Choose one observable workflow. Write a failing behavior test, implement the smallest complete change, then verify it. Record user-visible limitations.
- Prefer the web preview and targeted widget tests for design. Use Windows for native engine work. Run Android for service, permissions, files, lifecycle, device rendering and milestone verification. Never claim phone verification from a web screenshot.
- **Windows-backed web server (`nextreader-server`) for full-app testing & debugging:** Always run and verify end-to-end UI + engine flows through `./tool/dev.ps1 serve` (`nextreader_server --headless` serving `app/build/web` backed by the real Rust engine, SQLite database, and `wasmi` source host on Windows; and `./tool/dev.ps1 app` for native WebView2 window + Cloudflare/WAF challenge verification). Keep the web-server mode feature-complete so it behaves like a real Windows app (library persistence, imports/exports, backup & restore, annotations/search, statistics, migration, custom typography fonts, download queue persistence, Argon2id lock & secure vault, tracking, and external `.wasm` sources). Whenever a feature or engine endpoint is added or changed, make sure it works through `nextreader-server` and the web UI, run all automated tests (`cargo test`, `flutter test`, `http_api_test`), and visually/interactively verify the live UI in the browser against the server.
- **Never modify the sibling IReader reference project:** Work only in `NextReader` and `nextreader-sources`; treat IReader strictly as read-only reference.
- **Do not add new sources for now:** Do not create or port additional sources in `nextreader-sources` or `NextReader` unless the user explicitly requests new sources; focus on core NextReader app and engine feature parity.
- Keep every visible production action functional. No invented library records, inert buttons, mocked purchases or placeholder destinations in production. Keep preview and test data separate from real storage.
- Centralize type, color, spacing, motion and interaction defaults. Test narrow phones, large text, dark mode, keyboard navigation and right-to-left behavior. Use existing controls before adding dependencies.
- **Strict Flutter vs. Rust ownership:** Use **Flutter (Dart) strictly for UI, layout, interaction, transient view state, and thin native platform bridges** (file picker, TTS/audio session, WebView challenge handoff). Put **all business logic, data processing, persistence, networking, HTML/document parsing, cryptography, and external WASM source execution in Rust (`engine/`)**. Do not add new scraping, parsing, or heavy processing logic in Dart. No per-frame FFI, synchronous file or database work in build methods, UI imports in the engine, or generated binding types in screens. Never read or hand-edit generated bridge files (`engine/src/frb_generated.rs`, `app/lib/bridge/generated/frb_generated*.dart`); edit `engine/src/api.rs` and regenerate via `./tool/dev.ps1 generate`.
- External books and sources are untrusted. Bound archive expansion, IO and execution. Preserve source identifiers. Never hardcode external novel sources or repository URLs in the app binary; all sources are external Rust-compiled WebAssembly (`.wasm`) modules executed via `wasmi`. Never load legacy plugin code as part of a backup import. Pair synthetic unit tests with real end-to-end verification (compiled `.wasm` execution against a real HTTP server or device). Test malformed inputs, interruption and retry.
- **Commit at every verified milestone:** Keep changes reviewable and create a clean local commit as soon as a milestone is complete and all relevant checks pass (`cargo fmt --check`, `cargo test`, `cargo clippy -- -D warnings`, `dart format`, `flutter analyze`, `flutter test`). Never commit local databases, credentials, personal device IDs, local paths, build outputs or keys. Push only when explicitly authorized. Never force-push shared branches.

## Local skills

Use the relevant guide under .agents/skills. Each has its own SKILL.md.
- nextreader-flutter for layout, interactions and fast visual feedback.
- nextreader-engine for persistence, imports, sources and application behavior.
- nextreader-bridge for Dart/Rust contracts and cross-platform packaging.

## Replaceable dependencies, shared controls and localization

These rules apply to every contributor and delegated agent. Include them when handing off work and check them in review.

- Put a replaceable library or service behind one focused project-owned adapter. Expose the operation the application needs through a function, repository or use case. Keep vendor types, configuration, retry policy and error translation inside its owner. Reuse that owner at every call site so a fix or replacement has one home.
- Choose dependencies for the actual workload. Check maintenance, correctness, safety, license, native and web support, runtime cost and bundle size. Replace an existing library when tests, benchmarks or a concrete compatibility issue show a meaningful improvement. Verify callers, remove obsolete dependencies and update the locks. Keep the smallest abstraction that isolates a real decision. Skip pass-through wrappers around stable language and framework primitives.
- Use the design system and feature controls for repeated Flutter interactions and third-party widgets. Centralize styling, semantics, accessibility, loading and error behavior where they are shared. A screen should supply data, callbacks and localized labels. Simple layout primitives can stay inline.
- All app-authored UI text must use the existing `AppStrings` localization system through `context.l10n`. This includes hints, validation, dialogs, notifications, tooltips, accessibility labels, empty states, errors and actions. Reuse typed messages. Add missing messages in the localization layer with placeholders, plurals and an English fallback. Resolve them at render time and test a non-English locale. Never display a raw exception or construct translated sentences from fragments. Preserve user text, book contents and source-provided names as data.
- Keep failures easy to trace. Preserve the cause and operation at adapter boundaries, keep secrets and private content out of diagnostics, and test observable behavior through representative callers.

## Reuse, layers and workers

- Find the owner before adding code. Search the design system, feature controls, domain operations, repositories and adapters. Change the owner and verify representative callers. Delete superseded copies. Avoid wrappers that only rename another wrapper.
- Apply atomic design. Semantic tokens feed reusable primitives, then composed controls, feature sections and screens. Screens supply state, slots and navigation. Centralize accessibility, RTL, touch feedback, E-Ink, layout breakpoints and animation rules. A style change should require one edit.
- Domain contains pure entities, repository contracts and use cases. No Flutter, database, networking, platform or generated bridge imports there. Presentation calls use cases or domain ports. Data implements ports and isolates file formats, vendors, wire types and storage. Bind concrete implementations only in composition roots. A use case owns a meaningful operation, never an empty forwarding layer.
- Run expensive parsing, imports, search and network processing on bounded workers. Use cancellation, progress and retry. Avoid blocking the main isolate. Background Android playback belongs to a lifecycle-aware native service.
- Make writes atomic. Use transactions, stable unique keys and safe rollback. Serialize competing updates and discard stale results. Prefer explicit ownership over shared mutable state. Use atomic primitives only for small cross-thread state such as cancellation.
- Develop independent migrations in parallel when useful. Assign separate files or worktrees and one owner for shared contracts, schema versions and generated code. Never overwrite another worker's changes. Run focused tests per change and the full native and web checks on the integrated result. Commit coherent, verified milestones.

## Long-term engineering rules

Use [the engineering roadmap](docs/engineering-roadmap.md) to plan related work. Apply the following rules to the paths a change affects. Include them in agent handoffs and reviews.

- Keep the application API usable by headless Rust callers. Version public contracts and persisted formats. Prefer additive changes, define handling for older clients and unknown values, and exercise the same success and error cases through native and server adapters. Keep requests coarse and responses bounded. Page lists and stream large files.
- Treat the local library as authoritative. Offline use, signing out, changing providers and failed sync must preserve local edits. Keep stable identities and test progress, marks, notes and history across source replacement. Require explicit consent for sending private content. Cloud, AI and crash reporting stay optional.
- Test schema and archive changes against earlier fixtures, invalid input, interrupted writes, reopen and repeat migration. Verify restore previews agree with apply. Keep recoverable data on failure, provide a clear recovery path and never silently recreate a damaged database. Retain compatibility with documented exports.
- Prioritize interactive reads over background work. Persist resumable jobs with idempotent checkpoints. Bound retries with backoff and cancellation. Share resource policies across devices for worker limits, byte budgets, cache keys, invalidation and eviction. Never evict durable user data as a cache.
- Use stable error codes and localized messages. Correlate operations across UI, bridge, workers and storage with opaque IDs. Record timings, counts and outcomes without secrets, book content, personal identifiers or device paths. Review diagnostic exports for redaction and obtain consent before sharing.
- Isolate external sources by version, permissions, resource and rate limits. Check compatibility and integrity before activation. Test failures and rollback with the previous working version. Keep local books accessible if a provider or source fails.
- Add repeatable checks where a regression could recur. Cover dependency direction, UI localization, the two bridge transports, historical data, accessibility and performance. Measure representative workloads before removing an implementation. Record fixture, build mode, payload, timings and known limits. Keep tests deterministic and explain any exceptions.
- Run `python -B tool/architecture.py` before committing Flutter changes. Use `--base <commit>` for a branch review. It checks changed imports and direct UI literals against the base. Review indirect labels, application logic and shared component choices manually. Run `python -B tool/l10n/import_catalog.py --local-only --check` after updating the catalogs.
- For risky rollouts, use a reversible switch with a safe local default, owner and removal condition. Avoid speculative layers, duplicate Dart and Rust logic, and feature flags with no concrete rollout need.
