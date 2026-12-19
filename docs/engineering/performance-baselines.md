# Performance baselines

[How to benchmark](benchmarking.md) · [Development and build costs](development-baseline.md) · [Pre-CLI engine baseline](../cli-roadmap.md)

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
