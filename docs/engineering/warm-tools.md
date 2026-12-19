# Reuse development resources

Use `warm status` to see whether a resource is available and `warm check` when an unavailable resource must stop a script. Both default to the web build. Repeat `--resource` to select more than one. The commands never build, install, restart or stop anything. Active probes require `--probe` and an explicit, current [workspace reservation](workspaces.md). They use its runtime and name for isolation.

```sh
python -B tool/dev.py warm status --json
python -B tool/dev.py warm check --resource web --resource gradle --json
```

`status` exits 0 after reporting readiness. `check` exits 1 if any selected resource is unavailable, busy, stale or unverifiable. Invalid arguments exit 2. JSON includes `schemaVersion`, `ready` and a `resources` object keyed by selection. Each row has a boolean `ready` and a stable `reason`. IDs, local paths, command output, browser pages and ports stay out of these reports. A result describes only the instant of the check. Run the normal checks again before integrating a milestone.

## One isolated preview

Create one reservation and use a separate PowerShell session for the server. Use the same checkout and toolchain settings in each terminal. Keep personal profiles and credentials outside the workspace.

```powershell
python -B tool/dev.py workspace create --name reader --feature reader --scope app/lib/features/reader --server --browser --device --isolated-build
$worker = Join-Path (Get-Location) '.local/workspaces/reader'
$env:NEXTREADER_DEV_HOME = Join-Path $worker 'home'
$env:CARGO_TARGET_DIR = Join-Path $worker 'cargo'
python -B tool/dev.py cli --help
./tool/dev.ps1 serve -Name reader
```

From another terminal, check the server before opening the reserved loopback address shown by `workspace status`. After a Dart-only change, run the web cache check or build. Reload an existing tab once the files are current.

```powershell
python -B tool/dev.py warm check --name reader --resource server --probe --json
python -B tool/dev.py cache ensure
python -B tool/dev.py warm check --name reader --resource server --probe
```

The launcher records a digest of a successful debug CLI artifact and its source inputs when `NEXTREADER_DEV_HOME` points inside the checkout's workspace directory. An isolated reservation requires its own `cargo/debug` artifact. Other reservations support Cargo's standard `engine/target` or a developer target named `.local/*target`. An absent, changed or unsupported artifact produces a miss. Prepare a current artifact with `python -B tool/dev.py cli --help` under the workspace environment. An existing receipt never replaces Cargo's normal build checks.

`serve -Name` obtains the data directory, port and optional isolated target from the reservation. It refuses separate bind, data directory, release or LAN overrides. The probe requires the current web manifest, asks the CLI to use server mode and checks the reserved port before connecting. The ordinary loopback instance handshake must match, along with a launcher fingerprint covering the runtime, Rust inputs and build settings. The server reads static files on each request, so a completed web rebuild preserves a healthy server. Rust changes or a replaced reservation invalidate its fingerprint. If needed, finish your own server with Ctrl+C in its terminal before restarting. Inspect any unknown listener separately.

## Check only what you intend to use

Select the requested resources explicitly. A missing `--probe` returns `probeRequired` for live resources. No name, URL, port, path, process ID or browser session is discovered by scanning.

| Resource | What a successful check means |
| --- | --- |
| `web` | The same input and output fingerprints used by `cache ensure` match under the build lease. |
| `gradle` | The project's wrapper-version cache has file hashes and execution history at least as recent as the monitored build scripts. Gradle decides which tasks to reuse. The daemon state stays `unknown`. |
| `server` | The workspace server answered a scoped read-only doctor request. The library is uninitialized or readable at the supported schema. |
| `profile` | The CLI recognized this workspace's [developer profile](fixtures.md), fixture version and expected preset. Its SQLite integrity check passed. The profile may have edits. Reset or clone a fixture for clean-state tests. |
| `services` | The [synthetic service](services.md) answered its authenticated control check under the workspace's name and home. The protocol and requested preset match. `expired` and `retryable` always require an explicit fresh service because earlier calls affect them. |
| `browser` | A Chromium browser answered from the isolated `browser/` profile with a matching ephemeral debugger identity. Launch it separately with that user data directory and `--remote-debugging-port=0`. This check reads only the version endpoint. It never enumerates tabs or proves a page has loaded. |
| `android` | The exact selected device is booted and matches the requested kind. Physical hardware is the default. Pass `--emulator` only for an explicitly selected emulator. A Samsung phone reports `kind: physical` and `samsung: true`. |

For a configured workspace, use these checks independently. Create the profile or start the simulator explicitly through the CLI if needed. Set `NEXTREADER_DEV_HOME` and, for an isolated build, `CARGO_TARGET_DIR` as above before using those CLI commands.

```powershell
python -B tool/dev.py warm check --name reader --probe --resource profile --fixture small
python -B tool/dev.py warm check --name reader --probe --resource services --preset success
python -B tool/dev.py warm check --name reader --probe --resource browser
python -B tool/dev.py warm check --name reader --probe --resource android --device $Device --json
```

Supply the connected phone's exact transient identifier in `$Device`. The Android check requires the reserved device lane and an existing local ADB daemon on its standard port. It performs a protocol check and reads only boot, virtualization and manufacturer properties. It cannot authorize, pair, enumerate or install. Network device selectors are unsupported. Keep identifiers out of scripts, reports and version control.

A `busy` result protects a concurrent build, device run or workspace change. `unverified` covers missing or invalid ownership records and failed probes. Check the reservation and its age, then refresh it using the ordinary workspace workflow. Preserve unrelated data and leave unrecognized processes alone. The helper does not establish a fresh simulator history, a running Gradle daemon, a verified APK or an end-to-end UI result.
