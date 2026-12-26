# Translation, speech and account commands

These commands share the reader's saved settings, application operations and vault. Select an isolated profile or an existing library first. Review provider destinations, account links and permissions in Omnira. A current profile selection alone never grants consent to send data.

Use `--dry-run` to inspect the local plan. It skips legacy imports, key input, device registration, provider requests and publication. A preview cannot establish remote availability or account validity. Use `--consent` to authorize one operation, including one retry. `--yes` confirms replacement or recovery separately. `--json` keeps status on standard output and progress on standard error. Use `--offset` and `--page-size` to page metadata. Book chapter numbers start at one.

## Translate a saved chapter

```sh
nextreader rules list --book 42
nextreader glossary list --book 42
nextreader --mode local rules preview --input sample.txt --book 42
nextreader --mode local glossary preview --stdin --output preview.txt
nextreader translate --book 42 --chapter 10 --target fa --dry-run
nextreader translate --book 42 --chapter 10 --target fa --consent
nextreader translation list --book 42
nextreader translation list --book 42 --search lighthouse
nextreader --mode local --json translation find --book 42 --chapter 10 --query-stdin < query.txt
nextreader translation queue
nextreader translation retry --id "$JOB" --target fa --consent
```

To remove finished entries from queue history, use the job IDs shown by
`translation queue`. Preview with `nextreader translation clear --id "$JOB" --dry-run`.
Repeat `--id` for up to 256 distinct jobs. Replace `--dry-run` with `--yes`
to read those jobs again and clear that selection. The write compares the
records read by that command. Running, queued, interrupted and foreground
jobs are excluded. Saved translations stay in the library.

Rule previews accept up to 8,192 bytes of UTF-8 from a file or pipe. The
default report gives byte counts and whether the text changed. Use
`--output` to write a new text file. Omit `--book` for global rules.
`glossary preview` includes cleanup and glossary terms. Both commands
work locally without a provider and accept an optional `--revision`.

`rules list` includes all rule kinds. `glossary list` filters to glossary entries. The optional book filter includes global entries. Both commands omit terms, expressions, notes and replacements. Pass `--revision` to pin the settings revision. The requested target must match the saved target. Changing providers, source text or rules can invalidate a pending retry. Review the current settings and start a fresh job when needed.

Saved translation search matches a chapter title, language code or one-based chapter number before paging. It returns summary metadata. Keep private terms out of shell arguments.

`translation find` searches the current saved text of one chapter. Pipe one
nonblank line of up to 256 UTF-8 bytes with `--query-stdin`. Matching is
literal and case-insensitive. The command needs an existing local profile
with the current schema. It stays read-only even with `--dry-run` and
never imports legacy translations or contacts a provider.

The result gives the zero-based chapter `index`, UTF-16 hit ranges
(`startUtf16` inclusive, `endUtf16` exclusive), `revision` and `nextUtf16`.
Use `--page-size` for up to 100 hits. If `nextUtf16` is non-null, pipe
the same query again with `--from-utf16 OFFSET --if-revision REVISION`
using those returned values. If the saved copy changes, restart the search.

Translation submits the original chapter to the saved endpoint. Add `--glossary` to include applicable entries. Each command waits for one durable job. It never joins an existing job for that chapter, resumes a paused queue or reveals foreground reader work. Use `--yes` only to replace an existing saved translation or explicitly recover an interrupted job after confirming its previous process has stopped. A retry preserves the job ID, glossary selection and valid checkpoints. It can incur another provider charge for an unfinished batch. The CLI reports success only after the result is saved. It omits original and translated text.

For a provider requiring a key, pipe one line from your secret manager into `nextreader --mode local translate ... --key-stdin --consent`. The key must fit in 4,096 UTF-8 bytes. The local process sends it directly to the Rust job, keeps it transient and requires another pipe on retry. Interactive terminal entry and server-mode key input are unavailable. Never type a key in command arguments. Keyless jobs can run against the registered loopback reader server.

## Enable or disable saved rules

```sh
nextreader --mode local --json rules list --include-ids
# Save only the reviewed IDs in selected.txt, one per line. Use result.revision.
nextreader --mode local --json rules disable --ids-stdin --revision "$REVISION" --dry-run < selected.txt
nextreader --mode local --json rules disable --ids-stdin --revision "$REVISION" --yes < selected.txt
```

Use `enable` to turn entries on or `glossary` in place of `rules` to
restrict selection to glossary entries. Pipe 1 to 512 distinct saved IDs
of one kind, all global or all from the same book. Keep IDs private.
The edit reports only the number selected, the number changed and the
settings revision. A stale revision needs a fresh review. These commands
work locally without contacting a provider.

## Find speech offsets in a file

```sh
nextreader --json speech find --input prepared.txt --query-stdin < query.txt
```

Use the exact prepared or translated text as UTF-8 without NUL bytes
(up to 2 MiB). Pipe one nonblank query line of up to 256 UTF-8 bytes.
The search runs locally even in server mode, without loading a profile
or contacting a service. Version 1 JSON returns only `hits` with
`startUtf16` (inclusive) and `endUtf16` (exclusive), plus `nextUtf16`.
When the cursor is non-null, repeat the same query on the unchanged file
with `--from-utf16 OFFSET`. Use `--limit` for 1 to 100 matches (default 50).

## Review and clear downloaded speech

```sh
nextreader --mode local --json speech cache inventory --days 30
# Review the counts and put only result.revision on one line in revision.txt.
nextreader --mode local --json speech cache clear --days 30 --revision-stdin --dry-run < revision.txt
nextreader --mode local --json speech cache clear --days 30 --revision-stdin --yes < revision.txt
```

Inventory reports `clips`, `bytes` and a review `revision` without filenames
or voice labels. `--days` takes 1 to 365 full days since a downloaded file
was last modified. Omit it on every command to review the entire speech
cache. Use the same local profile and age for each step. A dry run compares
the supplied revision without removing files. If the selection changes,
review it again. Clearing requires both the piped revision and `--yes`.

## Save a speech passage

```sh
nextreader speech profiles
nextreader speech synthesize --book 42 --chapter 10 --output passage.wav --consent
nextreader speech synthesize --input sample.txt --voice 2 --revision 7 --output sample.wav --consent
```

Synthesis uses the active saved voice. Selecting a numbered voice requires its list revision. Chapter input sends one grapheme-safe passage. Pass its returned `nextOffset` to `--offset` for the next passage. Offsets count UTF-8 bytes. A file must contain one nonempty UTF-8 passage of at most 320 UTF-16 units. Audio is validated as bounded PCM WAV before atomic publication to a new path. A cancelled request leaves no partial output. Keep the WAV private.

## Synchronize one scope

```sh
nextreader sync status
nextreader sync conflicts
nextreader sync run --dry-run
nextreader sync run --revision 12 --config-revision 4 --consent
nextreader sync run --library --consent
```

Status reports stored configuration, revisions and counts. It makes no sign-in attempt. A configured destination does not guarantee a current session. Conflict rows omit account identifiers, titles and private summaries. Resolve them in Omnira.

By default, sync processes previously queued progress with the current conflict strategy. An empty queue returns `not_found`. Add `--library` to send library metadata such as titles, authors, favorite flags and last-read times instead. `--include-manifest` explicitly adds the full list of library book identifiers. Specify either revision to detect intervening changes. The engine rechecks the approved destination and credential scope during sync. The configured service may support device-scoped guest sync. Account-bound work stays with its original account. Failed rows remain available for review. A partial failure returns an error with redacted counts.

## Update a tracker

```sh
nextreader tracking list --book 42
nextreader tracking update --tracker kitsu --book 42 --chapter 10 --dry-run
nextreader tracking update --tracker kitsu --book 42 --chapter 10 --status reading --consent
```

Only a linked book on the selected tracker can be updated. Sign in and link the book in Omnira first. The reader's protected credential store handles authentication. An unavailable or unreadable account blocks the update. The chapter is the count to send. A decrease requires `--yes`. Omit `--status` to preserve the previous status, defaulting to reading for a new remote entry. Omit `--score` to preserve the rating. The engine checks provider capabilities and compares the remote record with the reviewed link before writing.

## Interruptions and recovery

Set `--timeout` or use Ctrl+C. Each translation attempt receives a fresh in-memory request ID before submission. The reader checks for disconnects before dispatch. If the reply is lost, the CLI tries to cancel that attempt with a separate three-second transport budget. An older invocation cannot stop a later retry of the same job. Use matching reader and CLI versions for translation. Speech cancellation targets its own request ID.

A provider may already have received the current batch before cancellation. Failed cleanup, an abrupt process exit or a lost connection can leave an accepted operation running. Inspect `translation queue` before deciding to retry. Sync and tracking operations honor cancellation at command boundaries. Their bounded provider calls can already be in progress when a deadline expires. An accepted remote write may persist. Review sync status or refresh the linked account in Omnira before deciding to retry. The CLI does not replay provider writes automatically.

The integration checks use temporary databases, ephemeral loopback services and synthetic inputs. The protected-session tests use the Windows vault. The tracker dry-run test never contacts a public tracker. Run `cargo test --locked -p nextreader_cli --test integrations` from the engine workspace after building the CLI.
