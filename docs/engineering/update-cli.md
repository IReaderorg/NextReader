# Refresh a linked library

Run either spelling against the selected local profile or its registered loopback server. Both update chapter listings for every linked book. Local imports stay untouched.

```console
nextreader --profile example library update --dry-run --json
nextreader --profile example update --all --consent --json
```

Use the name of a profile you already created. The shorter top-level command requires `--all` to make its scope explicit. `library update` has the same scope. The commands leave source installations and the chapter download queue alone.

## Before sending a request

A dry run reads linked identities and installation metadata. It checks the source, compatibility, enabled state, permissions and primary origin without loading a guest or contacting a provider. An eligible book may still fail during execution if a module, connection, challenge or chapter listing fails.

`--consent` approves sending each eligible book's stored link through its installed source. A source may contact approved origins and use its configured session. This can disclose reading interests even when the source has a warm cache. `--yes` alone does not grant that consent. An empty library or one without eligible books sends no request. A hidden installation appears unavailable just like a missing one.

## Results and recovery

The terminal reports progress on standard error. JSON output contains one versioned result. The success summary is in `result`. On a partial failure, the summary is in `error.details` with a nonzero exit status.

| Field | Meaning |
| --- | --- |
| total | Linked books counted on the first page |
| checked | Books with a confirmed outcome, including reported failures |
| eligible | Books that passed the initial metadata checks so far |
| refreshed | Books successfully saved, including unchanged listings |
| added | New chapter identities in confirmed saves |
| failed | Confirmed failures |
| remaining | Books without a confirmed outcome |
| failures | Book IDs and issue codes up to the requested page size |
| omittedFailures | Additional confirmed failures beyond that display limit |
| unconfirmedBookId | A request whose final save could not be confirmed, when present |

Each linked book commits independently. The first per-book issue determines the exit code if the batch completes with failures. Other eligible books continue. A fatal profile, storage or transport error, changed page boundary, interrupt or command deadline stops the run and takes precedence. Already confirmed saves remain available. A dry run with ineligible links also reports a nonzero result.

Use the reported book IDs to inspect failed links in the app. Check disabled installations, permissions and replaced links there. Complete a verification challenge in the app before retrying. Repeating a refresh merges chapter identities without duplicating them and preserves existing bookmarks and reading state.

## Bounds and cancellation

The engine pages by book ID through the highest ID present on the first page. It reads at most 128 linked records per page. `--page-size` adjusts the page and error sample sizes. The terminal checks the selected revision, stored URL, module digest and approved origins again before execution. The shared catalog loader checks source state during execution, deduplicates overlapping pages and rejects an unfinished listing at the 100-page limit. No partial listing is saved.

One foreground update can run per server profile at a time. Stop with Ctrl+C. Cancellation is cooperative between guest calls and before publication. A running guest is bounded by the source limits and can finish its current call before the server observes a disconnect. A transaction already committing may finish. Inspect a book with an unconfirmed outcome before retrying. The terminal starts no detached refresh worker.

The output omits source identifiers, selections, destinations, credentials, chapter text and book titles. Protect JSON results as local library metadata because failure samples can contain book IDs.
