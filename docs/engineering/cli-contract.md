# NextReader automation contract v1

Use the [terminal guide](cli-reference.md) for installation and arguments. Invoke a specific executable with an argument array and `--json`. Pass `--quiet` to suppress progress. Read exactly one UTF-8 JSON object from stdout. Stderr is for human progress, build messages and timings. Keep streams separate and check both the process status and the document. An OS failure, hard kill, broken pipe or failed launcher may leave no complete document.

```json
{"version":1,"command":"config get","ok":true,"result":{"key":"page-size","value":64}}
```

```json
{"version":1,"command":"parse","ok":false,"error":{"code":"invalid_input","message":"Invalid arguments.","hint":"Use --help on the command to check values and required options."}}
```

The integer `version` identifies the envelope. `command` contains canonical subcommand names separated by spaces. Arguments, filenames, search terms and flags never form this identifier. Special identifiers include `parse`, `help`, `version`, `completion` and `internal`. Successful commands return `ok: true` and a command-specific `result`. Failures return `ok: false` and an `error` object with a stable `code`, human `message`, remediation `hint` and optional safe `details`. Localized prose may change. Match codes, tolerate unknown fields and reject unsupported contract versions. Maintain additive changes within a version. Breaking changes require a version increment and compatibility tests.

| Exit | Code | Automation response |
| --- | --- | --- |
| 0 | success | Check any returned state, such as database health or a preview. |
| 1 | `engine` | Inspect diagnostics before retrying. |
| 2 | `invalid_input`, `limit` | Correct arguments or use a smaller workload. |
| 3 | `not_found` | Check the profile, file or identifier. |
| 4 | `permission`, `confirmation_required`, `consent_required`, `verification_required` | Obtain the specific authorization or interactive verification. |
| 5 | `busy`, `conflict` | Check ownership and current revision before retrying. |
| 6 | `damaged`, `storage` | Keep the original data. Check space, integrity and recovery options. |
| 7 | `unavailable` | Check platform support, provider and selected mode. |
| 8 | `incompatible`, `regression` | Review the format, schema or benchmark comparison details. |
| 9 | `contract`, `architecture_regression` | Check client and server agreement or inspect the failing [architecture rules](architecture-checks.md). |
| 124 | `timeout` | Check for completed changes before adjusting the deadline. |
| 130 | `interrupted` | Preserve any checkpoint and inspect current state before resuming. |

## Selected payloads

The v1 `backup preview` result adds `previewId`, an opaque lowercase hexadecimal string of length 64. Use it unchanged in `backup restore --preview-id`. Mismatches return `conflict` (5). Malformed IDs and budget errors use `invalid_input` or `limit` (2). The caller must handle a missing field on older binaries explicitly. A checked request cannot fall back to an unchecked server method. See [restore approval](transfer-cli.md#archive-workflow).
- [Module inspection](source-cli.md) reports `id`, `name`, `language`, `version`, `sha256` and declared `origins`. Source browsing uses one-based provider pages and offset cursors within the page. A null book key means the key was withheld. Interactive challenges return `verification_required` without solver state.
- `download status` returns job counts `total`, `queued`, `paused` and `failed`. `pending` counts remaining chapters. Use `download list` for `bookId`, per-job counts, state and a bounded failure category. Treat work delegated to the server as active until a new snapshot confirms otherwise.
- [Update](update-cli.md#results-and-recovery) reports confirmed saves as `refreshed` and new chapters as `added`. On partial failure read the aggregate in `error.details`. Inspect any `unconfirmedBookId` before retrying. Do not retry an entire batch blindly.

- A recorded operation can include an optional top-level `operationId` on success or error. Treat it as opaque. A missing ID is valid. `trace show <id>` accepts 32 lowercase hexadecimal digits and returns `operationId` and an `events` array in completion order. Each retained event includes `version`, `id`, `atMs`, `layer`, `operation`, `elapsedUs` and `success`. Failure codes and detailed metrics are conditional.
- `diagnostics configure` returns the previous and requested levels, preview flag, clearing decision and retained event count before the change. `diagnostics performance` returns `level`, `eventCount` and `items`. Units are encoded in field names. `diagnostics export` reports `saved`, `dryRun` and `bytes`. Its file has a separate `version` and `diagnostics` object. See [retention, privacy and limitations](diagnostics.md).

- [Library operations](library-cli.md) use stable book IDs, zero-based chapter `index`, one-based `chapter` and page fields `items`, `offset`, `nextOffset`. Follow a non-null cursor with the same options. Chapter text cursors count UTF-8 bytes and always end on a character boundary. Notes and quotations omit their private text unless explicitly selected.
- [File operations](transfer-cli.md) report format, counts and byte sizes. Import previews return a null book ID. Archive inspection, preview and restore return the engine's compatibility `report` and a separate `applied` flag. Callers must inspect the flag before assuming a write.
- [Integration commands](integrations-cli.md) list redacted metadata. Rules omit terms and replacements. Voice lists return a `revision` and one-based `voice` numbers. Pair them when selecting a profile. Speech synthesis returns a nullable `nextOffset` in UTF-8 bytes and reports audio length only after publication.
- `translation queue` returns the pause state with a page of task metadata. A durable job `id` identifies the retry target. A temporary attempt identifier is private to the engine and transport. A failed delivery can leave an accepted job active. Recheck status before resubmitting. A timeout does not guarantee rollback at the provider.
- A missing transmission approval returns `consent_required` (4). A revision or destination change can return `conflict` (5). Never derive consent from a successful inspection, dry run or previous invocation.

- `doctor` returns the CLI version, target platform, operating mode, developer-profile flag, offline diagnostic capability, target schema and a `database` summary. `diagnostics` adds build information, available threads and executable size when available.
- `database info` and `database verify` return `schemaVersion`, `targetSchema`, `status` and nullable `counts`. The latter runs integrity and relational checks. `migration-status` omits counts. A zero schema number means the version was unavailable. Known statuses are `counted`, `healthy`, `missing`, `busy`, `timedOut`, `unavailable`, `needsUpgrade`, `newerSchema`, `damaged` and `inconsistent`.
- `config list` returns the allowlisted keys as a dictionary. `get` and `set` return `key` and typed `value`. A set also returns `dryRun`. The timeout value has an explicit duration suffix.
- `dev profile inspect` returns a synthetic recipe, its version and aggregate database checks. `dev scenario run` returns the scenario names and number passed. `dev migration test` reports historical versions, current version, rollback and repeat-open checks. See [fixtures](fixtures.md).
- `dev scenario run` includes `skipped` for explicitly identified missing prerequisites. A retained failed scenario has `error.details.reproductionId`. With `--record`, look for `recordings` on success. Use [reproduction IDs](reproductions.md) only within the owning developer home. A successful replay can differ from an earlier failure. Check `matchesRecording` separately from the exit status.
- [Snapshot](fixture-snapshots.md) metadata includes `snapshot`, `fixtureVersion`, `engineSchema`, `fixture` and `databaseBytes`. A header listing does not establish payload integrity. Run `inspect` before relying on an existing package.
- [Developer metrics](dev-metrics.md) filter local receipt information by check category. The CLI requires `--project` to invoke a trusted checkout, includes no command arguments in the result and refuses comparisons when the verification inputs are incompatible.
- `benchmark` reports use a separate `reportVersion`, an environment and fixture `identity` and an ordered `cases` array. The immutable baseline file contains the report itself. A regression returns the current report and comparison in `error.details`. See [measurement definitions](benchmarking.md).
- Service simulations return only their public state. Private activation material never belongs in the JSON envelope. See [lifecycle and faults](services.md).

## Privacy and retries

Diagnostics, errors and progress omit provider bodies, source text, personal paths, database records and secret values. Application results can contain explicitly requested library information. Treat those results and exported files as private. Never pass credentials as command arguments, record unfiltered application output in CI logs or attach diagnostic data to a remote report without consent. Validate the response before replacing a downstream artifact. A timeout or interrupted network connection does not establish that the server rolled back a completed transaction.
