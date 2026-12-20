# Boundaries

The Rust application engine is the common entry point for native Flutter, the HTTP server and the standalone CLI. Each feature needs an explicit decision about useful headless operations. Keep data rules, persistence, parsing, network approvals, credential access, job ownership and recovery in Rust. Reuse typed application operations or the approved RPC dispatch. Keep platform UI and OS consent handoffs in their adapters. Terminal parsing, progress, process lifetime and localized rendering belong to the CLI.

The [development roadmap](docs/engineering/productivity-roadmap.md) and [progress log](docs/engineering/progress.md) track delivery. Developer tools own isolated synthetic fixtures, builds, scenarios, benchmark collection and command documentation. They must be absent from production reader binaries. Keep public automation contracts additive and versioned, and verify representative success and failure cases across FFI, HTTP and CLI. Performance-sensitive changes require before and after measurements on comparable fixtures and builds.

The UI depends on a small Dart contract. Native adapters translate generated messages and load the Rust engine. The web adapter calls the same Rust operations through [the local server](docs/web-server.md). Preview fixtures stay separate from production storage. A screen never branches on a platform to decide which records to show.

[Contract verification](docs/engineering/application-contracts.md) maps public Rust operations, wire models, Flutter calls, server exposure and direct CLI calls. Source coverage and executable parity cases have different scopes. An adapter still needs explicit authorization and input bounds. [Android workers](docs/engineering/android-workers.md) provide OS scheduling, power and connectivity constraints. Rust validates the approved library, current owner and source before it mutates the queue. A scheduled backup needs independent local approval.

## One owner per change

| Concern | Owner | Verification |
| --- | --- | --- |
| Typography, controls, adaptive shell | Flutter design system (UI only) | Widget tests, phone and desktop screenshots |
| Selection, navigation, transient view/form state | Flutter feature (UI only) | Test interaction and back navigation |
| File chooser, audio session, WebView handoff, notifications | Platform adapter | Device integration test |
| CLI and headless workflows | Rust application operations and thin terminal adapter | Process exit codes, JSON shape, cancellation, privacy and transport parity |
| Development feedback | Project tooling and isolated developer profiles | Affected checks, full verification, fixture and benchmark compatibility |
| Cross-language data shapes | engine/src/api.rs and app/lib/bridge | Regenerate bindings and run Windows test |
| All business logic, processing, networking, parsing, persistence, WASM sources | Rust engine (`engine/`) | Offline fixtures, real `.wasm` E2E, restart and failure tests |

**Core split:** **Flutter is strictly the UI layer** (adaptive layouts, gestures, navigation, accessibility, RTL, E-Ink, and thin platform bridges). **Rust (`engine/`) owns all business logic and heavy processing**: SQLite persistence (via a pooled connection manager), external Rust WebAssembly source execution (`wasmi`, no JIT), host-side HTTP/cookies/redirects/decompression, HTML/EPUB/PDF/backup parsing, cryptography, and repository installation. NextReader ships with zero hardcoded sources or repositories. Keep generated records, SDK objects and HTTP responses inside the relevant adapter.

A new feature starts with an observable acceptance case. Add a small Dart service method only when the screen needs it. Pass services through constructors. Keep conversion at the adapter edge. Introduce a separate package or state management library only when it removes measured duplication or a real build bottleneck.

## Data flow

1. Request a summary list and retrieve content on demand. Coalesce progress events. Use stable IDs instead of positions and avoid copying chapter bodies in library snapshots.
2. Use Dart futures and Rust worker threads. Show meaningful errors with retry. Avoid disposing a widget while a callback still assumes a mounted context.
3. Persist changes transactionally in the application data directory. Use migrations and keep originals untouched. Test with disposable copies. Isolate network, speech and plugin vendors so they can be replaced behind their existing services.
4. Privileged operations stay with the host. Route source HTTP, storage and WebView requests through explicit policy. Native code installation is a separate compatibility decision. Never treat user-provided packages as trusted.

## Application operations

The same headless functions in `engine/src/api.rs` back native calls and
the [server RPCs](docs/web-server.md#api). Flutter adapters translate the
result into the feature's own view data. The in-memory preview has no
authority over a production library.

| Workflow | Rust owns | Flutter and platform responsibilities |
| --- | --- | --- |
| [Library](docs/library.md) | Shelf ordering, category counts and rules, chapter health scans, book mutations | Viewport requests, selection, progress and repair prompts |
| [Reading](docs/reader.md) | Validating fonts, applying filters and glossary terms, preparing chapter variants | Font registration, layout, local page cache, gestures and text highlighting |
| [Activity](docs/reading-insights.md) | Session checkpoints, goals, badges, reviews, quote storage and export formats | Activity timers, localized labels, dialogs and clipboard |
| [Sources](docs/wasm-sources.md) | Module checks, network grants, session state, [cover previews](docs/cover-preview.md), [comparison](docs/source-comparison.md) and download jobs | Permission prompts, WebView handoff, visible cover requests and job controls |
| [Translation](docs/translation-engine.md) and [speech](docs/speech.md) | Provider requests, translation queue and reuse, bilingual text, synthesis and audio validation | Text-sharing consent, playback, device voice selection and highlighting |
| [Backup](docs/backup.md), sync and [Drive](docs/drive.md) | Archive validation, conflict handling, transfer jobs and protected credentials | Picking a destination, signing in, OS vault access and confirming restore |
| [Tracking](docs/tracking.md) and [Community](docs/community.md) | Account checks, token refresh, provider requests and publication rules | Editing forms, confirmation, navigation and localized error messages |

Use the [engineering roadmap](docs/engineering-roadmap.md) for future
work. The [parity notes](PARITY.md) distinguish tested workflows from
platform and provider gaps.

## Release boundaries

The [core CLI and release tracks](docs/engineering/productivity-roadmap.md#two-active-tracks) share one [capability matrix](docs/engineering/capability-matrix.md). Audit each workflow through the same Rust use case and its actual platform adapters. Keep OS scheduling, permissions, playback sessions and file selection behind platform ports. The engine owns queue state, consent decisions, stale write checks and recovery. Verify background, offline, cancellation and restart behavior on real targets. An adapter that cannot carry out an action must report that limitation to the client.

Keep test launchers, probes, fixtures, playground code and tooling dependencies outside the release entry points. Inspect the packaged contents before signing. Introduce a development tool only for an observed cost, an established regression risk or a verification gap. Document how to repeat the measurement, its observed effect and the ongoing maintenance cost.

Generated files are checked in. Pin the same bridge version in Cargo, Flutter, hooks and the code generator. Keep both lockfiles. Validate a clean Android and Windows build after changing SDKs, plugins, FFI or permissions. Debug artifacts are never release packages. Production signing and publication require separate credentials and authorization.

## Layer and reuse contract

Organize features around user actions. The domain owns invariants and ports, the data layer owns adapters, and presentation owns interaction and rendering. The composition root wires concrete providers. Apply the same dependency direction on both sides of the bridge. A cross-feature capability moves to its nearest shared owner once. For example, changing a title style updates the shelf, results and detail sheet through one token. Changing the SQLite driver touches its repository implementation and wiring.

Use cases coordinate validation, deduplication and persistence. Run blocking Rust operations through asynchronous bridge workers. Keep transactions short and commit the whole user operation or nothing. Use a single writer for a progress stream and cancel obsolete results when a reader or search is replaced. Test rollback and two callers of shared behavior.
