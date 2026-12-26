# Omnira terminal guide

[Automation contract](cli-contract.md) · [Library and reading](library-cli.md) · [Sources and downloads](source-cli.md) · [Library update](update-cli.md) · [Files and recovery](transfer-cli.md) · [Translation, speech and accounts](integrations-cli.md) · [Test libraries](fixtures.md) · [Service simulations](services.md) · [Benchmarks](benchmarking.md) · [Capability matrix](capability-matrix.md)

The terminal program runs the Rust engine directly or uses the local Omnira server. It builds independently of the Flutter SDK and the Windows WebView. The separate `nextreader-source` utility retains its existing arguments and provider-development workflow.

Use [checked reading progress](library-cli.md) when another reader can edit the same book. Review available guest choices with [source filters](source-cli.md). For [storage cleanup and health repair](storage-cleanup.md), keep the review ID with its selection, confirm explicitly and start a fresh review after a conflict. Repair queues a paused replacement. Network work needs a separate consented resume.

## Build and install

Use the Rust version in `engine/rust-toolchain.toml`, Cargo and your platform's native compiler and linker. On Windows use the MSVC C++ build tools. Linux needs a C toolchain and macOS needs the Xcode command line tools. SQLite is bundled. Run these commands from the repository root.

```sh
cd engine
cargo build --locked --release -p nextreader_cli
cargo install --locked --path cli --root ../.local/cli-install
cd ..
```

The build produces `engine/target/release/nextreader` or `nextreader.exe` unless `CARGO_TARGET_DIR` is set. The install step puts a separate copy in `.local/cli-install/bin`. For packaged downloads, verify the SHA-256 sidecar and extract into a private, fresh directory. On Unix allow execution of the extracted binary. Select that directory explicitly or add it to your terminal's search path. The Windows Flutter application also has a file named `nextreader.exe`. Keep the applications in separate directories and check `Get-Command nextreader` or `command -v nextreader` before using scripts.

```powershell
$env:PATH = (Resolve-Path .local/cli-install/bin).Path + [IO.Path]::PathSeparator + $env:PATH
nextreader --version
nextreader --help
nextreader database verify --help
nextreader completion powershell
```

```sh
export PATH="$PWD/.local/cli-install/bin:$PATH"
nextreader --version
nextreader completion bash
```

Completion also supports `elvish`, `fish` and `zsh`. Review the generated script before placing it in your shell's completion directory. With `--json`, the script is in `result.script`.

## Start without application data

The following example creates an independent developer library. Choose a fresh name. The ordinary application and its saved accounts are never required.

```sh
nextreader dev profile create cli-demo --preset small
nextreader --profile cli-demo doctor
nextreader --profile cli-demo diagnostics --json
nextreader --profile cli-demo database info
nextreader --profile cli-demo database migration-status
nextreader --profile cli-demo database verify
nextreader --profile cli-demo library list --page-size 5
nextreader --profile cli-demo book chapters 1
nextreader --profile cli-demo category rules apply --dry-run
nextreader --profile cli-demo category rules review
nextreader --profile cli-demo backup create --dry-run
nextreader --profile cli-demo config list
nextreader --profile cli-demo config get page-size
nextreader --profile cli-demo config set page-size 32 --dry-run
nextreader --profile cli-demo config set page-size 32
nextreader --profile cli-demo config set locale es
nextreader --profile cli-demo --locale en doctor
```

The CLI configuration is versioned separately in `nextreader-cli.v1.json`. Its complete allowlist is `page-size` (1–128, default 64), `locale` (`en` or `es`) and `timeout` (default 300 seconds). Concurrent updates take a lock and re-read the current configuration. Credentials, provider settings, source permissions and application preferences do not belong in this file. Preserve an unrecognized or damaged file for review.

To apply the exact category matches you reviewed, pass the returned
`previewId` to `category rules apply --preview-id ID` with the same profile.
A changed plan requires another review. The previous `apply --dry-run`
command is still available for counts alone.

## Choose a library

| Option | Selection |
| --- | --- |
| `--profile NAME` | Choose an existing isolated developer profile by name. See [fixtures](fixtures.md) for generation and reset. |
| `--data-dir DIR` | Select a local directory containing `library.sqlite3`. Mutually exclusive with `--profile`. |
| Neither | Resolve the server's data directory. An explicit `NEXTREADER_DATA_DIR` wins. Otherwise the server uses its OS application-data location. |
| `--mode auto` | Default. Use a valid active registration in this directory or the local engine when no registration is active. |
| `--mode local` | Use only the local engine. A live application can block ownership. Read-only diagnostics use a separate SQLite probe. |
| `--mode server` | Require the selected directory's running loopback instance. There is no host search or fallback to another library. |

A server holds a profile lease and publishes its loopback endpoint. The CLI confirms the instance on the same connection before sending the request body. Stale registrations are ignored. Invalid active registrations, LAN-only listeners, identity changes and connection failures stop the request. An in-flight operation is never replayed automatically. A device, remote server or forwarded port cannot stand in for the selected local directory. Directory permissions are part of the trust boundary. Keep the directory private and never accept a data directory from an untrusted archive.

`doctor`, `diagnostics`, `database info` and `database migration-status` report what is present. Success means the inspection completed. Check the returned database status. Use `database verify` for a failing exit on a missing, busy, incompatible or damaged database. These checks do not repair, initialize, migrate, sign in, contact providers or reveal library text. An old schema requires a supported upgrade path after taking a backup.

When a privacy lock is enabled or the selected vault cannot be interpreted, the CLI refuses content and edits. It cannot perform an interactive unlock. Aggregate diagnostics remain available for recovery. On Windows this includes both the server vault and the desktop application's user-bound vault for its standard profile. Never move or delete a vault to recover access.

Local application operations acquire ownership before opening a database connection. A running native app may therefore return `busy` even for a list. With a registered loopback server, choose `auto` or `server` to share that process. The CLI will not create or upgrade a database during an inspection. Only validated imports and confirmed restores can initialize a new library. An orphaned journal blocks creation.

## Options and automation

See [local diagnostics and operation traces](diagnostics.md) to inspect worker state, storage, cache totals and database health, correlate one command with the server, or export a redacted report. Tracing is optional and disabled by default.

| Option | Meaning |
| --- | --- |
| `--json` | One versioned JSON result or error on stdout. See the [contract](cli-contract.md). |
| `--verbose`, `-v` | Additional progress and elapsed time on stderr. |
| `--quiet`, `-q` | Suppress progress and normal human output. Errors and JSON remain. Incompatible with verbose. |
| `--dry-run` | Validate or preview supported changes. A preview is not an authorization to write later. |
| `--yes` | Explicit confirmation for an operation which requires it. |
| `--consent` | Explicit permission for one requested provider operation. Installation still requires reviewed origins. Approval to modify data uses `--yes` separately. |
| `--timeout 30s` | Cooperative deadline from 1 ms to 24 h. Bare numbers represent seconds. Accepts `ms`, `s` and `m`. |
| `--page-size 32` | Override the current profile's bounded result page size where supported. |
| `--locale es` | Select English or Spanish for localized human labels and failures. Command syntax, help text and technical identifiers remain stable. |
| `--no-color` | Disable ANSI color. The CLI also respects `NO_COLOR` and non-interactive output. |
| `--help`, `--version` | Inspect usage or binary version without opening a library. |

Use Ctrl+C for cooperative interruption. A parser, database commit or OS call already in progress may need to finish. Recheck state before retrying a mutation, especially after losing a connection. A profile generation is published only after validation. The service simulator is a separate, time-limited worker. Run `dev services stop` before replacing a running executable on Windows.

## Work offline or delegate a download

```sh
nextreader source list --json
nextreader download add --book 42 --unread --enqueue-only
nextreader download status --json
nextreader --mode server download resume --book 42 --consent --wait
nextreader library update --dry-run --json
```

Choose the target profile before running these examples. An enqueue-only selection is paused. Local work runs in the foreground. An authenticated server can keep a job running after the CLI returns. [Queue ownership](source-cli.md#run-and-recover-queue-jobs) describes what happens to each mode on exit. [Linked library refresh](update-cli.md) updates chapter lists without fetching chapter bodies.

## Save a private notebook locally

```sh
nextreader --mode local annotations export --book 42 --output notes.md --notes-only --dry-run
nextreader --mode local bookmarks export --book 42 --search forest --output bookmarks.txt
```

Choose a new `.md` or `.txt` path. Omit `--dry-run` to save. Both commands
can filter by `--search`. Annotations also accept a one-based `--chapter`,
`--color` from 0 to 5 and `--notes-only`. The file can include private
excerpts and notes. Terminal output omits their contents and the path.

## Inspect integrations before sending data

```sh
nextreader rules list --book 42
nextreader translation queue
nextreader translate --book 42 --chapter 10 --target fa --dry-run
nextreader speech profiles
nextreader sync status
nextreader sync conflicts
nextreader tracking list --book 42
```

Configure the provider and account in the reader. Review the saved destination and scope before supplying `--consent`. A dry run makes no provider request. For [jobs, credentials and recovery](integrations-cli.md), check the command-specific requirements. A translation key can only enter the local CLI through a pipe.

## Reproduce a workflow

```sh
nextreader --json dev diagnostics
nextreader dev fixture create --books 10000 --chapters 100000
nextreader dev scenario list
nextreader dev scenario run library-roundtrip
nextreader dev scenario run --all
nextreader --json dev scenario run reader-settings --record
nextreader dev reproduce REPRODUCTION_ID --dry-run
nextreader dev fixture snapshot create baseline --preset small
nextreader --profile worker-a dev fixture snapshot restore baseline
nextreader dev migration test
nextreader dev contracts verify
nextreader dev contracts verify --project "$PWD" --json
nextreader dev contracts coverage --project "$PWD" --json
nextreader dev contracts diff --project "$PWD" --base HEAD --json
nextreader dev architecture check --project "$PWD" --base HEAD --json
nextreader dev architecture report --project "$PWD" --json
nextreader dev architecture dependencies --project "$PWD" --json
nextreader benchmark startup --iterations 9
nextreader benchmark all --json
```

[Contract verification](application-contracts.md) without a project runs paired native and server operations on temporary libraries. For source checks, give `--project` an absolute path to a trusted checkout. That mode executes its Python tools. `coverage` lists static exposure and gaps. `diff` compares source contracts against a Git revision. Test platform behavior separately.

The [architecture commands](architecture-checks.md) share the same trusted checkout requirement. Use `check` to fail on new blocking issues. Use `report` or `dependencies` for counts, including inherited findings. For file locations run `python -B tool/architecture.py report` in the checkout. The command-line report includes no local paths or source text.

See the [fixture guide](fixtures.md) for scenario scope, the [service guide](services.md) for controlled loopback failures and the [benchmark guide](benchmarking.md) for fixture compatibility and regression thresholds. Use the actual Flutter clients for visual interaction, platform credentials, WebView challenges, files, Android services and lifecycle behavior.

The [scenario list](scenarios.md) describes the 13 standalone cases and the optional controlled, compiled WASM workflow. [Reproductions](reproductions.md) store a private, bounded record of eligible failures or explicitly recorded passes. [Fixture snapshots](fixture-snapshots.md) give each worker an independent writable copy. Both are developer-only operations.

To inspect repository verification timings, use [developer metrics](dev-metrics.md) with an explicitly trusted absolute checkout path. For example, from a trusted checkout in PowerShell, run `nextreader --json dev metrics tests --project (Get-Location).Path`. The command invokes that project's Python tooling. It is never required for ordinary application operations.

## Repository shortcuts

```powershell
./tool/dev.ps1 cli -CliArgs 'dev','diagnostics' -Json
./tool/dev.ps1 benchmark
./tool/dev.ps1 benchmark -CliArgs 'search','--books','10000' -Json
./tool/dev.ps1 verify -Feature cli
```

```sh
python -B tool/dev.py cli dev contracts verify --json
python -B tool/dev.py benchmark library --books 10000 --json
python -B tool/dev.py verify --feature cli
python -B tool/examples/verify_library.py .local/cli-install/bin/nextreader
python -B tool/cli_package.py --output .local/packages
```

The CLI shortcut builds a debug executable. The benchmark shortcut builds a release executable and defaults to all groups. Both use the exact binary reported by Cargo and preserve the caller's working directory. Running a shortcut may compile code even when the application command is a dry run. The packaging helper checks dependency separation, emits a ZIP and checksum, then runs the extracted binary against disposable data. Choose a fresh output directory for each package. No command publishes a release.

The Python example runs the process with a disposable home. Append `.exe` to the executable name on Windows. The read-only PowerShell example uses an existing synthetic profile. Run `./tool/examples/inspect_profile.ps1 -ProfileName cli-demo` after creating the example profile.
