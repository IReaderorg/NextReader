# Headless scenarios

Run a single workflow from a fresh synthetic library, or run the standalone set. Every command uses the typed Rust operations called by the app. No Flutter launch, personal account, installed catalog or running server is required.

```sh
nextreader dev scenario list
nextreader dev scenario run download-and-read
nextreader --json dev scenario run sync-conflict
nextreader --json dev scenario run --all --dry-run
nextreader --json dev scenario run --all
```

The runner seeds one [disposable fixture](fixtures.md) per case. Reopen steps release idle handles and read the same temporary database again. Failed checks stop the run and identify the scenario and stage. Use [the reproduction ID](reproductions.md) to repeat a recorded failure, or run the same case by name. Add `--record` to retain passing cases or `--no-record` to skip capture. The runner reports no chapter content, service payload, credential or local path. `--dry-run` plans the selection without creating a library, reading a module or starting a listener.

## Results

The standard JSON envelope contains `result.scenarios` in execution order. On `list`, `scenarios` contains the 13 standalone cases and `optionalScenarios` describes prerequisites. On `run`, `passed` counts completed cases only. `fixtureVersion` identifies the seed format. For example, an individual run returns this result object.

```json
{"scenarios":["sync-conflict"],"passed":1,"skipped":[],"dryRun":false,"fixtureVersion":1}
```

A default `--all` includes `{"scenario":"source-lifecycle","reason":"fixtureUnavailable"}` in `skipped`. An explicit `source-lifecycle` without a module returns `unavailable` (exit 7). Missing files also return `unavailable`. Rejected manifests and oversized inputs fail with exit 2. A failed state assertion reports `contract` (exit 9) with `error.details.scenario` and `error.details.stage`. Use the global `--timeout` to bound longer runs. Cancellation is cooperative at the engine operation boundaries.

## Workflows

| Case | What it verifies |
| --- | --- |
| `library-roundtrip` | Export and import EPUB, file in a category, read, bookmark and reopen. Removing the filing preserves text and bookmarks. |
| `shelf-selection` | Search, filter unread books, select across a page boundary, bulk mark and undo. |
| `download-and-read` | Recover a prior process's pending jobs, retry a failed chapter, pause, reopen, resume, cancel, queue again and verify offline text and position. Uses synthetic text at the real download checkpoint. |
| `backup-restore` | Reject a truncated archive without losing the library, preview and restore the intact copy, then check deduplication and a bookmark. |
| `backup-recovery` | Preview and apply a historical Kotlin backup, preserve unavailable text, inject a broken output stream after the header, confirm staging cleanup and verify a fresh archive. |
| `source-replacement` | Preview, apply, reject a stale refresh and undo a reviewed source replacement while retaining saved reading state. |
| `reader-annotations` | Read a long chapter, save a scroll position, highlight, note and bookmark, then reopen. |
| `reader-settings` | Save a reading size and book-specific replacement in a Persian and Arabic fixture. Reject stale edits and restore original text after a reset. |
| `translation-reopen` | Apply glossary terms, save and reopen the translation, revise the original and detect the stale translation. |
| `translation-retry` | Require approval, fail a local provider request with HTTP 504, retry the same queued job and reopen its complete translation. |
| `sync-conflict` | Accept a concurrent remote progress edit, reject a stale choice and recheck position after reopening. |
| `sync-reconnect` | Edit offline. Require fresh selection after login, handle HTTP 401 and reauthentication, interrupt a pull, preserve the queue, retry once, sign out and verify local progress. |
| `speech-session` | Check UTF-16 boundaries and consent, validate speech audio, cancel a live request, reject its replay and resume from a saved position with the next chapter. |
| `source-lifecycle` | Opt in to a compiled module. Test approval, failed updates, search and linking, disable and remove while queued, reinstall, fetch and save actual chapter text, then remove and reopen offline. |

Provider scenarios use [the simulation handlers](services.md) on ephemeral IPv4 loopback listeners. Each scenario closes its own listener and joins its worker. No persistent service is started. Translation uses the immediate `gateway-timeout` preset. The engine classifies HTTP 504 as an unavailable gateway. A client socket deadline is a distinct transport failure. Use a client deadline below 20 seconds against `timeout` to exercise that condition separately.

## Optional compiled source

From the repository root, build the existing test-only Rust fixture. When using a custom Cargo target directory, pass the corresponding artifact path.

```sh
cargo build --manifest-path engine/source_examples/fixture_novel/Cargo.toml --target wasm32-unknown-unknown --release --locked
nextreader dev scenario run source-lifecycle --fixture-wasm engine/source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm
nextreader --json dev scenario run --all --fixture-wasm engine/source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm
```

Use your build of `fixture_novel`. The CLI reads at most 8 MiB from the supplied regular file and inspects the manifest without network access. The fixture identity, version, language and declared synthetic origin are checked before installation. Those checks do not authenticate an unfamiliar binary. The installer verifies the digest against the selected bytes. The local test policy permits only the new listener's origin. The declared test address supplies stable HTTPS keys for library records. The production source policy remains unchanged.

## Complementary checks

The headless results cover durable state, protocol and sandbox behavior. Run the existing integration suites for behavior owned by a worker, Flutter or the operating system.

| Boundary | Checks |
| --- | --- |
| In-flight download races | `engine/src/data/downloads/worker/tests.rs` exercises revocation and stale checkpoints in `source_revocation_cancels_host_and_blocks_late_checkpoint`, and the live worker in `compiled_source_reads_local_http_and_worker_checkpoints_text_offline`. |
| Provider and sync failures | `engine/tests/translation_service.rs` covers real HTTP, checkpoint reuse and cancellation. `engine/src/data/community/tests/account.rs` covers competing token refresh and logout. `engine/src/data/cloud_sync/tests.rs` checks account changes and signed requests. |
| Reading and rendering | `app/test/reader/infinite_reader_test.dart`, `chapter_interaction_test.dart` and `reader_appearance_test.dart` cover scrolling, interactions and layout. Verify actual RTL rendering on the target device. |
| Playback and interruptions | `app/test/speech/playback_test.dart`, `chapter_navigation_test.dart`, `listening_lifecycle_test.dart` and `web_server_playback_test.dart` exercise pause, resume, transitions, lifecycle and the web player. Android's `PlaybackSessionTest.kt`, `SpeechQueueTest.kt` and `FocusPolicyTest.kt` cover service state and audio focus. |
| Live app and bridge | `app/integration_test/library_test.dart` includes reader, speech, download, cloud and translation cases. Verify Android interruption and background playback on the device, and run the Windows-backed web app for the browser workflow. |

Build the fixture first. Run these focused checks from the repository root.

```sh
cargo test --manifest-path engine/Cargo.toml --locked -p nextreader_cli --test dev --test services --jobs 2
cargo test --manifest-path engine/Cargo.toml --locked -p nextreader_engine --lib data::downloads::worker
cargo test --manifest-path engine/Cargo.toml --locked -p nextreader_engine --test translation_service
```
