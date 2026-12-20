# Performance baselines

[How to benchmark](benchmarking.md) · [Development and build costs](development-baseline.md) · [Pre-CLI engine baseline](../cli-roadmap.md)

## CLI report v2 and direct HTTP comparison

The [v2 Windows baseline](baselines/windows-cli-v2.json) adds four loopback calls to the 13 direct cases. Each response was validated. These are separate workloads. Compare v2 with v2 only.

- Windows x86-64 MSVC, 16 logical processors, AVX2, Rust 1.98.1, Cargo release, CLI 0.1.0, SQLite schema 23. The 23,925,760-byte executable includes the development commands and headless server. Peak process working set reached 22,290,432 bytes.
- The deterministic v1 fixture contains 10,000 books and 100,000 chapters. Setup took 2.221 s and produced 18,751,488 database bytes. Measurements include a cold call and 15 warm samples per case. The OS caches remained warm. A separate local browser and server were open. No build was running.
- The second run of the same executable passed with zero median regressions at a 20% threshold and a 1,000 µs absolute floor. This is a repeatability check. For a change, benchmark the base and candidate on the same runner. The earlier v1 file has a different report version.

| Operation | Median (ms) | p95 (ms) | Repeat median (ms) | Largest JSON response body on wire (bytes) |
| --- | ---: | ---: | ---: | ---: |
| `processStartup` | 12.025 | 15.184 | 11.444 | — |
| `engineStartup` | 0.134 | 0.258 | 0.129 | — |
| `shelf` | 19.449 | 20.385 | 17.706 | — |
| `shelfPage` | 0.238 | 0.367 | 0.203 | — |
| `chapterOpen` | 0.136 | 0.216 | 0.132 | — |
| `search` | 16.902 | 21.222 | 15.666 | — |
| `databaseCounts` | 9.223 | 9.908 | 8.688 | — |
| `databaseIntegrity` | 75.155 | 81.269 | 72.447 | — |
| `importEpub` | 2.933 | 4.052 | 3.014 | — |
| `backupCreate` | 323.507 | 436.822 | 334.731 | — |
| `downloadQueue` | 7.072 | 8.148 | 6.963 | — |
| `translationLookup` | 0.213 | 0.302 | 0.202 | — |
| `readingRules` | 1.274 | 1.389 | 1.163 | — |
| `httpShelf` | 26.043 | 27.438 | 22.794 | 60,728 |
| `httpSearch` | 21.409 | 24.066 | 21.194 | 16,368 |
| `httpShelfPage` | 5.384 | 7.657 | 5.406 | 11,512 |
| `httpChapterText` | 5.467 | 6.174 | 5.299 | 163 |

HTTP uses a fresh loopback connection with instance validation, server dispatch and response decoding. The small page and chapter cases both take about 5.4 ms, close to the server's 5 ms idle accept interval. Compare a readiness-driven listener against this baseline before attributing the difference. Browser frames and physical-device performance require their own measurements.

### Server readiness

The server listener now waits for socket readiness. The internal `incoming` adapter uses [Mio's readiness API](https://docs.rs/mio/1.2.6/mio/struct.Poll.html) and its [shutdown wakeup](https://docs.rs/mio/1.2.6/mio/struct.Waker.html). Mio was already locked through Tokio. The server uses its network and OS polling features directly, without changing Android or Flutter dependencies. Workers retain the existing blocking stream protocol, instance verification, TLS checks and 32-worker cap.

Two release comparisons on the same host used the v2 settings above and the same 17 cases. All medians passed the saved regression gate. The candidate includes optional static transfer support, unused by these RPCs. The executable grew by 68,096 bytes. The cases below kept identical request and response body sizes.

| Loopback RPC | Baseline median (ms) | First median (ms) | Second median (ms) | Baseline p95 (ms) | First p95 (ms) | Second p95 (ms) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `httpShelf` | 26.043 | 21.041 | 22.028 | 27.438 | 25.654 | 26.098 |
| `httpSearch` | 21.409 | 18.093 | 19.053 | 24.066 | 24.070 | 21.642 |
| `httpShelfPage` | 5.384 | 2.150 | 2.103 | 7.657 | 7.711 | 7.050 |
| `httpChapterText` | 5.467 | 3.292 | 2.906 | 6.174 | 6.802 | 4.024 |

With 15 samples p95 is the slowest warm observation. Tail results vary. In particular, two first-run tails increased slightly even though the medians improved. Retain the full sample distribution and repeat on the target device before setting a UI budget.

## Initial CLI release, Windows

Measured the same executable twice with other build work stopped. This establishes repeatability for the first CLI build. A change to the code needs its own measurements. Use the [machine-readable baseline](baselines/windows-cli-v1.json) only on compatible hardware with matching fixture and build settings. Prefer measuring the merge base on the same runner before measuring a candidate.

- Windows x86-64 MSVC, 16 logical processors, AVX2, Rust 1.98.1, Cargo release, CLI 0.1.0, SQLite schema 23.
- Synthetic fixture v1, seed 0, 10,000 books, 100,000 chapters, 18,751,488 database bytes. Fixture setup and validation took 2.167 s. Setup includes a full synthetic seed and exceeds the 2 s investigation target. It is separate from changing the active generation in a profile reset.
- Each case includes one first call and 15 warm samples. Cold means the engine's idle database handles were released. OS file caches remain in place. Process startup runs a fresh `--version` child on each sample. Tails are coarse with 15 samples.
- The release executable measured 21,499,904 bytes. Peak working set reached 13,877,248 bytes for this process. These are CLI measurements. Keep Flutter startup, server startup, browser download size and Android frame performance separate.

### Timings in milliseconds

| Engine or process case | First | Median | p95 | p99 | Repeat median |
| --- | ---: | ---: | ---: | ---: | ---: |
| `processStartup` | 9.862 | 8.047 | 8.474 | 8.474 | 7.723 |
| `engineStartup` | 2.309 | 0.126 | 0.216 | 0.216 | 0.130 |
| `shelf` | 21.874 | 19.176 | 19.632 | 19.632 | 19.467 |
| `shelfPage` | 2.628 | 0.265 | 0.345 | 0.345 | 0.233 |
| `chapterOpen` | 2.167 | 0.132 | 0.221 | 0.221 | 0.156 |
| `search` | 19.466 | 16.610 | 17.189 | 17.189 | 16.939 |
| `databaseCounts` | 10.128 | 8.966 | 9.297 | 9.297 | 9.123 |
| `databaseIntegrity` | 74.298 | 74.233 | 75.731 | 75.731 | 81.116 |
| `importEpub` | 28.214 | 3.065 | 3.858 | 3.858 | 3.052 |
| `backupCreate` | 336.514 | 364.528 | 405.896 | 405.896 | 351.546 |
| `downloadQueue` | 15.188 | 7.039 | 7.966 | 7.966 | 7.077 |
| `translationLookup` | 2.910 | 0.205 | 0.292 | 0.292 | 0.199 |
| `readingRules` | 1.023 | 1.364 | 1.546 | 1.546 | 1.321 |

No median exceeded both the default 20% and 1 ms tolerances on the repeat. A separate seven-sample pair on the same executable during other builds flagged one regression. Backup creation changed from 359.456 to 438.087 ms. The two idle runs above measured 364.528 and 351.546 ms. Record the machine load and recheck isolated runs before attributing a change to the code. Keep the tests for threshold arithmetic independent of wall time.

### Reproduce

```sh
nextreader benchmark baseline save --file before.json --books 10000 --chapters 100000 --iterations 15 --json --quiet
nextreader benchmark baseline compare --file before.json --json --quiet
```

The CI comparison uses 1,000 books and 15 iterations for a smaller per-change workload. It builds base and candidate separately on the same runner, stores the reports, and checks for increases above both 25% and 2 ms. A base predating the CLI is reported as unavailable. Baselines with changed schema, fixture, build or processor class are incompatible. Changes to any of those dimensions require a reviewed new baseline.

The development binary with debug symbols disabled measured 43,068,416 bytes. With the same corpus and seven warm samples, the shelf median measured 58.365 ms and search measured 39.433 ms. Do not mix development and release reports in the regression gate.

## Linked library refresh

On the same Windows development toolchain, the previous reader prepared updates by loading each linked book and its chapter list. The Rust operation now returns only stable refresh inputs, in caller order, up to 128 books at once. The write transaction counts inserted chapters, so two simultaneous refreshes cannot both report the same addition.

| Synthetic shelf | Read strategy | Calls | JSON bytes | Median read | Median JSON |
| --- | --- | ---: | ---: | ---: | ---: |
| 3 books × 10 chapters | Link and contents per book | 6 | 4,878 | 7.031 ms | 0.157 ms |
| 3 books × 10 chapters | Refresh targets | 1 | 448 | 2.145 ms | 0.021 ms |
| 500 books × 100 chapters | Link and contents per book | 1,000 | 7,340,484 | 1,297.418 ms | 185.937 ms |
| 500 books × 100 chapters | Refresh targets | 4 | 77,180 | 12.564 ms | 1.877 ms |

The comparison used a temporary file-backed SQLite library, an unoptimized build with debug symbols disabled, one warmup and five alternating samples. Each sample checked all six identity fields in order. The larger shelf produced 98.95% fewer response bytes. The sample ranges for reads were 1,212.950–1,333.364 ms and 11.783–14.204 ms. This isolates preparation and serialization. Network time, Flutter frames, HTTP envelopes and bridge scheduling are outside the measurement.

Reproduce with `cargo test --manifest-path engine/Cargo.toml --locked -p nextreader_engine --test refresh_cost -- --ignored --nocapture`. There is no wall-clock threshold in unit tests.

A repeat through the public Rust API returned identical byte and call counts. Median reads on 500 books were 1,161.611 ms and 12.695 ms. On three books they were 5.476 ms and 1.794 ms. The repeat ran during other development checks.

## Windows database admission, contract milestone

The [eight runs in execution order](baselines/windows-cli-admission-v2.json) use the same release profile, x86-64 Windows target, 16 logical processors, Rust 1.98.1, fixture version 1 and schema 23. Each command measures 10,000 synthetic books and 100,000 chapters with 15 warm samples. The v2 comparison flags a median increase that exceeds both 20% and 1 ms. The two comparison groups each reverse the order for the second pair.

| Candidate | EPUB import medians | Download queue medians | Flagged cases per run |
| --- | ---: | ---: | ---: |
| Rebuilt `dfa0223` | 3.007 and 2.921 ms | 6.891 and 6.011 ms | 0 of 17 |
| Integrated changes before the fix, first comparison | 8.892 and 7.906 ms | 11.039 and 12.099 ms | 2 of 17 |
| Same binary, second comparison | 6.990 and 9.994 ms | 12.002 and 13.022 ms | 2 of 17 |
| Attribute-only Windows handle | 3.042 and 3.858 ms | 7.035 and 6.954 ms | 0 of 17 |

A controlled probe on a recently written SQLite WAL in the temporary directory isolated a cost in opening a handle with read access to the contents. [Windows access rights](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-createfilew) and Rust’s [OpenOptionsExt](https://doc.rust-lang.org/std/os/windows/fs/trait.OpenOptionsExt.html) permit requesting just the attributes. The fix keeps type, reparse-point, single-link and sidecar checks, transaction durability and queue ownership. A Windows test checks that reading through the admission handle fails and its metadata remains usable.

The fixed executable was 25,496,576 bytes, compared with 23,925,760 bytes at `dfa0223`. Warm engine admission still measured 447–467 µs versus 140–141 µs at that earlier revision. The additional validation remains in place. These are host observations. They provide no evidence about Android rendering or device battery use.

Run each compatible release binary from the repository root with `nextreader --json --quiet benchmark baseline compare --file docs/engineering/baselines/windows-cli-v2.json`. Use the same build and fixture parameters. Keep incompatible schema or toolchain results in a separate series.
