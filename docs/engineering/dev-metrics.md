# Developer verification metrics

Review recent [verification runs](smart-tests.md) in this checkout with Python 3.11 or later. These commands read the private ledger. They never start SDKs, execute tests, change source files or upload results.

```sh
python -B tool/dev.py metrics builds
python -B tool/dev.py metrics tests --limit 8
python -B tool/dev.py metrics bottlenecks --limit 64 --json
```

Each summary uses the latest 16 receipts by default. `--limit` selects 1–64 receipts before filtering checks. `runs` includes the available run IDs, newest first. An empty, invalid or inaccessible ledger produces `unavailable`. A scope without matching checks reports `unavailable` too.

| Command | Observations |
| --- | --- |
| `builds` | Explicit Rust fixture, server, web, Windows and Android build steps |
| `tests` | Test commands, native and LAN checks, model and tooling tests, Android units and performance regression checks |
| `bottlenecks` | Every planned check, including dependency setup, format, analysis and package inspection. Adds end-to-end plan timing and estimated idle time |
| `compare` | Wall-time change between two named, compatible runs plus the largest per-check changes |

## Compare two runs

Select a repeatable scope with the same build settings. Warm dependencies first if measuring a warm workflow. Avoid other builds and repeat with the order reversed before drawing conclusions.

```sh
python -B tool/dev.py test --web --jobs 1 --json
python -B tool/dev.py test --web --jobs 2 --json
python -B tool/dev.py metrics bottlenecks
python -B tool/dev.py metrics compare --before <first-run-id> --after <second-run-id> --json
```

Replace the two placeholders with distinct, 32-character lowercase hexadecimal run IDs. The job count in each receipt is the actual concurrency ceiling after resource checks. It can be lower than requested.

Comparison requires unchanged inputs, the same revision, tracked and working file digest, clean state, environment digest, command, plan levels, recipe digests, hardware thread count and check order. Every check must have passed without reuse and each plan must have a positive elapsed time. Matching uncommitted inputs are labeled `local-uncommitted` and excluded from publishable evidence. Native Android device runs omit the device identity, so they cannot support equivalent-device comparisons (`unknownDevice`). Android build, package and unit checks remain eligible. A failed, incomplete, changed, reused or mismatched pair produces `incompatible` with reasons and no speedup.

`deltaMs` and `changePercent` use the after duration minus the before duration. `speedup` divides before by after. A value above 1 means the second run finished faster. `contributors` ranks command changes by absolute duration difference. Overlapping changes need not sum to the wall-time difference. A single measured pair cannot isolate the effect of scheduling from machine load or compiler caches. For clean and incremental Rust measurements use the separate [build probe](rust-builds.md).

## Interpret the summaries

The CLI also supports `dev metrics builds`, `tests`, `bottlenecks` and `compare`. Append `--project` and the absolute path of a checkout you trust. This explicitly authorizes executing that checkout's Python entry point. No project is selected from the current directory. The operation reads the selected checkout's receipts and requires Python on PATH. It never uses an ordinary reader profile.

```powershell
nextreader --json dev metrics bottlenecks --project (Get-Location).Path --limit 8
nextreader --json dev metrics compare --project (Get-Location).Path --before $first --after $second
```

The CLI forwards typed metrics in the [version 1 envelope](cli-contract.md). A preview validates the trusted directory and arguments without launching Python. The process has a 30-second ceiling or the command's shorter deadline and a 256 KiB output budget. A missing interpreter or unavailable project tool cannot produce a successful comparison.

JSON schema version 1 separates command durations from plan wall time. Missing values are null or absent, with observed sample counts where available.

- `execution` counts attempted commands, including failures. Percentiles use the nearest rank across command durations. Results from different scopes describe the workload mix. Use `compare` for an equivalent pair. Test commands may include compilation.
- `outcomes` separates executed passes and failures from blocked, unavailable and reused checks. `reusePercent` is the fraction served by explicit verification result reuse among executed and reused checks. The receipts cannot establish Cargo, Gradle, Dart or OS cache hit rates.
- `contributors` ranks up to ten checks by total execution time. `longestWaits` lists up to five by summed ready wait. `readyWait` starts when the planner can admit a check after its prerequisites. `contendedChecks` counts observed resource conflicts, including other active checks and cooperating processes. Wait time can also include scheduler delay.
- `verification` summarizes each run's summed plan durations, excluding runs without changes. `plansByLevel` separates fast, feature, milestone and release durations. Timing excludes work before plan execution starts and after it ends. `estimatedIdle` measures the time left outside the union of measured command intervals in each plan. Missing or empty timelines are skipped. This includes scheduling gaps and says nothing about a developer's activity.
- `repetition` groups executed checks with unchanged, matching inputs, recipes and concurrency. `repeatPasses` counts later passes following a pass. `afterFailure` counts subsequent attempts after failure and `recovered` counts those that passed. These counts require non-overlapping estimated run windows. Native Android execution is excluded because its device identity is private. `mixedOutcomeGroups` flags groups containing both a pass and failure. Investigate these leads before attributing duplicate work, automatic retries or flakiness.
- Changed or failed runs still consume time, so summaries include their observed costs. `changedRuns` counts runs whose inputs changed during execution.

Receipts are stored under the ignored `.local/verification/evidence/` directory. Only validated local metadata is used. Raw logs, source contents, environment values and device IDs are absent. Earlier timing exports lack the required evidence and cannot be imported for comparison.

Summary commands exit 0 even when information is unavailable. Comparison exits 1 for a missing or incompatible pair. Invalid options exit 2. Run `python -B tool/test_dev_metrics.py` for controlled timeline and ledger tests.
