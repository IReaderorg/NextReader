# Synthetic CLI benchmarks

Use `nextreader benchmark` to measure a local CLI executable and the Rust application engine. Each invocation creates a private temporary library and cleans it up on exit. The command never opens the configured library, uses an existing server or starts a provider. The HTTP workload starts the real Rust server on an ephemeral IPv4 loopback port using only its disposable library. The only retained file is an explicitly requested baseline. Use [the build guide](rust-builds.md) for compilation timings and distribution sizes.

## Run a workload

Use the same executable build profile on both sides of a comparison. From the repository's `engine` directory, `cargo build --locked --release -p nextreader_cli` produces the terminal binary. The examples below assume that binary is on the executable search path.

```text
nextreader benchmark startup
nextreader benchmark library --books 10000
nextreader benchmark search --books 10000 --chapters 100000 --iterations 25
nextreader benchmark database
nextreader benchmark import
nextreader benchmark backup
nextreader benchmark downloads
nextreader benchmark translation
nextreader benchmark rules
nextreader benchmark http --books 10000 --chapters 100000 --iterations 25
nextreader benchmark all --json
nextreader benchmark all --books 10000 --dry-run
```

The default fixture has 100 books and 1,000 chapters. Set `--books` from 1 to 10,000 and `--chapters` to a total from the book count to 100,000, with at most 10,000 chapters per book. Chapters are distributed evenly. Omitted chapter counts use ten per book. With only a chapter count, up to 100 books are created. The synthetic source identities have no installed provider. One in ten books, starting with book 1, has a linked chapter unavailable offline.

Each case records an initial call and 1–100 warm samples, seven by default. The initial call follows release of the engine's idle handles for that database. Filesystem caches stay in place. Process startup launches a fresh child for every sample. `--dry-run` resolves the plan without creating a fixture, opening a socket, launching children or writing a report.

| Group | Timed work |
| --- | --- |
| `startup` | `processStartup` launches this executable with `--version` and waits for exit, including polling and scheduler overhead. `engineStartup` opens the synthetic library and loads preferences. |
| `library` | `shelf` orders the complete ID scope and hydrates up to 64 books. `shelfPage` hydrates a bounded ID list. `chapterOpen` reads an available local chapter. |
| `search` | Global title and author lookup for the linked subset, including first-page hydration. |
| `database` | `databaseCounts` and `databaseIntegrity` time the engine's read-only SQLite checks through their bounded worker, including connection and row decoding. |
| `import` | Import an engine-exported EPUB into a separate temporary database. The first call initializes the destination. Removal between samples is outside the operation timer. |
| `backup` | Stream the portable library to a private folder, sync and publish it. The benchmark measures the archive size and removes it between samples. |
| `downloads` | Select missing unread chapters on up to 128 linked books and persist a queue snapshot. The queue is cleared between samples. No network worker runs. |
| `translation` | Look up a stored translation and validate the original text match. This excludes provider latency. |
| `rules` | Apply 32 literal replacement rules to 32,768 ASCII characters. |
| `http` | `httpShelf`, `httpSearch`, `httpShelfPage` and `httpChapterText` call the authenticated CLI transport over loopback. The server reads SQLite using `shelf_query`, `shelf_page` and `chapter_text`. Each sample makes one request with a fresh TCP connection. |

One-book fixtures use a separate two-book support fixture for operations requiring a fully available local book. Setup time includes that fixture where needed. Main-library byte counts exclude auxiliary databases and sidecars.

### HTTP measurements

The HTTP timer covers parameter cloning, compact request encoding, connecting, endpoint verification, HTTP framing, server scheduling, the Rust operation and decoding the response envelope. The server and its client run in the same process, so CPU and memory figures include both. The command starts the server before timing requests and shuts it down on exit. The first call uses released SQLite handles. Each response is compared with a direct typed call made during setup. These parity checks and separate result serialization are outside the latency sample.

The shelf and search requests use the same query and first-page limit as their direct counterparts. The chapter request uses the terminal's bounded UTF-8 text projection, up to 64 KiB. The transport includes the server's normal accept loop and CLI instance handshake. Its elapsed time cannot be treated as database time or browser latency.

## Save and compare

```text
nextreader benchmark baseline save --workload library --books 10000 --iterations 25 --file before.json
nextreader benchmark baseline compare --file before.json --threshold-percent 20 --min-delta-us 1000 --json
```

Save defaults to all workloads and `nextreader-benchmark.json` in the current directory. Publication is atomic and refuses to replace an existing file. Keep separately named baseline files as history. Compare inherits the saved workload, dimensions and iterations unless supplied explicitly.

When two valid run identities differ, `--json` returns the sorted field names in `error.details.reasons`. The same check runs with `--dry-run` before any measurement. A schema upgrade, for example, returns `["databaseSchema"]` when the remaining fields match. Keep the earlier report and save a new one against the upgraded schema. A malformed report has no field breakdown. Neither error echoes values from the supplied file.

A comparison requires the same report and fixture versions, database schema, selected cases, units, workload dimensions, iterations, OS, architecture, target, compiler, profile, available CPU count and coarse CPU feature class. Version 2 also records a fixed subset of supported CPU instruction sets. This can rule out a comparison but cannot establish that two devices have equivalent performance. CLI version and executable size may differ between revisions. The hardware fields deliberately omit unique identifiers. Run comparisons on equivalent machines under comparable load.

An operation regresses only if its warm median increase exceeds **both** the percentage and absolute tolerances. The defaults are 20 percent and 1,000 microseconds. Equality passes. The command exits with status 8 for `incompatible` or `regression`. A regression returns the current measurements and comparison in `error.details`. Successful comparisons return them in `result`. For CI, save a baseline on a controlled runner, archive it, and compare the candidate on the same runner class. Review the distribution before tightening thresholds. Ordinary behavior tests use deterministic threshold inputs.

## Interpret the report

The Windows release baselines for [schema 23](baselines/windows-cli-v2.json), [schema 24](baselines/windows-cli-v2-schema24.json) and [schema 26](baselines/windows-cli-v2-schema26.json) use report version 2, 10,000 synthetic books, 100,000 chapters and 15 warm samples. Comparing schema 26 with 24 on the same host exits 8 with only `databaseSchema`. The first repeat against 26 passed 17 thresholds. Medians were 0.184 ms to open the engine, 17.545 ms for a shelf and 16.458 ms for search. Keep incompatible reports separate.

[Schema 27](baselines/windows-cli-v2-schema27.json) uses the same workload. Comparison with 26 exits 8 on `databaseSchema`. The first shelf run had a p95 of 112.341 ms. After warm-up, shelf medians were 32.737 and 35.816 ms, with p95 of 35.456 and 41.943 ms. Search took 28.206 and 27.093 ms. All 17 repeat checks passed. Shelf page responses grew from 11,491 to 19,795 bytes with metadata. Startup and database timings also varied. These runs do not establish an improvement on older devices.

- New reports use `reportVersion` 2. Comparing a version 1 baseline replays and emits the original version 1 case plan, including the original 13 cases for `all`. A version 1 comparison never adds HTTP traffic. Save a fresh baseline to include HTTP measurements. The outer CLI envelope version stays unchanged. `identity` describes the run. `executableBytes`, `fixtureSetupUs` and `databaseBytes` describe setup.
- `coldUs` is separate from the warm `medianUs`, `p95Us` and `p99Us`. Nearest-rank percentiles use sorted samples. With seven warm calls, both tails are the maximum. Use 100 iterations for separate p95 and p99 ranks. `warmSamplesUs` preserves the order of those measurements for checking drift and outliers. Baseline loading verifies the sample count and recomputes all three percentiles.
- `unitsPerSecond` uses the warm median. `jsonMedianUs` times compact result encoding separately. `requestBytes` describes compact parameters and `responseBytes` is the maximum compact response across samples. These exclude paths, framing and the CLI envelope. `artifactBytes` reports the EPUB or backup separately. Inapplicable fields are null.
- `coldPoolReuses` and `warmPoolReuses` count engine connection reuses inside the measured operations. One operation can obtain multiple handles. `warmCallsWithPoolReuse` counts warm operations that reused at least one handle. Divide by the iteration count to find how often an operation saw reuse. This is separate from SQLite page-cache hits. `bridgeCalls` counts calls per sample, one for HTTP and zero for direct measurements.
- HTTP cases add `wire.requestBodyBytes` and `wire.responseBodyBytes`, the largest actual JSON body sizes including their RPC envelopes, excluding HTTP headers. `wire.requestEncodeMedianUs` and `wire.responseDecodeMedianUs` are warm medians of the two client JSON codecs inside the timed exchange. `jsonMedianUs` still measures separately encoding the compact result.
- `caseCpuUs` is process CPU consumed over the entire case, including encoding, verification and resets. Short runs can fall below the OS counter resolution. Resident bytes are sampled before and after the case on Windows and Linux. `processPeakBytes` is the process lifetime high-water mark, including fixture setup and earlier cases, on Windows, Linux and macOS. Unavailable counters and the child process's counters are null.

For an HTTP gate, save and compare with `--workload http` on the same runner. The existing CI job uses `all`, so it includes these cases whenever the base already produces version 2. Keep compilation timings, Windows application startup, web browser rendering, Flutter frame performance and Android hardware measurements separate from CLI results.
