# Reader and translation recovery rehearsal

Run this opt-in desktop test after changing the server, reading progress, provider cancellation or translation checkpoints. It uses the project CLI, the ordinary loopback reader server, a disposable SQLite library and an in-process synthetic HTTP provider. No source, credential, existing library or Flutter build is required.

## Run

Build both binaries from a trusted checkout. Keep them unchanged for the duration of the test. From `engine` with the project's pinned Rust toolchain, one possible offline build is

```sh
cargo build --locked --offline --jobs 2 --no-default-features -p nextreader_cli -p nextreader_server --bins --target-dir ../.local/recovery-target
```

From the repository root, run the safety tests followed by the rehearsal.

```sh
python -B tool/test_stability.py
python -B tool/stability.py --target recovery-target
python -B tool/stability.py --target recovery-target --rounds 4 --jobs 16 --reads 3 --seconds 240
```

The default target is `engine/target/debug`. A target name such as `recovery-target` selects `.local/recovery-target/debug`. Pass `--release` after building both release binaries. The tool accepts no executable path, data directory, profile, service URL or custom command. It never searches PATH for the binaries. A successful command exits zero and writes one JSON document.

## What the assertions cover

1. A new private directory holds one synthetic book. Each chapter contains two distinct fragments that currently require separate LibreTranslate requests. The provider and reader each bind to an OS-assigned port on IPv4 loopback. A fresh workspace identity binds each CLI session to the reader it launched.
2. The CLI starts a real queue job. The provider acknowledges its first batch, then receives the second. While that reply is withheld, separate CLI processes repeatedly read the original chapter and update progress. The queue must report one durable batch completed before and after the reading operations.
3. For each job except the last in a round, the provider drops its second reply. The last job loses its server process while the request is still open. Only the child created by this invocation is stopped. Separate local CLI processes reopen the database, check integrity, counts, saved progress, completed jobs and the incomplete job's identity.
4. The same job can continue after an explicit retry. The provider requires exactly the second fragment. The stored translation must contain both replies in order. A dropped connection or stopped process leaves the provider's handling of the last request unknown. **A real provider could charge for that fragment twice.** The test deliberately accepts that risk only for synthetic loopback traffic. Replaying a completed first batch fails the test.
5. The final replay is checked again after the last server exits. For *N* chapters, success requires *N* saved translations and exactly *3N* requests, with no unsolicited retry. A quiet server stop at the end is separate from the intentional mid-request stops.

## Bounds and interpretation

The defaults are two rounds of three jobs with two read-and-save pairs per job. Limits are 1–8 rounds, 2–16 jobs per round, 1–16 pairs per job and a 10–1,200 second run budget. There are at most 128 chapters, one active translation job at a time and 512 sampled filesystem entries. The tool checks for 128 MiB of free space before operations and fails above a sampled 32 MiB workspace. These are admission and sampling limits. They do not reserve disk space or exercise OS disk exhaustion. Child cleanup may extend the deadline briefly.

Each `serverRssBytes` row records one server process, with a starting observation after setup or recovery and one during each held reply. Unsupported process sampling yields null. Compare within a row and across repeated runs of the same binary. Samples do not measure peak private allocations. `unexpectedServerExits` excludes deliberate interruptions. A failed assertion needs investigation before it can be classified as an application crash. The duration includes process startup, waiting for the worker and test orchestration.

Use the [readiness gates](production-readiness.md) for broader evidence. These runs exercise repeated process loss and concurrent reading on synthetic data. They cannot establish a full-day device session, external service billing behavior, a sustained large queue of simultaneous jobs, real network loss or low-storage safety. Pair them with the [existing offline scenarios](fixtures.md), SQLite storage tests and physical lifecycle checks.
