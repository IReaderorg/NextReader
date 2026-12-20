# Selecting NextReader checks

Start with a plan. The dry run reads Git status and checks whether test targets exist. It does not install packages, generate bindings, compile code or start devices.

```powershell
./tool/dev.ps1 verify -Changed -DryRun
./tool/dev.ps1 verify -Base origin/main -Changed -Level feature
./tool/dev.ps1 verify -Feature downloads
./tool/dev.ps1 test -Flutter
./tool/dev.ps1 test -Rust
./tool/dev.ps1 test -Web
./tool/dev.ps1 test -Native
./tool/dev.ps1 verify -Changed -CompareFull -Json
./tool/dev.ps1 verify -Full
```

The portable entry point uses the same planner. Run from the repository root with Python 3.11 or later. Use the existing SDK setup described in the [README](../../README.md). Flutter verification uses at most three concurrent test processes. The existing `test -TestPath` launcher remains available for running one widget test without the planner.

```text
python -B tool/dev.py verify --changed --dry-run --json
python -B tool/dev.py verify --feature reader --feature library
python -B tool/dev.py test --changed --base HEAD~1
python -B tool/dev.py test --integration --dry-run
python -B tool/dev.py verify --level release --dry-run
```

## When to add verification tools

Record the observed delay, demonstrated regression or otherwise difficult check, the existing owner and the expected benefit. Prefer a new case or measurement in the existing runner. Compare the same revision or paired base and candidate with the same fixtures, toolchains, build modes and load. Capture time to reproduce, migration checks, any regression caught, maintenance cost and before/after timings where relevant. Report setup separately. Keep the full milestone checks, including independent physical and browser evidence.

## What runs

| Selection | Coverage |
| --- | --- |
| `verify` or `--level fast` | Defaults to changed files. Formats, analyzes and tests the affected side. Rust uses library tests and named integration targets. Flutter uses feature tests and representative callers. |
| `--feature downloads` or `--level feature` | Expands affected features across both clients and engine, including relevant HTTP model, server and Dart contracts. Repeat `--feature` to combine scopes. |
| `--full` or `--level milestone` | Checks the complete Rust workspace, Flutter suites, architecture, the [application contract audit](application-contracts.md) with its required generator stamp, tooling, localization, Windows native integration, web build and authenticated loopback server. |
| `--feature cli` | Builds the existing WASM fixture and verifies both command-line programs, the source SDK and the host without launching Flutter. |
| `--level release` | Adds Android and Windows packages, Android unit and package checks, a release web build and a [release benchmark comparison](benchmarking.md). Place a compatible `nextreader-benchmark.json` in the checkout root before running. Missing or incompatible baselines fail the check. |

`test` runs the selected suites without the extra format and analysis passes. Its default is Flutter. The PowerShell command retains its existing `test -TestPath` behavior when no verification scopes are provided. Explicit suites combine with changed files and features. `--rust` and `--flutter` request the entire respective suite. `--web` includes the server tests, contract checks and web build. `--integration` combines web and native checks. Milestone and release keep every required suite and reject narrowing flags.

Native integration uses the project's PowerShell runner. The default is Windows. Supply `-Device` or `--device` with an explicit Android target for an Android run. At milestone or release this adds Android alongside Windows. Windows-only checks report unavailable on incompatible runners. Schedule those checks on Windows. Complete interactive browser, device and source verification for the affected workflows separately, as required by the [project rules](../../AGENTS.md).

## How changes select checks

`--base` implies `--changed`. Use a fetched revision, for example a pull request's merge base. Git compares its tree with the index and checks the working tree separately. The planner includes untracked files unless ignored, both names of a rename and deleted paths. An initial checkout or all-zero base treats the full index as new. Missing history and merge conflicts produce an explicit error. A clean checkout or documentation-only change can yield an empty plan.

The allowlist in [scopes.py](../../tool/verification/scopes.py) associates engine modules, Flutter features, shared components and test targets. Database, contract, networking and shared UI changes widen coverage. Unknown ownership or missing targets trigger broad checks with a reason. Add new owners and related callers there and prove the selection in [test_verification.py](../../tool/test_verification.py). Run `python -B tool/test_verification.py` for offline planner tests.

Use `--compare-full` to audit a focused plan against milestone checks. A dry run lists the additional checks. Every mandatory milestone check runs again in the broad plan. The broader suite still runs when a focused test fails. If the focused run passed, `possibleOmissions` lists broader checks returning a failure code. Inspect those checks locally and update the ownership rules for genuine omissions. A missing executable or unsupported runner makes the comparison incomplete.

## Parallel checks

The runner places work on up to three concurrent jobs. Each Rust build and the Flutter test runner already have their own bounded workers. Use `./tool/dev.ps1 verify -Feature diagnostics -Jobs 2` or `python -B tool/dev.py verify --feature diagnostics --jobs 2` to cap the total number of simultaneous checks at two. Use `-Jobs 1` or `--jobs 1` to run serially.

The [resource policy](../../tool/verification/resources.py) measures available CPU threads, physical memory and free space at the checkout and Cargo output. With fewer than four threads or less than 5 GiB available memory or storage it keeps a single lane. Unknown capacity defaults to a single lane too. Three lanes require at least eight threads, 10 GiB available memory and 12 GiB free disk. These conservative scheduling thresholds do not exclude any test.

- Build the controlled WASM fixture before Rust tests. Cargo compilers, tests, server builds and the process that consumes that server share a target lease. The fixture cannot be replaced during its use.
- Run Flutter dependency resolution before Flutter checks. Flutter builds, tests, Gradle and platform packages serialize access to their common outputs. Device probes use a separate device lease. With multiple jobs the planner starts this sequence early on native plans, alongside independent checks.
- Tooling, architecture and localization checks can overlap independent builds. A failed prerequisite blocks its dependents. Other checks continue. An unfamiliar command or benchmark runs alone.
- Leases coordinate planner invocations in the same checkout. Manual commands, other checkouts and other programs still need explicit coordination for shared devices, services and output directories. A dry run acquires no leases.
- JSON preserves plan order. Compare `elapsedMs` on the plan with per-step `startedMs`, `elapsedMs`, `waitMs` and `contended` to locate slow or serialized steps. Adding individual durations overcounts overlapping work.

Use `./tool/dev.ps1 verify -Full -Json -ShowProgress` or `python -B tool/dev.py verify --full --json --progress` to watch a long run. Keep stderr separate from stdout. Stderr shows stage IDs, status and elapsed milliseconds, including periodic updates during long checks or waits for another runner. Stdout remains one JSON document. Plain `--json` stays quiet until the final document. Queue time includes waiting for a worker slot or resource before starting. It does not measure Cargo lock waits inside a command.

The [native assets hook](../../app/hook/build.dart) builds a release library per target triple, including for Flutter tests and debug Android probes. Host Rust tests use Cargo's debug profile. The hook normally uses its own output directory but honors a nonempty `CARGO_TARGET_DIR`. Keep that setting consistent across standalone probes and verification. Use an absolute directory specific to the checkout if overriding the default. Changing it or the target ABI may require a cold build. Keep the isolated probe package and fresh completion token on every run.

### Initial Windows measurement

The same six commands covered HTTP model tests, a release build of the compiled WASM fixture, Rust library and diagnostics targets, server tests, pinned Flutter dependencies and the affected widget and HTTP tests. The app and engine input signature stayed identical throughout. Both plans used the same warm Cargo target and Flutter installation, three test workers, 16 logical processors and a stopped emulator. Timings include the PowerShell launcher. The parallel planner measured about 13 GiB of available RAM on its first run.

| Selection | Run 1 | Run 2 | Mean |
| --- | ---: | ---: | ---: |
| `test -Feature diagnostics` before scheduling | 48.506 s | 47.606 s | 48.056 s |
| `test -Feature diagnostics -Jobs 2` | 28.590 s | 39.788 s | 34.189 s |

The two concurrent runs averaged 28.9% less wall time here. Individual compiler and widget timings increased under contention. Two warm samples per condition describe this workload only. An earlier failed run exposed a concurrent SQLite journal close. It was investigated and excluded, then the server suite passed five consecutive runs before measurement. Earlier runs with the emulator active and the initial cold build used different conditions.

## Verification receipts

The planner records Git revision, source digest, environment digest and recipe digests in the report. It checks the input snapshot before and after execution. This includes staged, unstaged and untracked project files. Ignored build output and private profiles are excluded. A changed input fails the check even if every individual command passed. The two snapshots cannot detect a file edited and restored between them. Use the [integration queue](integration-queue.md) to freeze separate candidate trees while other work continues.

The private ledger under `.local/verification/evidence` keeps up to 64 bounded version 1 records. It stores check identifiers, status, exit codes, resource capacity and measured timings. It omits command lines, individual filenames, SDK output, paths, credentials and device IDs. Inspect [developer metrics](dev-metrics.md) for comparisons. An unavailable receipt leaves the underlying test result intact. A dry run neither launches checks nor creates receipts.

Optional `--reuse` or `-Reuse` applies only to focused runs in a clean checkout. It requires the same revision, inputs, environment, ordered checks, recipe, command and level, with matching successful execution evidence. Eligible checks cover Python architecture, localization and HTTP model verification. An absent, corrupted, out-of-date, failed or previously reused result runs again. Runtime, build, network and device work always runs afresh. Full and release plans reject reuse. The full side of `--compare-full` always runs independently.

## Interpreting results

`--json` returns one versioned report with status, change counts and ordered plans. Each plan lists features, reasons, fallback use, check IDs, relative working directories, arguments and prerequisites. Executions add elapsed milliseconds, status, exit codes when available and recovery hints. Results omit raw tool output, changed filenames, absolute SDK paths and device identifiers. Run the identified command locally to inspect detailed failures. Substitute the current device or Cargo target directory for placeholders.

Exit code 0 covers successful checks, a dry run (`planned`) or an explicit empty selection (`no_changes`). A failed, blocked or unavailable check exits 1. Input and discovery errors exit 2. Interruption exits 130. In CI, require a completed milestone with status `passed` before declaring the full suite green.

## Diagnosing the isolated Android check

The Phase 27 run spent 152.321 seconds on a failed Android check and 395.535 seconds on the full plan. The runner retained only the exit code. A separate launch reported an Android activity wait timeout, then completed all 54 tests. The original cause is unknown. A launcher's wait status alone cannot identify a test failure.

The existing probe and verification runner need one bounded failure summary to distinguish build or installation, launch, process exit, log access, timeout and failed cases. The expected benefit is avoiding an entire device replay just to locate the stage. The maintenance cost is keeping the test-only completion marker, PowerShell poller and Python allowlist in agreement. Only fixed labels and bounded case numbers belong in the report. Keep device logs and test descriptions out of it.

The regression tests simulate process output and an Android launcher with no phone attached. All eight stage examples originally returned generic advice. The fake launcher also exposed unrelated log text and accepted an altered success line. With exact matching, all three tests pass. A timeout number counts completed results and a failed case number starts at one. Replay with `./tool/dev.ps1 native -Device <id>` on the designated probe. The marker cannot override a failing exit status.

## Reproducing failed Cargo checks

The Phase 14 and 15 Windows runs both returned Cargo exit 101 without a target. The Phase 15 failure arrived after 172.709 seconds of workspace tests. A separate Clippy run was also necessary to identify 18 assertions in one storage suite. The existing verification runner can narrow local reproduction by extracting Cargo's final target hint. This costs a bounded scan of test output and a tracked-file check on failure. Changes in Cargo's summary wording may require updating its fixtures. An unrecognized result keeps the original exit code and generic advice.

The runner recognizes workspace test and library failures and Clippy compile summaries. A hint names only a known workspace package and a matching integration target tracked by Git. It uses fixed Cargo options, retains warnings as errors for Clippy and never executes log contents. For an untracked or unrecognized test it can suggest just the package. Run the command from `engine`. Use the original plan for full verification.

Replaying the captured server failure selected `cargo test --locked -p nextreader_server --test server`. The failing case passed in 0.12 seconds after correction using its exact test name on that target. The original workspace covered additional packages. The storage suite was untracked during development, so the Clippy hint stopped at the engine package. The unit tests also cover tracked targets, unrelated paths, long lines, malformed messages and success with misleading diagnostics.

## Reproducing a failed Flutter suite

On a failed expanded Flutter report, the runner looks for the final failing test files and prints a command to run from `app`. The hint accepts up to eight tracked `test/..._test.dart` paths. It discards raw lines, local paths and test descriptions. The receipt stores the status and exit code only. Unrecognized or missing reports retain the generic hint. A hint never changes the exit code or counts as a successful rerun.

Use `-ShowProgress` in PowerShell or `--progress` in Python to see that same safe replay command on stderr as soon as the Flutter suite fails. Independent checks and device work continue. In one Windows run the final report arrived 263.984 seconds after the Flutter failure. A scheduling test now asserts that the command precedes later device work, without a timing threshold. Resolve the cause in a separate scope while the runner verifies its original inputs. Rerun the full gate on the integrated fix.

This addresses a real review delay. A Persian settings image change failed a 213-second mixed run. Finding the case by replaying the complete Flutter suite took another 109 seconds. The isolated visual suite reproduced it with the tracked path hint in 7.5 seconds on the same host. These are separate workloads. The benefit is smaller reproduction scope. Keep the complete milestone gate after fixing the issue. Inspect Flutter's ignored `failures` images locally and approve only the intended reference changes.
