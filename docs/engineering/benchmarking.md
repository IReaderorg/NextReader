# Synthetic CLI benchmarks

Use `nextreader benchmark` to measure a local CLI executable and the Rust application engine. Each invocation creates a private temporary library and cleans it up on exit. The command never opens the configured library, contacts a server or starts a provider. The only retained file is an explicitly requested baseline. Use [the build guide](rust-builds.md) for compilation timings and distribution sizes.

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
nextreader benchmark all --json
nextreader benchmark all --books 10000 --dry-run
```

The default fixture has 100 books and 1,000 chapters. Set `--books` from 1 to 10,000 and `--chapters` to a total from the book count to 100,000, with at most 10,000 chapters per book. Chapters are distributed evenly. Omitted chapter counts use ten per book. With only a chapter count, up to 100 books are created. The synthetic source identities have no installed provider. One in ten books, starting with book 1, has a linked chapter unavailable offline.

Each case records an initial call and 1–100 warm samples, seven by default. The initial call follows release of the engine's idle handles for that database. Filesystem caches stay in place. Process startup launches a fresh child for every sample. `--dry-run` resolves the plan without creating a fixture, launching children or writing a report.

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

One-book fixtures use a separate two-book support fixture for operations requiring a fully available local book. Setup time includes that fixture where needed. Main-library byte counts exclude auxiliary databases and sidecars.

## Save and compare

```text
nextreader benchmark baseline save --workload library --books 10000 --iterations 25 --file before.json
nextreader benchmark baseline compare --file before.json --threshold-percent 20 --min-delta-us 1000 --json
```

Save defaults to all workloads and `nextreader-benchmark.json` in the current directory. Publication is atomic and refuses to replace an existing file. Keep separately named baseline files as history. Compare inherits the saved workload, dimensions and iterations unless supplied explicitly.

A comparison requires the same report and fixture versions, database schema, selected cases, units, workload dimensions, iterations, OS, architecture, target, compiler, profile, available CPU count and coarse CPU feature class. CLI version and executable size may differ between revisions. The hardware fields deliberately omit unique identifiers. Run comparisons on equivalent machines under comparable load.

An operation regresses only if its warm median increase exceeds **both** the percentage and absolute tolerances. The defaults are 20 percent and 1,000 microseconds. Equality passes. The command exits with status 8 for `incompatible` or `regression`. A regression returns the current measurements and comparison in `error.details`. Successful comparisons return them in `result`. For CI, save a baseline on a controlled runner, archive it, and compare the candidate on the same runner class. Review the distribution before tightening thresholds. Ordinary behavior tests use deterministic threshold inputs.

## Interpret the report

- `reportVersion` versions the saved report separately from the outer CLI envelope. `identity` describes the run. `executableBytes`, `fixtureSetupUs` and `databaseBytes` describe setup.
- `coldUs` is separate from the warm `medianUs`, `p95Us` and `p99Us`. Nearest-rank percentiles use sorted samples. With seven warm calls, both tails are the maximum. Use 100 iterations for separate p95 and p99 ranks.
- `unitsPerSecond` uses the warm median. `jsonMedianUs` times compact result encoding separately. `requestBytes` describes compact parameters and `responseBytes` is the maximum compact response across samples. These exclude paths, framing and the CLI envelope. `artifactBytes` reports the EPUB or backup separately. Inapplicable fields are null.
- `coldPoolReuses` and `warmPoolReuses` count engine connection reuses inside the measured operations. One operation can obtain multiple handles. `bridgeCalls` is zero throughout because these are direct local calls.
- `caseCpuUs` is process CPU consumed over the entire case, including encoding, verification and resets. Short runs can fall below the OS counter resolution. Resident bytes are sampled before and after the case on Windows and Linux. `processPeakBytes` is the process lifetime high-water mark, including fixture setup and earlier cases, on Windows, Linux and macOS. Unavailable counters and the child process's counters are null.

CLI numbers cannot establish Flutter frame rates, HTTP latency, physical-device startup or network throughput. Track those independently.
