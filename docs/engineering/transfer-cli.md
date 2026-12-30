# Moving books and recovering a library

The CLI uses the same book parsers, chapter health checks, portable backup format and legacy restore planner as the application. In automatic mode it uses the registered local server for the selected data directory when available. `--mode server` requires that instance. `--mode local` runs the operations in process under the profile’s ownership rules.

## Import and export

```sh
omnira import book.epub --dry-run
omnira import book.epub --json
omnira import document.pdf
omnira import story.md
omnira export --book 42 --format epub --output chapter-collection.epub
omnira export --book 42 --no-cover --no-toc --numbered-chapters --relaxed-spacing --output sample.epub
omnira export --book 42 --font-family sans-serif --font-size 18 --heading-percent 140 --paragraph-spacing 75 --output styled.epub
omnira export --book 42 --chapter 2,5 --translated --output selection.epub --dry-run --json
omnira export --book 42 --chapter 2,5 --translated --output selection.epub --preview-id REVIEW_ID
omnira health scan --book 42 --json
omnira health scan --all --page-size 20 --json
```

- Import accepts EPUB, CBZ, PDF, TXT and Markdown. Text and Markdown use UTF-8 or UTF-16 with a byte order mark. Both the original and decoded text must fit within 32 MiB. A dry run parses the document and validates its content identity. The result gives the chapter count. An actual import also returns the book ID. Repeating an identical import reuses the same book.
- EPUB chapters use the first visible heading in the body, excluding navigation and hidden elements. A visible heading over 4,096 UTF-8 bytes stays in the body and the document title or a chapter number supplies the label. Numbered export refuses a prefix that would exceed the limit. Title and author share a 16 KiB budget with the shelf. Correcting a previously hidden or misread title can change the file's content identity. A reimport can then add a separate book. The original book keeps its text, progress and bookmarks.
- Export uses the whole book by default. Every included chapter must be available offline. The default destination is `book-42.epub` for book 42. A dry run checks the destination, library access and chapter availability. Only the actual export generates and validates the EPUB archive.
- For a selection, give 1 to 10,000 distinct one-based chapter numbers with `--chapter`. Repeat the flag or separate numbers with commas. Chapters export in book order. Run with `--dry-run` to see only `chapters`, `images`, `language` and `previewId`. Repeat the selection with `--preview-id` and replace `REVIEW_ID` with that value. A stale selection needs a fresh preview. An older server that lacks selected export rejects the write.
- Selected chapters include their illustrations by default. Use `--text-only` to omit them where chapter text is available. The cover has its own `--no-cover` flag. `--translated` uses text only and requires a saved translation in the same target language for each selected chapter. Export never contacts a translation provider.
- For a whole book or selection, any typography flag enables styling. `--font-family` accepts `serif` (default), `sans-serif` or `monospace`. `--font-size` takes 10–32 pixels (default 16), `--heading-percent` takes 100–250 (default 150), and `--paragraph-spacing` takes 0–250 hundredths of an em (default 100). A value of 75 gives 0.75 em. Omit `--relaxed-spacing` when using these flags. Older servers reject styled exports.
- Export follows the same options as the reader. Include the stored cover and a separate contents page by default. Use `--no-cover` or `--no-toc` to omit them. The [EPUB 2 package](https://idpf.org/epub/20/spec/OPF_2.0_latest.htm) always has an NCX navigation index. `--numbered-chapters` changes the exported headings and index labels. `--relaxed-spacing` adds paragraph styles. The original book stays unchanged. Existing clients calling `export_book` receive the original format.
- Health scans read downloaded text in engine-managed pages. Missing chapters are counted separately. The report includes total issues, repairable issues and up to `--page-size` findings identified by book ID, zero-based chapter index and reason. `truncated` indicates more findings. The scan never downloads or repairs chapters. Retry after concurrent chapter changes if it reports a conflict.

## Archive workflow

```sh
omnira backup create --output library.nrb
omnira backup create --no-covers --output compact.nrb
omnira library export --no-covers --output portable.nrb
omnira backup inspect library.nrb --json
omnira backup preview library.nrb --json
# After reviewing the counts and warnings, set PREVIEW_ID to result.previewId.
omnira backup restore library.nrb --preview-id "$PREVIEW_ID" --dry-run --json
omnira backup restore library.nrb --preview-id "$PREVIEW_ID" --yes --json
```

Create defaults to `backup.nrb` and uses the library’s saved cover preference. New libraries include covers. Use `--no-covers` to skip covers in one archive. This preserves the saved preference, original images and source links. An older server rejects that option. A dry run checks the library and destination without writing a snapshot.

Chapter illustrations remain part of the book even with covers disabled. Local EPUB import accepts visible, declared PNG and JPEG illustrations. Export embeds normalized PNGs in reading order. An archive with illustrations needs a reader supporting backup version 14. Pending chapter history alone needs version 13. Simpler archives keep the earlier format they need. Check the preview before restoring.

Inspection checks the archive against an empty in-memory library. A preview uses the selected library’s existing state, so it can identify duplicates. On a missing library, preview uses the same empty-library plan as inspection. Restore with `--dry-run` returns the preview and leaves the target unchanged.

A restore requires `--yes`. The current app also binds confirmation to a preview. Use `--preview-id` for the same safeguard in the CLI. The engine verifies the exact archive input, format, destination and relevant collections before initializing a profile. It checks again under the write transaction before merging. A changed archive, edited or deleted quote, or change in another record in a guarded collection can return `conflict` with exit 5. Review a new preview before retrying. Normal reading progress can continue when it does not affect the merge.

The preview ID is an opaque 64-character fingerprint. Keep it with the local report. It grants no access. Each check can scan up to 1,000,000 rows and 256 MiB of values, with a 32 MiB cap per original chapter needed to match a translation. Large collections can exceed this budget. Review can be conservative if another item in the same collection changes. File aliases can require another preview. Separate archive size and expansion limits still apply.

Older clients and `backup restore --yes` without an ID retain transactional re-planning at apply time. A changed library can change that result. Restoring an unchanged archive preserves stable book identities. Existing archives and schema versions are unchanged.

Keep the `.nrb` extension for portable Omnira archives. Other file extensions select the existing IReader compatibility parser, which recognizes supported protobuf, gzip and ZIP backups. Legacy metadata may describe chapters for which no offline text was saved. The report identifies those gaps and unsupported fields. The importer never executes archived plugins.

## Recover missing IReader text

For an existing [IReader import](../legacy-import.md#recovering-missing-offline-text),
use a copy of the archive containing offline text. Run the dry run in the
same profile as the eventual write.

```sh
omnira backup recover-missing complete.gz --dry-run --json
# Check result.books and result.chapters, then set TEXT_ID to result.previewId.
omnira backup recover-missing complete.gz --preview-id "$TEXT_ID" --yes --json
```

To recover a subset, request the eligible archive slots first. Include
`--include-names` only in a private local terminal. For a long list use
`--page-size` and the returned `nextOffset` as `--offset`.

```sh
omnira --mode local backup recover-missing complete.gz --dry-run --choices --include-names --json
# Use the returned previewId and only the slots you reviewed.
omnira backup recover-missing complete.gz --slot 0 --slot 2 --preview-id "$CHOICES_ID" --dry-run
omnira backup recover-missing complete.gz --slot 0 --slot 2 --preview-id "$CHOICES_ID" --yes
```

Slot numbers are specific to one archive and may have gaps. Selected
and whole-library recovery IDs are separate.

The counts include only existing, unavailable, empty chapters in unmigrated
books identified by the original source, book and chapter keys. Books with
download jobs are skipped. A zero-count review is safe to stop. Applying
requires an existing library and both flags. An ordinary restore ID, another
profile's review, different input or changed matches produce `conflict`
(exit 5). A malformed ID or an IReader archive with skipped pages is invalid
(exit 2). The command never falls back to unchecked restore.
The result reports counts, input size and whether any text was applied.
Only the initial review returns the opaque ID. Progress and bookmarks may
change independently. The final transaction rechecks the exact selection.

## Recover missing text from an Omnira backup

Keep the `.nrb` extension. By default this operation fills empty, unavailable chapter
text in selected books when the linked source or original IReader book and
chapter identities still match. It skips replacements, images and books with
download jobs. Existing text, metadata and the download queue stay unchanged.

```sh
omnira backup recover-missing library.nrb --dry-run --choices --json
# Set CHOICES_ID to result.previewId. Replace 0 and 2 with reviewed slot numbers.
omnira backup recover-missing library.nrb --slot 0 --slot 2 --preview-id "$CHOICES_ID" --dry-run --json
omnira backup recover-missing library.nrb --slot 0 --slot 2 --preview-id "$CHOICES_ID" --yes --json
```

Each choice shows a slot and a chapter count. For private viewing, add
`--mode local --include-names` to the first command to see titles and authors.
For another page, repeat the choices command with `--offset` set to
`result.nextOffset` and pass the same `--preview-id`. Slots range from 0 to
9,999 and can have gaps. If there are no eligible books, stop here.

Portable recovery always requires an explicit selection to write. Repeat
`--slot` once per chosen book and supply both `--preview-id` and `--yes`.
Use the same file and profile for every step. A conflict requires a new
review. Older servers reject this operation. There is no fallback to a
full restore or whole-library recovery.

## Recover illustrated chapters from an Omnira backup

Use `--illustrated` on every step for a separate review of missing illustrated
chapters. Only unambiguous linked books with exact source, book and chapter
matches qualify. The `books` and `chapters` totals cover only that review.
Use `--mode local --include-names` with `--choices` to see private names.
Text recovery IDs and legacy backups are ineligible.

```sh
omnira backup recover-missing library.nrb --illustrated --dry-run --choices --json
# Use the returned previewId and a reviewed slot.
omnira backup recover-missing library.nrb --illustrated --slot 2 --preview-id "$ILLUSTRATED_ID" --dry-run --json
omnira backup recover-missing library.nrb --illustrated --slot 2 --preview-id "$ILLUSTRATED_ID" --yes --json
```

## When the application cannot open

1. Run `omnira recovery inspect --json` for a read-only integrity check. Check the reported database status before attempting a restore. A lock, active writer or incompatible schema requires separate attention.
2. Preserve the affected data directory, including SQLite sidecar files. Close any process using it before making a filesystem copy. Keep the original unchanged if the database is damaged or inconsistent.
3. Validate a known backup with `omnira backup inspect library.nrb`.
4. Preview in a **new data directory** and check the counts. Apply only after reviewing the plan.

```sh
omnira --data-dir ./recovered backup preview library.nrb --json
# Review this destination and use its own preview ID.
omnira --data-dir ./recovered backup restore library.nrb --preview-id "$RECOVERY_PREVIEW_ID" --yes
omnira --data-dir ./recovered database verify
omnira --data-dir ./recovered health scan --all
```

`canRestoreHere` describes the database condition. Profile ownership, application locks, disk space and archive validation still apply. Recovery inspection does not repair databases or reset credentials. Portable backups contain private reading material. Keep them in protected storage.

## File handling and limits

An existing destination must pass the engine's read-only SQLite checks before restore. They run again under the write lock, including checks for missing chapter ordinals. If the check times out or the database exceeds the check budget, keep the original intact and inspect a safe copy. The limit error uses exit 2. A backup carrying download jobs must also obtain the download owner's permission to change the queue. An active external owner can return `busy`. A successful change cancels any obsolete fetch after commit.

The SQLite reader checks cover and chapter sizes before loading those bytes. The EPUB writer enforces its expansion budget while escaping the chapter and constructing both indexes. Failed publication removes only the staging file and omits operating system diagnostics from terminal output.

The managed database is initialized in private staging storage, checkpointed and closed before publication without replacement. A damaged or empty database, an orphaned journal or an unexpected file type blocks initialization. Preserve the database and all sidecar files for recovery. Never remove a journal to make a failed startup appear successful.

Browser uploads use a bounded JSON envelope or a negotiated binary frame for supported files over 256 KiB. The supplied name selects a format and title. It cannot name a temporary directory. Confirmation sends the selected bytes again. The engine checks them against the preview before applying. The browser can hold both the input file and request in memory.

Use an existing destination directory and a fresh output filename. The CLI refuses to replace an existing file. Both modes use a private, random transfer directory in the selected profile. The verified loopback RPC carries an opaque identifier, request metadata and compact results. The server resolves only the fixed payload under that profile. A book’s basename supplies fallback title metadata.

The CLI copies in 128 KiB chunks. It checks sizes and cancellation during transfer and publishes a complete destination atomically. An interrupted copy discards the temporary payload. If a timeout occurs after a write was submitted, check the library or repeat preview before retrying. An in-progress engine transaction can finish independently of the caller. A forced process termination can leave an orphaned temporary directory. The CLI never sweeps arbitrary directories.

The engine limits EPUB input and Omnira backups to 128 MiB each, PDF and plain text to 32 MiB each, EPUB expansion to 96 MiB and native backup expansion to 160 MiB. File-based IReader and LNReader imports accept up to 2 GiB, with separate limits of 4 GiB for expanded content, 96 MiB for metadata, 10,000 books and 100,000 chapters. Chapter bodies use temporary storage. Leave room for the selected file, expanded data and SQLite transaction. Preview and apply each check the full archive. The file exchange avoids sending entire archives as JSON.

## Verification

Run the focused checks from the repository root. Tests use synthetic data, temporary profiles and an ephemeral loopback server.

```sh
cargo test --manifest-path engine/Cargo.toml --locked -p omnira_cli --test transfer --jobs 2
cargo test --manifest-path engine/Cargo.toml --locked -p omnira_cli --bin omnira --jobs 2 transfer
cargo test --manifest-path engine/Cargo.toml --locked -p omnira_server --lib --jobs 2 terminal::transfer
```
