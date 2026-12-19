# Local diagnostics and operation traces

Start with `nextreader doctor --json` on the intended profile. The [terminal guide](cli-reference.md) explains how to select a library. Use a disposable profile for development. The CLI never needs the contents of a real book to test tracing.

## Inspect without enabling recording

| Command | What it measures |
| --- | --- |
| `diagnostics` | Read-only database counts, executable size and build and runtime information where supported |
| `diagnostics database` | The same schema and integrity verification as `database verify`. An unsuccessful check has a failing exit. |
| `diagnostics workers` | Persisted download, chapter and translation counts by state. A saved running job may be waiting for its worker to restart. |
| `diagnostics cache` | Count and size of persisted source cache files. Treat the values as partial when `sourceCacheTruncated` is true. |
| `diagnostics performance` | Recording level, retained sample count and aggregates by layer and operation |
| `diagnostics export --output report.json` | A new local version 1 JSON summary. Preview with `--dry-run`. Existing files are preserved. |

In Flutter, open **More → Diagnostics**. The first snapshot counts records. **Check integrity** asks SQLite and the engine to verify them. The storage and queue section uses the same Rust snapshot on native and HTTP. It reads sizes and state counts separately, so a busy or unavailable snapshot can be retried without losing the library check. The runtime probe has a two-second budget and a 2,048-entry limit on cache metadata. It never schedules a job or loads the cached contents.

## Follow one operation

Select an existing, unlocked test profile for all commands. In this example the profile already has a synthetic book. Replace `OPERATION_ID` with the opaque value in the JSON envelope.

```sh
nextreader --profile lab diagnostics configure --level detailed --dry-run
nextreader --profile lab diagnostics configure --level detailed
nextreader --profile lab --json library search fixture
nextreader --profile lab --json trace show OPERATION_ID
nextreader --profile lab --json diagnostics performance
nextreader --profile lab diagnostics export --output summary.json
nextreader --profile lab diagnostics configure --level off --yes
```

Tracing is **off by default**. `timings` stores completion times, durations, operation categories and outcomes. `detailed` adds available byte counts, retries, queue time and cache hits. Changing an active level clears the recording and requires `--yes`. Older in-flight operations cannot refill a cleared recording. Recording is per profile. No data is sent to telemetry services.

The optional `operationId` is 32 lower-case hexadecimal digits. A registered CLI request can follow one ID through HTTP, bridge serialization, the Rust operation and database. The server assigns a fresh ID to ordinary web requests and ignores browser-supplied IDs. Native engine measurements use local scopes. Background work carries a child span where supported. A queue persisted across a restart can have a separate trace. The app does not yet expose a complete timeline from a tap through rendering.

Events are listed in completion order. They can overlap. Do not sum their durations to estimate wall time. The summary uses microseconds, reports median, p95 and p99 and counts database calls of 100 ms or longer. Empty byte or retry fields mean that data was unavailable. The measurements cover instrumented calls only. Tracing is best effort. A busy recorder, interrupted operation or rotated file can leave gaps. An invalid ID is an input error and an ID with no retained events returns `not_found`.

## Privacy and retention

The profile's `.nextreader.trace` is limited to 1 MiB. It keeps recent complete events when space runs out. The engine validates names and failure categories on write and read. Event records omit SQL, source URLs, request bodies, tokens, paths, book text, user names and free-form errors. Keep the profile private. Timing, counts and usage patterns are still sensitive.

The export includes the doctor snapshot and aggregate performance for an accessible, readable database. It excludes raw events, their timestamps and correlation IDs. A damaged or missing database can still produce a basic report. Exporting never repairs the database. Review every report before sharing, and obtain consent before sending anything. Keep application results and unfiltered process output out of reports.

## Measurement example

On Windows with a debug server, a four-book synthetic library and a fresh loopback connection per `library_diagnostics` count, three rotated orders each used five warm-ups then 30 timed requests per level. Median and p95 in milliseconds over 90 samples per level were 5.544 / 19.979 with tracing off, 5.597 / 22.331 with timings, and 5.552 / 19.520 with detailed recording. The range overlaps considerably. This is a local overhead check. It cannot establish a release, mobile or UI latency budget. Repeat on equivalent builds and fixtures before making performance decisions.
