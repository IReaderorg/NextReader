# Flutter rendering measurements

This opt-in experiment measures the production shelf, chapter row, route transition and continuous reader controls with isolated synthetic inputs. The entry point lives in `app/performance_test`. The regular integration suite never starts it. No reader preferences, stored books, sessions, provider endpoints or accounts are opened.

## Set up a comparable run

Use an SDK-configured shell at the repository root with the locked dependencies already resolved. Use a separate output directory or an idle Flutter build lane. Close other benchmarks and keep foreground visibility, viewport, display mode, text scale, power mode and thermal conditions stable. The run fails on viewport changes and backgrounding.

Assign a small integer lab slot to one hardware, OS, SDK and renderer configuration. Change the slot for a different phone, browser, GPU, OS or SDK. The slot is an operator assertion. The probe collects no hardware identifier. Keep the mapping private. The comparison also requires identical build mode, platform, physical pixel size, pixel ratio, font scale, reported refresh rate, clock support, synthetic input and run configuration.

Use debug for smoke checks. Use profile for comparisons. Release has different instrumentation and frame batching. Keep release results separate even on the same host. Collect multiple fresh runs after thermal stabilization. Iteration zero is the first use of each UI workload in a running Flutter process. The remaining repetitions are warm samples. Neither measures cold application launch. Use the existing startup, Rust, CLI and HTTP benchmarks for their own questions.

## Physical ARM64 Android

Choose the explicitly authorized, connected physical device and assign its serial to `$Device` in the current shell. Verify the selected device physically. The launcher checks for ARM64 and rejects common emulator markers. These checks cannot prove hardware provenance. Never use a real reader package, a raw Android test command or an automatically selected device for this probe.

Start small on a memory-constrained device. Keep the screen awake and visible without changing user settings. The example uses a dedicated slot and does not create a baseline.

```powershell
./tool/render-probe.ps1 -Device $Device -Lab 1 -Mode profile -Books 1000 -Paragraphs 120 -Repeats 1 -IdleSeconds 2 -ScrollMs 1000
```

When the small run is stable, choose a comparable workload. Use a fresh baseline location for each recorded revision.

```powershell
./tool/render-probe.ps1 -Device $Device -Lab 1 -Repeats 5 -Hz 60 -SessionSeconds 60 |
    Out-File -Encoding utf8 -NoClobber .local/phone-render.json
./tool/render-probe.ps1 -Device $Device -Lab 1 -Repeats 5 -Hz 60 -SessionSeconds 60 -Baseline .local/phone-render.json -Regress chapterFirstFrame.p95Us=20
```

The launcher runs the existing installer against a dedicated target. Gradle assigns `dev.nextreader.app.probe` for debug and profile and uses debug signing. Release variants are disabled for this target. The installer holds the built APK open and verifies its package with `aapt` before installation. It replaces only the disposable probe. The launcher reads matching events from that process for the fresh run, stops the same probe process at completion or failure, and leaves the test APK installed. It never uninstalls or clears data. After a disconnect, verify the test process stopped before reusing the device. Run only one probe at a time. The ordinary native probe rebuilds its test APK on its next invocation.

## Windows and browser

Use a clean project build lane, an isolated profile for browser testing, and the standalone target. Run one command at a time from `app/`. Keep the window focused until the completion event. Quit after the final line. Save only lines containing `NextReader render local ` in a temporary text stream. Do not retain or share the raw runner console.

```powershell
flutter run --no-pub -d windows --profile -t performance_test/render_probe.dart --dart-define=RENDER_REPEATS=5 |
    Where-Object { $_ -match 'NextReader render local ' } |
    python -B ../tool/render_report.py --lab 2
```

For Chrome, open a fresh disposable browser profile. Capture only the render lines from the isolated tab's console if the runner does not relay them. Flutter may open its own clean profile. Do not mix results across renderers or browser versions.

```powershell
flutter run --no-pub -d chrome --profile -t performance_test/render_probe.dart --dart-define=RENDER_REPEATS=5
Get-Content -LiteralPath ../.local/browser-render-lines.txt | python -B ../tool/render_report.py --lab 3
```

Use `--debug` for development and `--release` only where that desktop or web target delivers the required events. A missing completion record is an invalid measurement. The isolated browser benchmark does not exercise the HTTP server. No desktop or browser result establishes physical-device performance. The launcher does not use emulators and there is no emulator baseline.

## Workloads and interpretation

| Sample | Measurement |
| --- | --- |
| `previewQuery` | Filter and sort a fixed 1,000-row in-memory preview. This isolates the original preview workload. Use the engine benchmark for SQLite search. |
| `shelfOpen` | Build `LibraryShelf` through the first scrollable grid with its real paging controller. Default 10,000 synthetic rows and generated fallback covers. |
| `shelfScroll` | Animate up to 9,600 logical pixels. Record distance, viewport size, page requests and largest page. |
| `chapterFirstFrame` | Invoke the actual chapter row's open callback, read the in-memory chapter, push a Material route and wait for the first laid-out `ReaderChapter` and `ChapterBody`. Excludes pointer dispatch, production database and rules, tracking, speech and network work. The transition can still be running at the first frame. |
| `readerScroll` | Wait until the route finishes entering and animate up to 2,400 logical pixels. |
| `idle` | Leave the visible reader untouched. The sampler schedules no extra frames. |
| `sessionScroll`, `sessionChapter` | Optional scroll segments up to ten seconds each. Reopen a chapter every three segments. Busy seconds exclude transitions and timing callback collection. |

The default chapter contains 420 reproducible paragraphs. Android options `-Books`, `-Paragraphs`, `-Repeats`, `-ScrollMs`, `-IdleSeconds`, `-SessionSeconds` and `-Hz` correspond to `RENDER_BOOKS`, `RENDER_PARAGRAPHS`, `RENDER_REPEATS`, `RENDER_SCROLL_MS`, `RENDER_IDLE_SECONDS`, `RENDER_SESSION_SECONDS` and `RENDER_HZ` Dart defines. Start with the actual display target. Do not interpret 60 Hz workload cadence as a 120 Hz result. Adaptive refresh can still change while scrolling.

- Durations are microseconds. Percentiles use nearest rank. Per-phase engine samples match exact frame numbers, even for delayed or out-of-order batches. The collector waits up to 1.3 seconds outside the measured interval for outstanding native timings.
- `slowPipelinePct` counts frames where build or raster individually exceeds the selected display budget. The report also counts overruns against 60 and 120 Hz. Build and raster can overlap. Total span is reported separately.
- `longIntervalPct` counts gaps greater than one and a half target intervals in observed framework frames. Browser cadence and native pipeline timings are separate proxies. Neither measures display presentation directly. Interpret gaps only during continuous scrolling. Idle gaps and route waits can be intentional.
- Native resident memory and process high-water values are in bytes when supported. Session growth compares the first and last segment samples. Inspect all rows for garbage collection, warm caches and sustained trends. A pair of samples cannot establish a leak.
- Android process CPU uses user and system ticks from the process itself and the device-reported clock tick rate. One fully used core is 100%. The value may exceed 100% and short phases can round to zero. Missing tick rate or restricted access yields no CPU value. Windows CPU and browser process counters are unavailable in this probe. Browser memory and raster values remain absent.

## Optional floating controls workload

The default scenes omit the floating phone navigation, title bar and reader footer. To measure those surfaces, add `-Chrome` to the protected Android render probe or `--dart-define=RENDER_CHROME=true` to a standalone run. The option mounts the phone controls over the same synthetic shelf and prose, even in a wide window. It uses the continuous reader margins, scrollbar and changing progress value. Input remains blocked. No user library, translation storage, playback, tab switching or provider work is involved.

The header adds `chromeVersion=1`, `disableAnimations` and `highContrast` to the workload. Only compare matching runs. The optional `chapterEnter` phase measures from the chapter row callback through the completed Material entrance animation. Session openings also include that transition. Use a standard run for `chapterFirstFrame`. Legacy reports retain their original fields and comparison rules.

For a paired Android comparison, run the identical harness on each build with the same lab, display, thermal and power conditions. Use a fresh baseline file. Keep the two JSON reports and review individual first and warm rows as well as overall changes.

```powershell
./tool/render-probe.ps1 -Device $Device -Lab 1 -Chrome -Repeats 5 -Hz 60 |
    Out-File -Encoding utf8 -NoClobber .local/controls-before.json
./tool/render-probe.ps1 -Device $Device -Lab 1 -Chrome -Repeats 5 -Hz 60 -Baseline .local/controls-before.json
```

In the optional workload, each measured native scene requires engine timings for every observed frame. Scroll phases also require complete intervals. The `shelfScroll`, `chapterEnter` and `readerScroll` metrics include the largest warm per-run `buildP95Us`, `rasterP95Us` and `slowPipelinePct` on native platforms. Browser samples still expose cadence only for scrolling. These statistics cannot establish physical display presentation or touch latency.

### Android with the navigation and reader bars

The original probe omitted all three floating bars. Its optional controls
workload now uses the production widgets. Lab 1, physical Samsung, profile,
60 Hz target, 10,000 synthetic books, 420 paragraphs, five repetitions and
three seconds per scroll. Two launches per variant. Each number is the
largest warm sample in one launch. One additional tint run was rejected for
missing frame timings.

| Metric | Live blur | Stationary tint |
| --- | --- | --- |
| Reader raster p95 (ms) | 20.98 / 21.25 | 7.67 / 7.63 |
| Reader intervals over 25 ms | 2.87% / 3.47% | 0.56% / 0.00% |
| Shelf raster p95 (ms) | 22.08 / 23.63 | 17.31 / 19.73 |
| Shelf intervals over 25 ms | 5.36% / 5.36% | 1.71% / 2.29% |
| Shelf frames over the stage budget | 31.36% / 34.32% | 26.55% / 24.29% |
| Chapter entrance including transition (ms) | 467.57 / 487.68 | 477.71 / 474.52 |
| Chapter entrance frames over budget | 25.00% / 23.53% | 13.33% / 76.47% |

Scrolling improved in both runs. Opening a chapter remains variable and
the shelf still misses budget. Repeat on older hardware, with actual covers
and interactive tab changes before making a broader performance claim.

### Paging and reader controls

Same physical profile workload, two fresh launches per change, with the
stationary tint and all bars visible. Values are the largest warm sample
from each launch. Each row includes the changes in the preceding rows.

| Change | Shelf frames over budget | Shelf intervals over 25 ms | Reader build p95 (ms) | Chapter entry build p95 (ms) |
| --- | --- | --- | --- | --- |
| Stationary tint | 26.55% / 24.29% | 1.71% / 2.29% | 9.40 / 9.47 | 217.8 / 191.7 |
| Update only waiting shelf rows | 15.56% / 32.40% | 0.56% / 1.14% | 9.53 / 9.47 | 195.7 / 187.8 |
| Reuse tile layout and skip empty artwork | 22.03% / 27.22% | 1.71% / 1.13% | 9.63 / 9.79 | 194.5 / 189.2 |
| Share paragraph styles and isolate slider updates | 26.82% / 16.95% | 1.14% / 1.14% | 6.64 / 7.78 | 215.5 / 233.1 |

Both reader scroll runs used less build time. The longest chapter build
increased and shelf timing varied. The first frame still lays out all 420
paragraphs. Idle RSS was 130.4 / 134.7 MiB in the last pair. In separate
debug widget comparisons, paging built 76 tiles instead of 86, and ten
reader progress steps triggered 130 build callbacks instead of 770.
Paired English and Arabic chapter frames matched at 0 and 2,400 dp.
These measurements do not establish results on older phones.

A repeat with the illustrated reader and updated shelf used the same text workload and a shell-only synthetic window. The Samsung stayed locked. The two runs measured 8.18 / 8.88 ms reader build p95, 205.0 / 186.7 ms chapter entry build p95 and 29.78% / 6.21% shelf frames over budget. Reader frames over budget were 1.12% / 0%. The entrance including animation took 467.9 / 467.6 ms at p95. The wide shelf range and changed window conditions preclude a speedup claim. The rendering probe rejects loss of focus and holds only its own window awake during sampling.

### Offscreen shelf work

The two-column shelf defers only the second offscreen card with no stored cover during an active scroll. Visible cards, artwork, accessible navigation and reduced motion keep immediate construction. On Windows, 118 frame pairs matched pixel for pixel. Across 20 paired 10,000-book debug runs, median per-run p95 pump time fell from 4.94 to 3.41 ms. Total pump time rose by 4.5%.

Two further Samsung profile runs used the same locked test window, 60 Hz target, 10,000 books, 420 paragraphs, floating bars and five repetitions as the illustrated-reader runs above. Values are the worst warm p95 or percentage in each run.

| Metric | Previously | With staggered cards and reader controls |
| --- | --- | --- |
| Shelf build / raster p95 (ms) | 17.78 / 20.17, 16.23 / 16.70 | 8.80 / 16.91, 9.73 / 21.39 |
| Shelf intervals over 25 ms | 1.13%, 1.14% | 0.56%, 0% |
| Shelf pipeline over budget | 29.78%, 6.21% | 21.11%, 35.00% |
| Reader build p95 (ms) | 8.18, 8.88 | 7.54, 6.68 |
| Chapter build p95 (ms) | 205.0, 186.7 | 216.0, 199.5 |
| Chapter entrance including transition (ms) | 467.9, 467.6 | 473.0, 473.7 |

Keep the split for the lower shelf build peaks and fewer long intervals. Raster overruns still vary widely. Chapter builds and entrance times increased in both pairs, and the synthetic chapter bypasses storage. Measure layout separately before drawing conclusions about opening from a real library.

### Continuous reader resume

On the Windows debug software tester, a 420-paragraph chapter at 31% opened at the saved passage on the first frame in 32 of 32 trials, previously zero. Median time from chapter delivery to that frame fell from 42.43 to 37.42 ms. Fresh opens showed no consistent speedup. Reusing the visible prose reduced median controls hide/show time from 21.53 to 20.32 ms with selection off and 29.29 to 28.20 ms with selection on across 192 pairs per mode.

The separate Samsung profile workload above bypasses storage and the notebook. With the new fonts, two runs had zero reader intervals above 25 ms and reader build p95 of 7.81 and 7.57 ms. Shelf build p95 rose to 11.27 and 11.69 ms. Shelf raster p95 stayed high at 19.23 and 18.98 ms. Chapter entrance took 486 and 465 ms. Idle RSS was 159 and 183 MiB, above target. Narrowing the UI fallback list alone showed no reliable memory gain. Keep cold layout, shelf painting, memory and older devices open.

## First physical Android measurements

The [sanitized baseline](baselines/android-render-v1.json) records the first full run on lab 1 with the probe introduced here. The Android package was the isolated test package, built using Flutter profile mode with the production UI from `5ec8d45` and this test target. Production shelf and chapter widgets used synthetic preview repositories, an English paper theme, 1× text scale, 720 × 1436 physical pixels, a 1.75 device pixel ratio and a 60 Hz display. The connected ARM64 Samsung ran Android API 34 while charging over USB. Neither a real library nor provider traffic was involved. The first small run stopped on a viewport notification. The probe now compares the actual layout, refresh rate and accessibility inputs and rejects changes during measurement.

Reproduce with a matching lab slot and build environment. Compare once against the original data before setting performance thresholds.

```powershell
./tool/render-probe.ps1 -Device $Device -Lab 1 -Mode profile -Books 10000 -Paragraphs 420 -Repeats 4 -IdleSeconds 10 -ScrollMs 3000 -SessionSeconds 30 -Baseline docs/engineering/baselines/android-render-v1.json
```

Both runs provided the same 13 metrics and passed the workload and viewport compatibility checks. The shelf had 10,000 synthetic books. The separate Dart query used 1,000. Each reader body had 46,929 UTF-16 code units. Each run had one first visit and three warm visits. In a sample this small p95 and p99 both select the slowest warm observation.

| Observation | First run | Repeat |
| --- | ---: | ---: |
| First shelf frame with results | 321 ms | 369 ms |
| Warm shelf open median | 145 ms | 145 ms |
| First chapter frame | 222 ms | 228 ms |
| Warm chapter frame median | 179 ms | 177 ms |
| Slowest warm chapter frame | 202 ms | 199 ms |
| Largest warm shelf share over the 60 Hz build or raster budget | 29.78% | 18.44% |
| Largest warm shelf share of frame intervals above 25 ms | 1.14% | 1.14% |
| Largest warm reader share over either budget | 0% | 0% |
| Idle RSS after 10 seconds | 140.0 MB | 153.6 MB |
| Process peak RSS | 222.2 MB | 223.5 MB |
| Idle CPU as a fraction of one core | 0.13% | 0.07% |

The proposed 100 ms opening objective failed on both runs. The 150 MB idle target failed on the repeat. Preserve the differences between a slow engine frame, framework cadence and actual displayed jank. Keep these exploratory comparisons separate from CI thresholds. Investigate initial selectable text layout and shelf card painting with the same workload. Verify selection, note anchors, bidirectional text and accessibility before accepting a speed improvement. A 30-second continuation is too short to establish a leak or long-session stability. Full application startup, real SQLite and file-backed chapter open, release builds, discharge, thermal soak and lifecycle testing remain separate gates.

### Android repeats after the chapter layout change

Two later ARM64 profile builds repeated the lab 1 workload above with the
same display and input checks and the original `android-render-v1.json`.
All 13 metrics were comparable. Each run had one first visit, three warm
visits, three-second scrolls, ten seconds idle and 30 seconds of additional
scrolling. The table keeps these standalone rendering samples separate
from [app and SQLite startup](android-startup.md#physical-android-measurements).

| Observation | First run | Repeat |
| --- | ---: | ---: |
| First shelf frame with results | 261 ms | 407 ms |
| Warm shelf open median | 140 ms | 148 ms |
| First chapter frame | 214 ms | 181 ms |
| Warm chapter frame median | 201 ms | 204 ms |
| Slowest warm chapter frame | 204 ms | 205 ms |
| Largest warm shelf share over the 60 Hz build or raster budget | 7.39% | 6.21% |
| Largest warm shelf share of frame intervals above 25 ms | 2.29% | 1.14% |
| Largest warm reader share over the build or raster budget | 0% | 0.56% |
| Largest warm reader share of frame intervals above 25 ms | 0% | 0% |
| Idle RSS | 163.8 MB | 195.9 MB |
| Process peak RSS | 216.8 MB | 216.6 MB |
| Idle CPU as a fraction of one core | 0.07% | 0.07% |

Compared with the first recorded baseline, the slowest warm chapter took
1.01% and 1.37% longer and the median rose from 179 ms. The share of
slow build or raster frames on the shelf decreased, but long intervals
still exceeded 1%. Both idle memory readings missed 150 MB. The 30-second
sample changes were −2.3 MB and −4.6 MB. The earlier Chrome improvement
did not establish an Android opening speedup.

The short-line selection check then exposed a 101.5 dp horizontal shift
with left, right and justified text. A 900-line chapter at 354 × 718
now uses the longest line's natural width for both static and selectable
text. All four alignments kept glyph positions and viewport pixels when
switching modes at 67% in the real-font widget check. In Chrome on the
Windows server, the before, after and reload screenshots were identical
at 67.42% with all 900 lines present.

One additional profile run after that correction reached the shelf in
310 ms first and 136 ms warm median. Chapters took 184 ms first and
198 ms warm median. The slowest warm chapter was 224 ms, 10.71% above
the initial baseline. The largest warm share above the 60 Hz pipeline
budget was 10.23% on the shelf and 0% in the reader, with 1.71% and 0%
respectively above 25 ms between frames. Idle RSS was 151.8 MB at 0.07%
of a core and process peak was 193.7 MB. The correction restores text
geometry. Opening speed, tail variability and memory remain open.

### Desktop and browser profile checks

The synthetic 10,000-book workload also completed in a standalone Windows profile window and a disposable Chrome tab. For each client use three visits, 420 paragraphs, 1,800 ms scrolls and five seconds idle. The first Windows trials correctly rejected inactive sessions. Activating the top-level window alone did not resume Flutter. Minimizing and restoring the probe before data collection allowed a focused run to complete. In Chrome collect the event stream directly from the isolated tab if the runner buffers the console.

| Target | Viewport | First chapter | Subsequent chapter visits | Warm shelf open |
| --- | --- | ---: | --- | --- |
| Windows profile | 1264 × 681, reported 75 Hz | 32.3 ms | 30.6 and 28.8 ms | 41.8 and 40.7 ms |
| Chrome profile | 500 × 917, reported 60 Hz | 42.1 ms | 39.0 and 38.0 ms | 40.0 and 41.2 ms |

These are smoke samples with different rendering environments. The native run reported 189.0 MB idle RSS. Browser raster and process memory were unavailable. The synthetic window does not exercise the server, startup, a user database or WebView2.

## Bounded paragraph layout

The continuous reader can split long unmarked text at existing paragraph breaks into at most 16 groups. It keeps whole paragraphs adjacent to a split in left-to-right text and avoids boundaries with mixed direction or directional controls. Turning on selection or screen-reader semantics restores one continuous editable. Right-to-left layout, speech hit testing, marked text and paged reading keep the original layout. The [layout tests](../../app/test/reader/chapter_blocks_test.dart) compare tight glyph bounds, caret coordinates, actual rendered pixels across each split, exact text, restored scroll position and note selection.

The following paired runs used the profile web target in isolated headless Chrome on Windows. The reference checkout was `1bbe6e1`. Each fresh browser used the same local CanvasKit assets, 500 × 917 viewport, scale 1, 10,000 synthetic books, 420 paragraphs, 46,929 UTF-16 units, three repetitions, 1,800 ms scroll and five seconds idle. The order alternated to reduce drift.

| Run | First chapter frame, ms | Subsequent chapter frames, ms | Long reader frame intervals |
| --- | ---: | --- | ---: |
| Original 1 | 60.700 | 38.500, 38.000 | 0 |
| Grouped 1 | 64.801 | 33.901, 32.000 | 0 |
| Grouped 2 | 67.500 | 33.599, 35.201 | 0 |
| Original 2 | 63.000 | 39.600, 37.800 | 0 |

The four warm observations per build give medians of 38.25 and 33.75 ms. The two first opens per build averaged 61.85 and 66.15 ms. The sample is small and the first-open cost increased. Chrome reported no pipeline timings. The Windows window and physical Samsung attempts did not meet the foreground requirement. Keep both out of this comparison. Repeat on the phone and check the [startup journey](android-startup.md) before judging the Android objective.

### Read-only paragraph rendering

The first grouped implementation mounted one disabled editable per group. The 420-paragraph fixture mounted 11 editors with 344 widget descendants under `ChapterBody`. Using `Text.rich` with a repaint boundary for each eligible group reduced those counts to zero editors and 39 descendants. Groups still lay out the entire chapter on the opening frame. They retain the existing line metrics and reserve the same three logical pixels as the read-only editor so enabling selection preserves wrapping and scroll position.

A local Windows Flutter 3.50.3 debug widget comparison used the chapter renderer from `01ed699` with the pending reader and position patches. The isolated tester loaded bundled Lora and Roboto, the English paper theme, 1× text scale, 720 × 1436 physical pixels and 1.75 device pixel ratio. Each visit timed an in-memory chapter read, Material route push and the first pump with the complete scroll extent. It then settled the route and timed ten jump-and-pump steps of 240 logical pixels. These timings include debug framework and test harness costs.

Six fresh tester processes ran in original, updated, updated, original, original, updated order. Per process, the first visit used the [standard fixture](../../app/performance_test/fixtures.dart). Twelve subsequent visits cycled through the three numbered chapters. Twelve interleaved visits each replaced the opening subject in every paragraph with a different seven-character phrase. Each chapter had 46,931 UTF-16 units including the numeric prefix and newline. Corresponding scroll extents matched across all six runs.

| Debug widget observations per build | Original median | Updated median | Original p95 | Updated p95 |
| --- | ---: | ---: | ---: | ---: |
| 36 repeated opens | 56.804 ms | 29.105 ms | 77.433 ms | 41.681 ms |
| 36 distinct opens | 58.730 ms | 30.139 ms | 86.261 ms | 38.159 ms |
| 72 warm opens combined | 57.285 ms | 29.688 ms | 80.743 ms | 39.479 ms |
| 72 ten-step scrolls after warm opens | 4.723 ms | 3.971 ms | 9.501 ms | 6.512 ms |

First visits ranged from 171.719 to 363.031 ms originally and 109.849 to 124.757 ms after the change. The shared host had variable load. These synthetic wall times cannot establish release performance, frame presentation, power use or the Android opening objective. Repeat the matched foreground profile run on the phone, test keyboard and screen-reader access, and check a stored chapter with annotations before closing those gates.

### Chrome profile comparison after replacing inactive editors

Using the `b21ef92` reader as the control, each run started a fresh headless
Chrome 159 profile on Windows. The Flutter profile target used local CanvasKit
and fonts, a 420 × 840 viewport, pixel ratio and text scale 1, 60 Hz target,
10,000 synthetic books, 420 paragraphs (46,929 UTF-16 units), five visits,
3,000 ms scrolls and five seconds idle. The order was original, updated,
updated, original, original, updated. The [report validator](../../tool/render_report.py)
accepted all 28 records in each stream and matched the measurement inputs.

| Build | First opening in each session (ms) | Warm median (ms) | Warm p95 (ms) |
| --- | --- | ---: | ---: |
| Original | 85.100, 77.799, 62.000 | 32.001 | 34.900 |
| Updated | 53.601, 47.100, 53.500 | 27.050 | 37.901 |

The warm statistics pool 12 visits per build. The median uses the mean of
the two central values. Nearest-rank p95 selects the slowest visit. Both
slow updated visits above 35 ms were the first repeat in their sessions.
Reader scroll had no observed frame gap over 25 ms and the p95 interval was
13.5 ms in every run. The browser has no native raster timings. These figures
do not establish the phone's frame or battery performance.

Eight further sessions ran in two blocks of updated, original, original,
updated. All streams again passed validation. In this repeat the 16 warm
chapter opens per build had medians of 31.850 and 28.250 ms respectively
for original and updated, with p95 of 43.399 and 38.300 ms. The table
below combines both series using the same statistic over all visits.

| Chrome profile, 7 sessions per build | Original median | Updated median | Original p95 | Updated p95 |
| --- | ---: | ---: | ---: | ---: |
| 7 first chapter opens | 63.800 ms | 53.500 ms | 85.100 ms | 62.500 ms |
| 28 warm chapter opens | 32.001 ms | 28.200 ms | 40.000 ms | 37.901 ms |
| 28 warm shelf opens | 37.950 ms | 39.650 ms | 41.700 ms | 43.700 ms |

The warm chapter median fell by 11.9%. The unchanged shelf workload
took 1.700 ms longer at the median. Keep monitoring shelf cost separately.
No reader scroll exceeded the 25 ms cadence threshold. The small sample,
headless browser and variation between sessions limit conclusions about
the tail. The phone was locked during the repeat.

## Reports and opt-in gates

The versioned JSON contains the validated environment, all first and warm rows, session observations, warm wall-time percentiles, comparable metrics and any requested regressions. The extractor drops log prefixes, timestamps, nonce and process identity. It rejects missing, interleaved, oversize or truncated samples. Keep records locally and compare only against an accepted report from the same lab slot.

Use `--baseline <report>` with `--regress chapterFirstFrame.p95Us=20` to fail for an increase above 20%. `--max readerScroll.longIntervalPct=1` sets a separate absolute limit in percentage points. Android accepts `-Regress` and `-Maximum` arrays. No threshold runs by default. Relative comparisons require a positive measured baseline. Missing metrics fail an explicitly requested check. Exit codes are 0 for valid results, 1 for a requested regression and 2 for invalid measurements or incompatible baselines.

Warm query, shelf opening and chapter opening expose p95 wall time. Scroll objectives use the largest warm per-run p95 cadence or overrun percentage. Only complete native callback coverage permits pipeline comparisons. Idle RSS and CPU and long-session sampled peak or growth are separate objectives. A single repetition yields first-use data only. Review sample counts and run-to-run variance before choosing any threshold.

Run the deterministic checks in CI independently of timed hardware runs.

```powershell
dart --disable-dart-dev app/performance_test/metrics_test.dart
python -B -m unittest discover -s tool -p test_render_report.py
./tool/dev.ps1 test -TestPath test/library/long_library_perf_test.dart
```

The regular widget tests check exact result order, virtualization, page sizes and invalidation. The opt-in job can retain validated reports as artifacts. The synthetic harness leaves other reader installations and data untouched. Any comparison with a different reader requires a separately authorized, equivalent synthetic workload on the same hardware.
