# NextReader command line roadmap and starting measurements

This work starts from 4374da5. The CLI has its own Cargo package and calls the engine directly or through the same bounded RPC operations as the other clients. The desktop window and generated Flutter bridge are optional dependencies of their own hosts. The CLI owns argument parsing, input and rendering, process lifetime and developer workloads.

Use the [active priorities](engineering/productivity-roadmap.md#two-active-tracks) for implementation order. Finish sources, downloads and update before the remaining transfer, recovery and integration gaps. Use CLI scenarios to reproduce product issues in parallel with the [platform checks](engineering/production-readiness.md). The [capability matrix](engineering/capability-matrix.md) records current access and remaining verification. The sections below preserve the original audit.

## What already works headlessly

- `engine/src/api.rs` has the application entry points for shelf pages and selections, chapters and progress, categories, health, statistics, annotations, reviews, credentials, source inspection and execution, durable downloads, translation, speech, tracking, cloud and backup. Diagnostics use a special read-only connection. Opening an ordinary repository can create a database and migrate it.
- `engine/server/src/rpc.rs` and its modules translate JSON into these operations, resolve storage paths inside the server and handle platform integration. The server directory contains the SQLite library, installed WASM modules, settings and a separate vault. Browser origin checks and device-bound credentials must survive the addition of another client.
- `app/lib/bridge/api_client.dart` selects native FFI or HTTP. The Flutter source backend still paginates chapter catalogs, resolves release visibility and coordinates refresh. Shelf refresh computes a before/after delta across network calls. Move catalog assembly, refresh selection and transactional counts into shared engine operations. Leave challenge UI, microphone, system speech, folder grants and interactive login in their platform owners.
- `engine/source_cli` has six raw module commands including chapter content. Preserve its executable and explicit origin test harness. The installed-source interface must continue to use validated modules and approvals. A CLI process cannot leave a detached Rust thread running after it exits. In-process mutexes alone cannot coordinate multiple clients.

## Decisions before implementation

Use [clap](https://docs.rs/clap/latest/clap/) derive for the command tree and [clap_complete](https://docs.rs/clap_complete/latest/clap_complete/) for shell discovery from that same tree. [bpaf](https://docs.rs/bpaf/latest/bpaf/) supports typed parsers too. The large subcommand tree, reusable global flags and completion coverage favor clap here. Keep parsing in the CLI. Use the existing [serde_json](https://docs.rs/serde_json/latest/serde_json/) dependency for versioned envelopes and the same DTO shapes as HTTP. A second JSON runtime would require a compatibility layer.

Use [ctrlc](https://docs.rs/ctrlc/latest/ctrlc/) for portable cancellation, a deadline and cooperative checks before updates and between bounded units. Start with standard terminal detection, plain records and sanitized progress on stderr. [indicatif](https://docs.rs/indicatif/latest/indicatif/) is useful for animated displays, [comfy-table](https://docs.rs/comfy-table/latest/comfy_table/) for rich tables and [tracing](https://docs.rs/tracing/latest/tracing/) for spans. Line-oriented CI progress and a small set of explicit, safe fields avoid redraws and an application-wide logging subscriber. Do not log request payloads, private content or provider responses.

Use the engine's own deterministic fixture calls, a monotonic clock, process counters and versioned reports. [Criterion](https://docs.rs/criterion/latest/criterion/) and [Divan](https://docs.rs/divan/latest/divan/) target microbenchmarks. We need offline workload selection, one cold connection, repeated warm measurements, fixture compatibility, payload sizes and thresholds in an installed executable. Keep measurement code out of the reader binary. Review additional dependencies in the locked graph for license, platform support, maintenance and cost. No new dependency belongs in the mobile graph for this work.

## CLI workstreams and acceptance

The [developer productivity roadmap](engineering/productivity-roadmap.md) sets the execution order. These workstreams describe the CLI portion of that plan.

1. **Foundation and safety.** Add a headless workspace binary, one output/error contract, parser and completions, isolated profile handling, read-only doctor and schema diagnostics, typed safe settings and cancellation. Check arbitrary working directories, damaged files, exit status, redaction, interruption and concurrent access.
2. **Developer labs and performance.** Use unique temporary roots, reproducible retained fixtures, scenarios, native/HTTP verification, historical migrations and all workload families. Exercise 10,000 books and 100,000 chapters, save and compare compatible baselines, check mismatches and add build and packaging lanes.
3. **Library.** Connect pages, search, categories, progress, history, statistics, bookmarks, notes, quotes and bulk actions to shared queries and transactions. Add missing bounded projections and refresh operations where clients currently coordinate them.
4. **Sources and workers.** Preserve the source developer tool. Exercise real compiled modules against controlled fixtures. Check permissions, verification handoffs, update, checkpointing, job ownership, cancellation and restart.
5. **Files and recovery.** Exercise real parsers, streamed backup creation, preview and restore, export, chapter health and recovery. Require explicit destructive consent. Check rollback, older formats, invalid inputs, interruption and collisions.
6. **Optional integrations.** Use the engine's providers, stored credentials and explicit data-sharing consent. Cover translation, rules, glossary, speech, sync and tracking. Report unavailable capabilities explicitly.
7. **Release verification.** Run the combined workspace, HTTP and UI gates. Check installation outside the checkout, example scripts, coverage matrix and measured regression report. Distinguish locally verified platforms from CI targets.

Independent modules can progress in parallel with one owner for schema, FFI and the CLI contract. Commit verified batches locally. Coordinate profile and job ownership before shared writes. Never point developer workloads at reader data.

## Starting measurements

Before a unified CLI existed, a separate local engine test harness exercised a synthetic v23 SQLite library on Windows 10.0.28000 x64 with 16 logical processors and Rust 1.98.1. Dev profile, debug symbols off. It held 10,000 unread books, 100,000 chapters, 1,000 linked books and 99,000 available chapters. SQLite occupied 19,255,296 bytes. Public API setup took 32.10 seconds and was excluded. The harness copy had a diagnostic type rename, pending refresh work, and a different resume guard. Download selection began with an empty queue. These numbers characterize similar engine paths and cannot serve as compatible CLI regression files.

First calls release the connection pool. OS disk caches stay warm. Seven warm samples per row, three for backup. Nearest-rank p99 equals p95 for these counts. Times are milliseconds, measured separately from JSON encoding. Bytes are compact response JSON excluding transport framing.

| Workload | First | Warm median | Warm p95 | Bytes |
| --- | ---: | ---: | ---: | ---: |
| Preference bootstrap | 3.307 | 0.165 | 0.292 | 2 |
| Diagnostic counts | 16.697 | 13.687 | 14.924 | 187 |
| Integrity | 121.929 | 119.471 | 123.125 | 187 |
| Legacy list | 41.647 | 40.147 | 45.231 | 1,815,895 |
| Shelf with 64 summaries | 63.771 | 60.855 | 76.451 | 60,707 |
| Global Lantern search | 42.702 | 40.386 | 46.151 | 16,347 |
| Next 64 summaries | 3.186 | 0.482 | 0.613 | 11,495 |
| Streaming backup | 1,396.198 | 1,400.822 | 1,411.529 | 4 |
| Select 128 downloads | 16.569 | 10.193 | 16.984 | 12,273–12,274 |
| Import 3,787-byte EPUB | 39.972 | 4.033 | 4.994 | 178 |
| Local translation lookup | 2.879 | 0.288 | 0.360 | 276 |
| 32 replacements on 32 KiB | 20.840 | 21.357 | 22.507 | 32,770 |

The streaming archive was 1,667,399 bytes. Median JSON encoding took 45.761 ms for the full list and 1.826 ms for the shelf. Shelf and search reused 7 of 7 warm connections. Diagnostics intentionally use fresh handles. Process peak working set was 17,235,968 bytes. Process CPU over first plus warm samples including serialization and per-sample setup was 515.625 ms for shelf, 328.125 ms for search and 5,484.375 ms for backup at 15.625 ms counter resolution. The lab engine DLL was 37,352,448 bytes, the lab test harness 19,589,632 bytes and the existing desktop server executable 41,907,200 bytes. No Flutter frames, phone CPU, remote latency or shipping CLI size were measured here.

The preceding verified application milestone passed 538 Rust tests, a separate public DNS preflight and a loopback mutual TLS check, 560 Flutter tests including the HTTP client, 63 Windows native and 63 emulator integration tests with platform-specific skips, 31 Android unit tests and 28 Python checks. The corrected standalone Android probe also passed with the two packages installed side by side.
