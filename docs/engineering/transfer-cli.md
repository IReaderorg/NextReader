# Moving books and recovering a library

The CLI uses the same book parsers, chapter health checks, portable backup format and legacy restore planner as the application. In automatic mode it uses the registered local server for the selected data directory when available. `--mode server` requires that instance. `--mode local` runs the operations in process under the profile’s ownership rules.

## Import and export

```sh
nextreader import book.epub --dry-run
nextreader import book.epub --json
nextreader import document.pdf
nextreader import story.md
nextreader export --book 42 --format epub --output chapter-collection.epub
nextreader export --book 42 --no-cover --no-toc --numbered-chapters --relaxed-spacing --output sample.epub
nextreader health scan --book 42 --json
nextreader health scan --all --page-size 20 --json
```

- Import accepts EPUB, PDF, UTF-8 TXT and Markdown. A dry run parses the document and validates its content identity. The result gives the chapter count. An actual import also returns the book ID. Repeating an identical import reuses the same book.
- Export requires all chapters to be available offline. The default destination is `book-42.epub` for book 42. A dry run checks the destination, library access and chapter availability. Only the actual export generates and validates the EPUB archive.
- Export follows the same options as the reader. Include the stored cover and a separate contents page by default. Use `--no-cover` or `--no-toc` to omit them. The [EPUB 2 package](https://idpf.org/epub/20/spec/OPF_2.0_latest.htm) always has an NCX navigation index. `--numbered-chapters` changes the exported headings and index labels. `--relaxed-spacing` adds paragraph styles. The original book stays unchanged. Existing clients calling `export_book` receive the original format.
- Health scans read downloaded text in engine-managed pages. Missing chapters are counted separately. The report includes total issues, repairable issues and up to `--page-size` findings identified by book ID, zero-based chapter index and reason. `truncated` indicates more findings. The scan never downloads or repairs chapters. Retry after concurrent chapter changes if it reports a conflict.

## Archive workflow

```sh
nextreader backup create --output library.nrb
nextreader backup inspect library.nrb --json
nextreader backup preview library.nrb --json
nextreader backup restore library.nrb --dry-run --json
nextreader backup restore library.nrb --yes --json
```

Create defaults to `backup.nrb`. A dry run checks the library and destination without writing a snapshot. Inspection checks the archive against an empty in-memory library. A preview uses the selected library’s existing state, so it can identify duplicates. On a missing library, preview uses the same empty-library plan as inspection. Restore with `--dry-run` returns the preview and leaves the target unchanged.

A restore requires `--yes` and merges records in a transaction. The engine recalculates the merge at apply time. If the archive and library stay unchanged, the returned `report` should match preview, including its warnings. Check the final report if another client has changed the library in the meantime. Restoring a second time preserves stable book identities.

Keep the `.nrb` extension for portable NextReader archives. Other file extensions select the existing IReader compatibility parser, which recognizes supported protobuf, gzip and ZIP backups. Legacy metadata may describe chapters for which no offline text was saved. The report identifies those gaps and unsupported fields. The importer never executes archived plugins.

## When the application cannot open

1. Run `nextreader recovery inspect --json` for a read-only integrity check. Check the reported database status before attempting a restore. A lock, active writer or incompatible schema requires separate attention.
2. Preserve the affected data directory, including SQLite sidecar files. Close any process using it before making a filesystem copy. Keep the original unchanged if the database is damaged or inconsistent.
3. Validate a known backup with `nextreader backup inspect library.nrb`.
4. Preview in a **new data directory** and check the counts. Apply only after reviewing the plan.

```sh
nextreader --data-dir ./recovered backup preview library.nrb
nextreader --data-dir ./recovered backup restore library.nrb --yes
nextreader --data-dir ./recovered database verify
nextreader --data-dir ./recovered health scan --all
```

`canRestoreHere` describes the database condition. Profile ownership, application locks, disk space and archive validation still apply. Recovery inspection does not repair databases or reset credentials. Portable backups contain private reading material. Keep them in protected storage.

## File handling and limits

Use an existing destination directory and a fresh output filename. The CLI refuses to replace an existing file. Both modes use a private, random transfer directory in the selected profile. The verified loopback RPC carries an opaque identifier, request metadata and compact results. The server resolves only the fixed payload under that profile. A book’s basename supplies fallback title metadata.

The CLI copies in 128 KiB chunks. It checks sizes and cancellation during transfer and publishes a complete destination atomically. An interrupted copy discards the temporary payload. If a timeout occurs after a write was submitted, check the library or repeat preview before retrying. An in-progress engine transaction can finish independently of the caller. A forced process termination can leave an orphaned temporary directory. The CLI never sweeps arbitrary directories.

The engine limits EPUB input and backups to 128 MiB each, PDF and plain text to 32 MiB each, EPUB expansion to 96 MiB and native backup expansion to 160 MiB. Individual engine parsers may still buffer a bounded document or decoded record set. The file exchange avoids sending entire archives as JSON. Destination staging and the private handoff both require free disk space.

## Verification

Run the focused checks from the repository root. Tests use synthetic data, temporary profiles and an ephemeral loopback server.

```sh
cargo test --manifest-path engine/Cargo.toml --locked -p nextreader_cli --test transfer --jobs 2
cargo test --manifest-path engine/Cargo.toml --locked -p nextreader_cli --bin nextreader --jobs 2 transfer
cargo test --manifest-path engine/Cargo.toml --locked -p nextreader_server --lib --jobs 2 terminal::transfer
```
