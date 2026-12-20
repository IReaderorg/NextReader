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

The first resume stopped at `startup_verify`. Separating the failure
stages on the probe and host identified an older schema on the same
Samsung installation. Before timing, the signed probe may review a
schema 23 fixture on a temporary private copy. It copies at most 32 MiB
of database and WAL together. SQLite rebuilds the shared memory index.
The probe refuses rollback journals, unexpected file types or changes
to the original files during review. Only after the usual Rust migration,
integrity check and content comparison succeed on that copy can the same
migration and checks run on the original synthetic fixture. Other old
and newer schemas still fail closed.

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

## Physical Android measurements

The interrupted, unsealed Samsung fixture passed `-ResumeSetup` and the
independent integrity and content checks on all 72 chapters. One smoke
pair reached the shelf in 3,539 ms cold and 2,923 ms warm. A separate
[`-Repeats 5 -ReuseInstalled` run](baselines/android-startup-v1.json)
kept the same build and synthetic profile. Use these five pairs for
comparison. The device ran ARM64 Android API 34, profile mode, lab 1,
720 × 1436 physical pixels, 1.75 device pixel ratio, normal text and 60 Hz.
The host reconstructed the report from all ten validated samples.

| Time in ms | Cold median | Cold p95 | Warm median | Warm p95 |
| --- | ---: | ---: | ---: | ---: |
| First Flutter frame | 1,943 | 3,486 | 512 | 586 |
| Usable shelf | 2,388 | 3,952 | 774 | 866 |
| Book details | 176 | 275 | 131 | 167 |
| Visible and interactive chapter | 199 | 426 | 197 | 215 |
| Visible and interactive reopen | 225 | 238 | 196 | 239 |

Five observations per condition make p95 and p99 the maximum. All five
cold shelves exceeded 1.5 s and every warm shelf exceeded 500 ms. The
last two cold shelves exceeded 3.9 s. Guard costs rose from 334–355 ms
to 785–805 ms on those launches. The reason is unresolved. The warm
guard median was 156 ms. Median observer costs across the journey were
83 ms cold and 72 ms warm. No overhead was subtracted. Clock uncertainty
stayed within 1.71 ms. Median end-of-journey RSS was 245.1 MB cold and
237.0 MB warm. Peak RSS reached 259.8 MB. These readings include the
profile runtime and route caches. The shorter synthetic rendering test
measures idle memory separately.

Keep the 24-volume SQLite workload, ownership guards, gestures and frame
milestones unchanged for comparisons. Investigate work preceding the first
frame and the privacy-gated shelf separately. Repeat in release mode and
on lower-end hardware before deciding shipping budgets. No discharge,
temperature or long-session conclusion follows from this run.

### Startup after changing locale and privacy initialization

The English delegate now returns the built-in catalog immediately. In the
English widget test a pending protection request reached the gate in the
first frame. A delayed Spanish catalog still waited for its own data.
Restoring an imported face now starts after setup and unlock. A cover
invalidates pending reads and publication. This is a privacy requirement
even when the bundled face is the only one used in a timing run.

The sealed profile above passed its integrity check on an upgraded build
and on a second launch of that same installed APK. The production entry
point, platform locale selection, fixture, lab, display, gestures and
measurement code stayed the same. The probe did not record the resolved
device locale. These samples cannot isolate the English delegate's cost.
Each cell below gives first frame, usable shelf, interactive chapter
and guard time in ms for one launch, rounded independently.

| Pair | Upgrade cold | Upgrade warm | Repeat cold | Repeat warm |
| --- | --- | --- | --- | --- |
| 1 | 2254 / 2936 / 405 / 489 | 772 / 987 / 187 / 183 | 2982 / 3697 / 322 / 518 | 733 / 981 / 205 / 155 |
| 2 | 2258 / 2873 / 204 / 410 | 474 / 719 / 167 / 130 | 3122 / 3681 / 278 / 542 | 854 / 1057 / 253 / 154 |
| 3 | 2489 / 2937 / 209 / 96 | 512 / 760 / 382 / 119 | 3258 / 3912 / 242 / 659 | 939 / 1144 / 214 / 166 |
| 4 | 2740 / 3360 / 227 / 441 | 922 / 1195 / 240 / 170 | 2124 / 2574 / 229 / 308 | 484 / 728 / 194 / 137 |
| 5 | 3620 / 4399 / 285 / 932 | 853 / 1100 / 207 / 171 | 2448 / 2851 / 216 / 358 | 498 / 709 / 219 / 146 |

Median shelf times were 2,937 and 3,681 ms cold, 987 and 981 ms warm.
Both runs were slower than the first five-pair baseline. Cold first-frame
medians rose to 2,489 and 2,982 ms. Median time from that frame to a
usable shelf was 619 and 560 ms cold, 246 and 211 ms warm. Peak RSS
reached 250.3 and 254.3 MB. Clock bounds stayed below 2 ms. The two
observations on the same APK also differed substantially. No improvement
is established. Keep launch timing open and isolate startup before the
first frame before changing the reader or weakening any privacy checks.
