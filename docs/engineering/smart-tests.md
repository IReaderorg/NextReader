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

## What runs

| Selection | Coverage |
| --- | --- |
| `verify` or `--level fast` | Defaults to changed files. Formats, analyzes and tests the affected side. Rust uses library tests and named integration targets. Flutter uses feature tests and representative callers. |
| `--feature downloads` or `--level feature` | Expands affected features across both clients and engine, including relevant HTTP model, server and Dart contracts. Repeat `--feature` to combine scopes. |
| `--full` or `--level milestone` | Checks the complete Rust workspace, Flutter suites, architecture, tooling, localization, Windows native integration, web build and authenticated loopback server. |
| `--feature cli` | Builds the existing WASM fixture and verifies both command-line programs, the source SDK and the host without launching Flutter. |
| `--level release` | Adds Android and Windows packages, Android unit and package checks, a release web build and a [release benchmark comparison](benchmarking.md). Place a compatible `nextreader-benchmark.json` in the checkout root before running. Missing or incompatible baselines fail the check. |

`test` runs the selected suites without the extra format and analysis passes. Its default is Flutter. The PowerShell command retains its existing `test -TestPath` behavior when no verification scopes are provided. Explicit suites combine with changed files and features. `--rust` and `--flutter` request the entire respective suite. `--web` includes the server tests, contract checks and web build. `--integration` combines web and native checks. Milestone and release keep every required suite and reject narrowing flags.

Native integration uses the project's PowerShell runner. The default is Windows. Supply `-Device` or `--device` with an explicit Android target for an Android run. At milestone or release this adds Android alongside Windows. Windows-only checks report unavailable on incompatible runners. Schedule those checks on Windows. Complete interactive browser, device and source verification for the affected workflows separately, as required by the [project rules](../../AGENTS.md).

## How changes select checks

`--base` implies `--changed`. Use a fetched revision, for example a pull request's merge base. Git compares its tree with the index and checks the working tree separately. The planner includes untracked files unless ignored, both names of a rename and deleted paths. An initial checkout or all-zero base treats the full index as new. Missing history and merge conflicts produce an explicit error. A clean checkout or documentation-only change can yield an empty plan.

The allowlist in [scopes.py](../../tool/verification/scopes.py) associates engine modules, Flutter features, shared components and test targets. Database, contract, networking and shared UI changes widen coverage. Unknown ownership or missing targets trigger broad checks with a reason. Add new owners and related callers there and prove the selection in [test_verification.py](../../tool/test_verification.py). Run `python -B tool/test_verification.py` for offline planner tests.

Use `--compare-full` to audit a focused plan against milestone checks. A dry run lists the additional checks. During execution identical commands reuse their results. The broader suite still runs when a focused test fails. If the focused run passed, `possibleOmissions` lists broader checks returning a failure code. Inspect those checks locally and update the ownership rules for genuine omissions. A missing executable or unsupported runner makes the comparison incomplete.

## Interpreting results

`--json` returns one versioned report with status, change counts and ordered plans. Each plan lists features, reasons, fallback use, check IDs, relative working directories, arguments and prerequisites. Executions add elapsed milliseconds, status, exit codes when available and recovery hints. Results omit raw tool output, changed filenames, absolute SDK paths and device identifiers. Run the identified command locally to inspect detailed failures. Substitute the current device or Cargo target directory for placeholders.

Exit code 0 covers successful checks, a dry run (`planned`) or an explicit empty selection (`no_changes`). A failed, blocked or unavailable check exits 1. Input and discovery errors exit 2. Interruption exits 130. In CI, require a completed milestone with status `passed` before declaring the full suite green.
