# Application capability matrix

[Release evidence](production-readiness.md) · [Reference comparison](workflow-inventory.md) · [Workflow details](../../PARITY.md) · [CLI reference](cli-reference.md) · [Current owners and tests](progress.md)

Use this matrix to select the shared operation and the next checks. Entries describe the integrated development build. “Pending” means that a capability or its coverage remains open. Retest the candidate on each release platform. Never infer support from a route or command name.

| Core workflow | Flutter and native Rust | Windows server and browser | Headless CLI | Next evidence |
| --- | --- | --- | --- | --- |
| Library, categories and progress | Shared shelf and chapter operations with local SQLite | Shared RPCs and restart checks on isolated data | [Library, marks, stats and reading](library-cli.md) | Confirm all IReader defaults, large shelf and offline restart on physical hardware |
| Sources and linked updates | Shared Rust catalog and WebView handoff | Guarded catalog, install approval and challenge paths | [Installed sources](source-cli.md), [linked update](update-cli.md) and original raw module tool | Existing compiled fixture and controlled HTTP, then authorized live repositories, sessions and challenges |
| Downloads and offline content | Persistent Rust queue with explicit ownership | Shared queue, retry and challenge operations | [Foreground or server jobs](source-cli.md#run-and-recover-queue-jobs) | Test physical scheduling, network transitions, process death and restart independently |
| File transfer and recovery | Rust parsers, native picker and checked restore | Bounded uploads, EPUB export and checked restore | [File operations](transfer-cli.md), optional `--preview-id` and one-time `--no-covers` | Synthetic interrupted startup, corrupt DB, changed destination and legacy archive tests. Physical document providers and consented copies remain open. |
| Translation, speech and reader rules | Rust operations plus Flutter controls and OS playback | Server adapters and browser-specific playback limits | [Saved translations, jobs, rules, glossary and WAV passages](integrations-cli.md). Transient key input is local only. | Consent, cancellation, retry and secret handling use synthetic services. Physical audible playback, headset and lock-screen evidence pending |
| Tracking and synchronization | Shared Rust adapters with user-managed sessions | Server credential and account flow tests | [Status, conflicts, scoped sync, tracker links and updates](integrations-cli.md). Sign in through the reader. | Protected local sessions and synthetic links. Authorized live accounts and cross-device evidence pending |
| Diagnostics and automation | Storage, integrity and worker reports | Loopback instance and CLI correlation | [Traces](diagnostics.md), [fixtures](fixtures.md), [replay](reproductions.md) and [benchmarks](benchmarking.md) | Verify redaction and contract compatibility on each distributed binary |
| Layout and accessibility | Production design controls, [isolated catalog and widget comparisons](playground.md) | Chrome with Spanish navigation and WebView2 server probes | Presentation stays with Flutter | Complete visual review, screen readers and physical text scaling per target |

For each row, link a reproducible success, rejected input, interrupted operation and recovery where applicable. Record actual client, build, revision, fixture and remaining limitations. The [release record](production-readiness.md) owns go/no-go decisions.
