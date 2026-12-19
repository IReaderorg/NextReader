# Engineering progress and resume point

Use the [phase plan](productivity-roadmap.md) for priorities and the [main roadmap](../engineering-roadmap.md) for engineering goals. Check the current Git status and recent commits before resuming. Keep the two existing Windows Flutter registration changes out of unrelated commits.

## Current batch

**Batch 2, phases 3–5.** The [development baseline](development-baseline.md) is measured. [Affected checks](smart-tests.md) run from PowerShell or Python. The [workspace helper](workspaces.md) reserves explicit files and shared resources in this checkout. Keep one owner for schema, contracts and generated bindings. Use a separate Cargo target for independent Windows builds when two suites would relink an active executable.

The downloads comparison passed 11 focused checks. The expanded run passed the Rust workspace, tooling, web build, Flutter suite and isolated Android probe. The Windows step failed during concurrent workspace edits. Both direct Windows integration (63 passed, 2 platform-specific skips) and the portable runner's native step (22.65 s) passed on retry. The combined comparison needs a repeat against the integrated tree. The 142 affected Flutter tests took 119.22 s serially and 83.09 s with three workers. Warmup and other compiler loads differed, so these numbers are indicative.

Workspace verification completed a disposable create, status, verify preview, verification and guarded cleanup with an independent loopback port. All five planned tooling, architecture and localization steps passed. The Python tool suite ran 71 tests with one skip. Reservations are cooperative. Cleanup preserves uncommitted changes and refuses nonempty runtime folders.

The CLI, profile isolation, service simulator and benchmark commands are undergoing process tests. Repeat the combined comparison once these are integrated. The library, sources, downloads and component playground are separate work streams. The remaining phases follow the [execution plan](productivity-roadmap.md). Treat each as pending until its evidence is recorded.

## Verified starting point

| Commit | Result | Evidence |
| --- | --- | --- |
| 132c640 | Web build reuse | Checked input manifest, invalidation, rebuild and repeat launch. A 44.3 s rebuild became an 85–90 ms cache check. The Windows-backed server and Spanish library filtering passed in Chrome. |
| 85f6f0b | Smart verification and comparison | Planner and wrapper tests including file moves, fallback and argument redaction. Downloads and full results above. All 142 affected Flutter tests passed with bounded parallelism. |
| 93a5f69 | Permanent guidance | Three project guides validated. Added CLI and performance decisions to the shared architecture and agent rules. |
| f0f994c | Build metrics and dependency measurements | 7 unit tests and cold SDK cleanup passed. Single engine edit took 6.699 s with incremental and 18.271 s without. Keep the existing linker and incremental builds. |
| 79c7454 | Development baseline and headless startup probe | 538 workspace tests, separate DNS and TLS cases, 560 Flutter, 63 Windows, API 34 probe, 3 startup checks. Median release launch to first HTTP result 42.773 ms over 7 runs. |
| 91ce9c3 and 8f6c785 | Long-term engineering rules, incremental architecture and localization guards | CI checks cover new direct violations. Older findings still need review. |
| 795b9a8 | Rust shelf download selection with paused-work protection | 500-volume workload moved from 4,034 to 404 ms and from 11,879,529 to 120,420 JSON bytes. |
| 0a3ca0e | Rust streams configured backups and hands off a private Android file | 538 Rust tests, separate DNS and mutual TLS tests, 560 Flutter tests, 63 Windows and 63 emulator integration tests, 31 Android unit tests and 28 Python checks. Chrome, WebView2 and Android document-provider flows verified. |
| 4374da5 | Separate test package and preinstall identity check | Both package mismatches refused. Standalone probe passed on API 34. Saved 5,531-byte archive from restored three-book test library after probe, no staging files left. |
| 86238af | Phase plan and engine baseline | All 22 phases and local links checked. Synthetic shelf, backup, rules, import, startup and diagnostics measured. |

## Baselines and limitations

See [initial measurements](../cli-roadmap.md). The 10,000-book synthetic workload measured a 40.386 ms median local search and 60.855 ms median shelf with 64 summaries. Existing measurements concern engine calls on one Windows machine. The isolated test emulator is not a physical phone. Live provider accounts, other operating systems and a two-machine LAN have not been verified here.

## How to maintain this log

Add the commit identifier after a milestone is committed. Record tests actually run and their fixture, timings, comparison conditions and known gaps. Keep generated output, credentials, personal paths, personal data and build products out of version control. Update the resume point before handing off work.
