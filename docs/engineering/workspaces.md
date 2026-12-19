# Parallel development in one checkout

Reserve files for each worker before editing. The coordinator keeps ownership of shared contracts, schema changes, generation and final verification. Each worker reads the [project rules](../../AGENTS.md), [architecture](../../ARCHITECTURE.md) and [engineering roadmap](../engineering-roadmap.md).

## Reserve a task

```powershell
./tool/dev.ps1 workspace -Status
./tool/dev.ps1 workspace -Create -Name downloads -Feature downloads -Scope engine/src/data/downloads.rs,engine/tests/downloads.rs -DryRun
./tool/dev.ps1 workspace -Create -Name downloads -Feature downloads -Scope engine/src/data/downloads.rs,engine/tests/downloads.rs
./tool/dev.ps1 workspace -Create -Name reader -Feature reader -Scope app/lib/features/reader -Server -Browser
./tool/dev.ps1 workspace -Status -Json
```

The portable equivalent uses Python 3.11 or later.

```sh
python -B tool/dev.py workspace create --name downloads --feature downloads --scope engine/src/data/downloads.rs --scope engine/tests/downloads.rs
python -B tool/dev.py workspace status --name downloads --json
python -B tool/dev.py workspace verify --name downloads --dry-run
python -B tool/dev.py workspace verify --name downloads
```

Use one form of the commands. Choose a project feature from [smart tests](smart-tests.md). Names start with an ASCII letter or digit and accept letters, digits, underscores and hyphens up to 48 characters. They are stored in lowercase. Supply 1–32 explicit repository-relative file or directory paths. Absolute paths, traversal, links, generated bindings and build outputs are rejected. File and directory claims include descendants and compare without regard to case. A planned path may be reserved before it exists.

The registry lives under the ignored `.local/workspaces/` directory. The tool records reservations in this checkout only. It never creates or removes a Git worktree, switches branches, commits edits or rewrites source files. This workflow shares the existing branch and dependency caches to avoid additional checkouts and large duplicate builds. Cooperating workers must honor assignments. A direct editor, Git command or separate checkout bypasses these reservations. Use an independently managed worktree if separate branch history or incompatible SDK configurations are essential. Coordinate shared hardware and generated contracts across checkouts separately.

## Shared resources

Use the [warm service checks](warm-tools.md) to check a reservation against the current build, scoped server, synthetic service, browser or explicitly selected Android device. Keep profiles and ports separate even with a shared build cache. Create independent fixture copies with [snapshots](fixture-snapshots.md).

| Resource | Reservation and use |
| --- | --- |
| Schema | SQL files and the SQLite schema owner share one reservation. One worker coordinates schema numbering and migrations. |
| Contracts | Engine API, server routes, Dart bridge and model generator scopes share a reservation. Only the assigned coordinator regenerates bindings. |
| Server | `-Server` or `--server` selects an unused loopback port and creates a separate `server/` data directory. |
| Browser | `-Browser` or `--browser` reserves the browser session and creates an empty `browser/` profile directory. Use it as the browser's user data directory. |
| Device | `-ReserveDevice` or `--device` reserves the shared emulator or phone lane. No personal device ID is stored. Choose the actual device explicitly when performing a device run. |
| Build output | Workspace verification holds one checkout-wide build lease. For an independent Cargo target, request `-IsolatedBuild` or `--isolated-build` at creation. This costs a separate build and extra disk space. Flutter, Gradle and the WASM fixture still share checkout paths. |

Use the port and relative runtime directory reported by status. For a server reservation, supply `127.0.0.1` and that port to `serve -Bind` and the workspace's absolute `server/` directory to `-DataDir`. Launch it only when the shared web build is idle. Port assignment is advisory. The OS socket closes after allocation. If `portBusy` appears, check who owns the service. Avoid connecting to an unidentified listener or selecting another workspace's data. The helper never starts or kills servers, browsers or devices.

## Verify a worker

Record the worker's feature, reserved paths, pinned base and head, prerequisites, focused checks, limitations and next step. For local commits, the [integration queue](integration-queue.md) can test disjoint changes and isolate a failing subset. Keep development outside a frozen candidate. Recheck the integrated result after applying changes. A workspace reservation does not lock the Git index.

```powershell
./tool/dev.ps1 workspace -Verify -Name downloads -DryRun
./tool/dev.ps1 workspace -Verify -Name downloads
```

The preview lists the planned check IDs. It does not build the application, create profile data or prove that a developer CLI has been built. Actual verification calls the portable feature verifier with the assigned feature and any additional database or bridge checks the reservation requires. It expects every planned check to pass. A busy lease, missing or malformed report, failed check or unsupported platform cannot count as success. Coordinate standalone builds and device runs with the other workers because only workspace verification takes this lease.

Verification creates an owned runtime directory on first use. The child receives a private `temp/` directory for test databases and temporary files, and `NEXTREADER_DEV_HOME` points to its own `home/`. For a separate, explicitly launched developer CLI process, set that variable to the same absolute home in that process and use the worker name as its developer profile. Let the CLI manage its own profile format. Keep real libraries, browser sessions and credentials out of these directories. The coordinator runs the complete [milestone checks](smart-tests.md) and live workflow checks after integration.

## Release safely

```powershell
./tool/dev.ps1 workspace -Cleanup -Name downloads -DryRun
./tool/dev.ps1 workspace -Cleanup -Name downloads -Yes
```

```sh
python -B tool/dev.py workspace cleanup --name downloads --dry-run
python -B tool/dev.py workspace cleanup --name downloads --yes
```

Status marks a reservation stale after 24 hours without creation or verification. Contact its owner before release. It stays reserved until explicit cleanup. Cleanup refuses pending scoped edits, active verification, occupied ports, damaged ownership markers and nonempty runtime directories. Finish the edits, stop workspace services, and preserve any needed data outside the runtime. Leave the owned subdirectories empty. The helper only removes known empty directories and its own marker. It never recursively deletes data. Inspect unregistered entries manually after interruptions. Registry and lease files remain for subsequent work.

Add `--json` or `-Json` for machine-readable results. Exit 0 means the requested action succeeded, including a preview. Exit 1 means verification failed. Exit 2 reports invalid input, conflicting ownership or unsafe state. Exit 130 indicates interruption. Run `python -B tool/test_workspaces.py` for synthetic Git, lease, loopback and subprocess tests.
