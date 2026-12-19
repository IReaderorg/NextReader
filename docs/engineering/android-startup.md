# Android reader startup

This opt-in experiment starts the production Flutter entry point on an isolated Android package. It includes the native bridge, real Rust library, SQLite preferences, privacy gate, shelf, book and chapter routes. It complements [rendering measurements](rendering.md). It exercises local reading only.

## Scope and preflight

Use an authorized physical ARM64 device running Android API 28 or newer, an SDK-configured PowerShell, locked dependencies and an idle Flutter Android build lane. Confirm the device physically, set `$Device` explicitly and assign a private lab number to that hardware, OS, SDK and renderer configuration. Avoid sharing the screen while the reader is open. Keep the display visible, viewport and power state stable. Do not change global device settings.

The dedicated profile package is `dev.nextreader.app.probe.startup`. It has its own private files, SQLite database and preferences. Android internet permission, launcher and reader deep links are absent. Backup and transfer are disabled. The exported startup component requires shell privileges. A temporary second activity is private to the probe. No app data clearing, document pickers, account setup, real services, launcher automation, global telemetry, screenshot capture or test runner on the handset is involved. No release variant is permitted.

The first run requires the package to be absent. The installer preserves a private, content-addressed signed APK under ignored `.local/startup/`. Keep that directory private and available for future validation. Existing reader and rendering probe packages are outside this scope. The launcher checks the installed base APK against the preserved byte digest and monitors the selected user, process and run nonce. An unfamiliar install, changed signer or version, foreign or damaged profile, missing marker, existing probe process, unexpected app transition or interrupted run fails closed.

Use one command at a time from the repository root.

```powershell
./tool/startup-probe.ps1 -Device $Device -Lab 1 -Repeats 1
./tool/startup-probe.ps1 -Device $Device -Lab 1 -Repeats 5 -ReuseInstalled
./tool/startup-probe.ps1 -Device $Device -Lab 1 -Repeats 5 -UpgradeProbe
```

Reuse runs the verified installed build. Upgrade is a separate explicit action. It checks the original artifact, private marker, synthetic content, signer and version before replacing only the dedicated package. If the device disconnects during cleanup, the launcher cannot guarantee the last probe stopped.

An interrupted first run before the private marker exists needs a separate review. Only for that case, use `-ResumeSetup` on the same authorized device. The host requires its exact preserved, signed APK and a compatible replacement. The isolated package rejects an existing seal, other storage, a directory grant and unknown content. Before appending anything, it verifies the library schema and integrity for an existing database and compares every existing book, chapter and passage with the deterministic fixture. A complete prefix can be finished. Any mismatch stops the probe. No reset or uninstall is attempted.

Failures after the startup channel opens report an allowlisted stage such as `startup_preferences` or `startup_read`. Exception messages, paths, identifiers and content stay out of the report. An incomplete run cannot produce timings.

## Journey

The setup process writes 24 synthetic volumes with three chapters of 420 paragraphs each via the regular engine. It completes local setup without a directory grant or sync and verifies every record after reopening. A private marker binds the fixture version to the package, APK signer, application version and private Android storage scope. A separate process checks integrity, totals, all content, setup and absence of linked books or queued downloads before timing starts. This intentionally warms the OS page cache. Application history and caches in the synthetic package persist across samples.

Each repeat starts a fresh process. The probe selects the first visible synthetic shelf tile and an available chapter row through the production Flutter gesture system. It records the active body, navigates back, reopens that chapter, and returns to the shelf. It then uses a private transition activity, waits until the original Flutter activity is destroyed and launches another reader activity in the same process. The same navigation runs again. Cold and warm samples are paired only if the PID remains stable and all samples match the same display geometry, scale and refresh rate.

## Interpretation

The version 1 JSON output includes per-sample values and nearest-rank p50, p95, p99 and maxima grouped by condition. Durations use microseconds unless the field name explicitly indicates milliseconds. Keep sample counts with tail estimates and compare like-for-like builds, lab, workload and environment.

| Field | Measurement |
| --- | --- |
| `firstFrameUs`, `shelfUs` | First rasterized Flutter frame and first hit-testable synthetic shelf tile. The first frame can still show the privacy gate. Cold time starts at Android process start. Warm time starts at the in-process request to launch a fresh activity. |
| `bookUs` | Flutter pointer dispatch on the shelf to the rasterized, hit-testable chapter row. |
| `chapterUs`, `reopenUs` | Chapter tap to the first rasterized frame containing visible matching chapter text. |
| `interactiveUs`, `reopenInteractiveUs` | Same starts through a frame whose body also accepts hit testing. Includes gesture blocking during the route transition. |
| `guardUs`, `observerUs` | Observed time spent in native ownership checks plus initial channel exchange, and widget traversal respectively. These costs remain in measured timings where they occur. |
| `clockBoundUs` | Uncertainty bound from monotonic clock synchronization, including one millisecond for Android process-start precision. Unmatched frames or clocks invalidate the sample. |
| `rssBytes`, `peakRssBytes` | Process resident and process-lifetime peak resident bytes after the journey where supported. The warm process includes its earlier cold activity. |
| `androidLaunchTotalMs` | Separate Android activity-manager TotalTime for each cold launch when available. It can stop before the shelf is usable. A system wait timeout leaves this timing unavailable. The same process and matching complete probe events are still required. |

Timing uses actual engine frame numbers and raster-finish timestamps. It excludes delayed delivery of batched timings. It does not measure display presentation, physical input latency, reboot-cold disk access, resuming a retained activity, release performance or battery use. The probe injects Flutter-local taps and rejects real touches. Live Android verification requires the authorized package on hardware. Host tests and static inspection cannot establish device performance.
