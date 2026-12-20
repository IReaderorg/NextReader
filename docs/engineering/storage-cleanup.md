# Review and remove downloaded chapters

Open **More → Storage** or **Settings → Storage** to see how many chapters are available offline. The summary covers the entire library. Book rows load in pages of up to 128, sorted by offline count and then book ID. **Rescan library** starts a fresh snapshot.

The cleanup action reviews read downloads across the library. A book menu also offers removal of all its verified downloads, including unread chapters. The confirmation shows a fresh count. Canceling keeps the library unchanged.

Local files, historical IReader chapters, pending downloads and chapters without a source mapping are protected. A restored chapter stays protected even after a source change assigns a URL to it. Later chapters added by the linked source can still qualify. Historical positions remain protected if their text is downloaded again because the database cannot distinguish the two versions. The summary counts protected chapters separately.

Cleanup clears only the approved offline text and availability flags. It keeps book entries, bookmarks, notes, reading progress, history and source links. It does not check network connectivity or source availability. A source may later stop serving a chapter. Review the selection and keep a backup if this matters to you. SQLite may reuse the freed space internally before the database file shrinks.

## CLI

Use the selected local library or its verified running server. These examples show the commands in order. Substitute the current book ID, cursor and preview ID from your own results.

```text
nextreader --json --page-size 32 storage list
nextreader --json storage list --cursor <nextCursor>
nextreader --json storage preview
nextreader --json storage cleanup --dry-run
nextreader storage cleanup --preview-id <previewId> --yes
```

For one book, use the same options on preview and confirmation. Omit `--all` for read downloads only.

```text
nextreader --json storage preview --book 42 --all
nextreader storage cleanup --book 42 --all --preview-id <previewId> --yes
```

The list includes offline and total chapters even for unlinked books. `reclaimable` counts read downloads. Each row has `removable` and `readRemovable` for its two actions. A null `nextCursor` ends pagination. Start a new list on a conflict. A preview ID describes one selection. It grants no permissions and belongs only in the review workflow. A successful write returns `removed`.

## Safety and limits

The native bridge, HTTP client and CLI call the same Rust operations. Older clients can continue using their existing chapter actions. Storage cleanup itself needs no new source installation or database field.

* `storage_list` reads counts through covering chapter indexes in one SQLite snapshot, then hydrates only the requested page. Its cursor detects changed ordering, counts, link identities and revisions. It never includes chapter text or source URLs.
* `storage_preview` validates the source and chapter origins. It reads one eligible body at a time and hashes the scope, book identity, book and chapter titles, source revision, chapter positions, URLs, read flags and exact text. Reading progress and unrelated books do not invalidate a single-book preview.
* `storage_cleanup` recomputes that selection under an immediate write transaction. A mismatch fails as `downloads.stale`. The update checks the affected count and respects the existing queue ownership guard. An interruption or database error rolls back all affected books. Preview the current state before retrying an interrupted operation.
* Each review is limited to 100,000 eligible chapters, 512 MiB of chapter titles, URLs and bodies combined, and the engine's 8 MiB per-download limit. For a larger selection, choose one book or individual chapters. Ambiguous source mappings, malformed text and incomplete legacy schema fail closed.

## Verification

Run the focused checks from `engine/` after regenerating the native and web adapters.

```text
cargo test --locked --offline --jobs 2 -p nextreader_engine --test storage
cargo test --locked --offline --jobs 2 -p nextreader_engine --lib downloads::storage
cargo test --locked --offline --jobs 2 -p nextreader_server --lib storage_cleanup
cargo test --locked --offline --jobs 2 -p nextreader_cli --test catalog storage
```

From `app/`, run `flutter test --no-pub test/l10n/storage_hub_test.dart test/bridge/http_api_test.dart`. The tests cover Spanish feedback, a narrow RTL session, cancellation, stale selection and paging without per-book content calls.

The 500-book test fixes the page limit at 128 and checks complete, distinct results over four calls. The previous scan requested all books, linked IDs and the contents of every book, totaling 502 bridge calls. The new first page needs one call. The count excludes cover rendering, queue polling and review actions. Each additional page repeats the metadata scan to verify its cursor.

A schema 24 in-memory SQL comparison on SQLite 3.50.4 used 500 synthetic books, 48 chapters each, 4 KiB per available body, and 4,750 reclaimable read chapters. The median of ten paired runs with alternating order was 42.56 ms for the previous SQL reads and 8.56 ms for the new aggregate with the pending-download guard. These measurements exclude Rust validation and hydration, transport, rendering, disk sync and commit. Use the call counts as the deterministic regression check.

## Repair an offline chapter

Open a linked book's chapter health report. A flagged chapter can be repaired only if the engine can identify its source mapping and exact offline copy. A restored IReader chapter stays protected after relinking. Keep the existing copy while a replacement is queued or retried. A verified replacement preserves progress, read state, notes and bookmarks. The engine rejects another error page, unreadable content or a suspiciously short response. Legitimate short chapters may need to stay as they are.

The app queues eligible findings together. A repair checks at most 32 MiB of old text per admission and never displaces a pending job for the same book. Finish or cancel that job first. If the copy changes, review the new report before trying again.

For one chapter from the terminal, use one-based chapter numbers. The review only examines the current offline copy. Confirmation rechecks the exact text, source permissions and queue capacity. It records a paused replacement. The last command starts the download with explicit network consent.

```text
nextreader --json health repair --book 42 --chapter 2 --dry-run
nextreader --json health repair --book 42 --chapter 2 --preview-id <previewId> --yes
nextreader download resume --book 42 --wait --consent
```

A successful preview includes the issue reason and an opaque review ID. Keep that ID out of logs. A stale selection or conflicting job returns a conflict. Canceling a repair leaves the original chapter readable. Bulk storage cleanup skips chapters with pending repairs, including repairs created after an earlier review.

Schema 24 adds a nullable repair fingerprint on pending downloads and a checkpoint for body edits. A portable backup keeps offline content and ordinary queued downloads. It omits repair fingerprints and the authority to overwrite a local copy. Older clients without a review ID cannot initiate repair through the new operation. Back up the library before updating because earlier engines cannot open a newer database.
