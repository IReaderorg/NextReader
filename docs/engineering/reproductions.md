# Reproduce a scenario

A failed [standalone scenario](scenarios.md) can return a `reproductionId` in its error details. Run the same case in a fresh temporary library with that ID. A successful replay after a fix can differ from the original failure.

```sh
nextreader --json dev scenario run download-and-read --record
nextreader --json dev reproduce "$ID" --dry-run
nextreader --json dev reproduce "$ID"
nextreader --json --verbose dev reproduce "$ID"
```

Set `ID` to the 32 lowercase hexadecimal characters in `error.details.reproductionId` for a failure or `result.recordings[0].reproductionId` for an explicitly recorded pass. The ID is the original operation ID. It has no path or command syntax.

The preview validates the recorded inputs and shows the planned scenario, seed, fixture version, revision and historical results. It starts no service and creates no library. An actual replay uses the current binary and the same typed operations as a normal scenario run. It neither checks out the recorded revision nor changes the recording. Only the scenarios for translation retry, speech and sync reconnection open listeners. Those use the existing [loopback simulators](services.md) on newly assigned ports.

## Read the result

- `replayed` indicates whether execution took place. `matchesRecording` compares the sequence of successful assertions, failed stage and error category. The current attempt determines the exit code. For a failure, these fields appear in `error.details`.
- `sameRevision` compares the build revision recorded at capture with the current one. It is null if either binary lacks a validated revision. A matching revision does not establish that local edits or platform conditions match.
- `assertions` contains the successful checks in the recording. Compare `observedAssertions` and, for failures, `recordedFailure` and `stage`. Timings, port numbers, scheduling and service latency can change across runs.
- `--verbose` includes up to 16 recorded timing events. Each row has the same operation ID. Event names and errors use the engine's closed vocabulary. Messages, HTTP bodies, headers, source identifiers, library contents, URLs, profile paths and credentials are excluded.

## Control recording

The default stores only genuine failed checks or operations in standalone cases. `--record` also saves successful standalone runs. `--no-record` disables capture and temporary tracing. These options are mutually exclusive. Passing runs without `--record` leave the developer home untouched. A failed capture cannot replace the original scenario error. An explicitly requested recording of a pass reports a storage or validation failure if it cannot be saved.

Only the 13 built-in headless cases and their versioned [fixture recipes](fixtures.md) with seed zero are eligible. No recording is made for a preview, a cancelled command, setup failure before the temporary fixture exists or `source-lifecycle`. The latter requires an external fixture module, which cannot be combined with `--record`. The command accepts no screenshots, uploaded artifacts, remote addresses, private profiles, database directories or arbitrary operations. Screenshots require separate review and have no input or output field here.

## Storage and recovery

The [developer home](fixtures.md) holds a private journal named `.nextreader-reproductions.json` beside a permanent `.nextreader-reproductions.lock`. Each write locks the journal, checks all current records, keeps the newest 16 and atomically replaces the file. The journal cannot exceed 128 KiB. Reads reject links, unexpected fields, invalid IDs, unsupported settings, inconsistent assertion histories and malformed timing rows. A different version, recipe or seed returns `incompatible`. A missing or evicted ID returns `not_found`.

A busy journal can be retried. A damaged or incompatible one remains in place. After all developer commands finish, move only that journal aside before starting a new capture. Avoid sharing it without first reviewing the scenario and timing information. Diagnostics are local and this mechanism does not authenticate a report from another machine.
