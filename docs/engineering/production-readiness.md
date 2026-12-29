# Production readiness and release evidence

[Phase order](productivity-roadmap.md#execution-order) · [Progress](progress.md) · [Workflow parity](../../PARITY.md) · [UI references and motion](ireader-screen-coverage.md) · [Source compatibility plan](universal-sources.md) · [Engine contracts](../../ARCHITECTURE.md)

**Decision pending. No platform is approved for release.** This guide records the gates for phases 22–32. A verified development workflow can support a gate. A release decision requires direct evidence on the candidate, including its distribution and upgrade path. Keep a separate row for each release target, OS version and browser family. If the supported set changes, record the scope decision explicitly.

## Release checklist

The baseline remains `afa1ea31`. By 27 December at `b7b8a1f2` with guest revision `0be3cef`, all 12 selected workflows had implementation commits. **11 passed on Windows-backed Chrome, one passed only at the engine layer, and 0 of 11 release gates are signed off.** All 12 still require final candidate acceptance. See the [combined results](../../RELEASE_HANDOFF.md#validation-log).

| ID | Outcome to demonstrate | Coding evidence | Candidate verification |
| --- | --- | --- | --- |
| 01 | Pause a multi-file import, choose the next file and finish without duplicating books | `93302122`, `d8b52a57`, `f6af9cdf`, `47f79cd1`, `9bfd4d96`, `11e33d51`, `5666dd64`, `a68636ec`, `c0b99832`, `9fd6ebd6` | Chrome passed, final matrix open |
| 02 | Import an IReader book and retain its available publication details on reopen | `b5d31e3f`, `d23ae9bb`, `440b34ce`, `8ffd81a4`, `cc417c25` | Chrome passed, final matrix open |
| 03 | Switch categories on a large shelf and restore each category’s sort and filters | `f92e3c91`, `f5b42fd8`, `2e732172`, `ef0a29de`, `74d9ff50`, `40baf319`, `af5a454c`, `de7dc394`, `fd4534bf`, `80911cac`, `2e3db509`, `af57fa75`, `bd04a719`, `c401dad9` | Chrome passed, final matrix open |
| 04 | Open a large local book directly, turn a chapter and locate it in the drawer | `9d19aae2`, `7b41d46c`, `d7cbd701`, `d69798de`, `40030af6`, `8ce326ee`, `c2d8ec05`, `9993064d`, `9467f497`, `8e4e8773`, `7e8b446c`, `7be33da5`, `1a804142`, `3e933533`, `dc921c4a`, `32fe7993`, `96c9f0b4`, `dfbd4b54`, `65ebc796`, `00f5b179`, `0aa40fe9`, `a4a8d655`, `dd8dcb54`, `0d0f2275`, `1363dd27`, `1b19f6b5`, `1bc9179b`, `6571a7c5`, `77119cc5`, `e1b8b82d`, `26cc4913`, `5d52c701` | Chrome passed, final matrix open |
| 05 | Return to History or Updates without losing the selected entries | `a533cd91`, `2fe2b247`, `e9079ad2`, `b87d0b65`, `8f17e1d0`, `d118f0dc`, `a6661c49`, `ef07a139`, `cc417c25`, `7f1385c7` | Chrome passed, final matrix open |
| 06 | Pause and resume selected download jobs without changing hidden jobs, then read offline | `d9245fba`, `aa4a7763`, `08b157c0`, `a2f8ef38`, `10d6e48f`, `b034a83b`, `f071e8f8`, `e36b219b`, `59ee5f01`, `dac07f1a`, `42645676`, `58e2ae2d`, `7f3e9ebc`, `7c941435`, `ac2d0b77`, `594f363e` | Chrome passed, final matrix open |
| 07 | Read a wide manga page in halves and reverse the order in a continuous strip | `475e345c`, `64227dfd`, `aba4ae2b`, `9df5501`, `0563403c`, `f88f94a7`, `224d0e81`, `f6af9cdf`, `7ffac3b5`, `363ea07c`, `078758c6`, `006a882c`, `a39639e3` | Chrome passed, final matrix open |
| 08 | Select a saved voice and remove only the older audio clips confirmed in the review | `a3128cbc`, `afa1ea31`, `8189b155`, `36622d95`, `359d643b`, `2e80f527`, `d991676b`, `3654b8ab`, `f10c4b30`, `ae9151d9`, `e0e73c25`, `0798f543`, `a2a1712a`, `c23d5b98`, `a49a1093`, `850abf11`, `20ceb62b`, `84398e2b`, `84d3f328`, `5b4ae35a`, `6e631a6e`, `495b338c` | Chrome passed, final matrix open |
| 09 | Repeat a section of personal media and retain the chosen subtitle appearance | `904a1f0f`, `17716dfc`, `ebd8d8b9`, `c777a63b`, `97b121c7`, `a1d28c7f`, `e4e81aa4`, `218aa8fb`, `119e1159`, `d6d522a5`, `f38b6b48`, `ea523f4b`, `c9eb8398`, `dd168b99`, `c2c6e452`, `763444df`, `cb8606f7`, `3290f629`, `106d35eb`, `7a0f8f7d`, `2825b076` | Chrome passed, final matrix open |
| 10 | Review the glossary destination and terms, then cancel without uploading | `eee4a6fd`, `719a63ce`, `27a005a3`, `4d3fc849`, `b0adcc5b`, `90e64591`, `eec11380` | Chrome passed, final matrix open |
| 11 | Review Wi-Fi progress changes and apply only selected entries | `12f04f43`, `c9c7a127`, `d184372e`, `48b3c46c`, `4658d9fa`, `5146a5ea` | Engine only, physical pair open |
| 12 | Recover missing text and illustrated chapters from a portable backup while preserving existing chapters | `dfc41f93`, `1c2b8631`, `911cfc09`, `71ca00e7`, `0255c3b5`, `440b34ce`, `cc417c25`, `cb212144`, `a0edd546`, `7cd4f806`, `7f3e9ebc` | Chrome passed, final matrix open |

**Changes after `c2c6e452` through `106d35eb`** — Lock-aware reading (04), queue and worker interruption (06), restored illustrated position (07), speech lifecycle (08), playback catalog, cancellation and streams (09), sync approvals (11) and backup scheduling (12). Start with 01–04 including schema 54, then 06 and [backup v19](../backup.md#what-travels-with-the-library) in 12. Counts remain unchanged. See the [1.0 handoff](../../RELEASE_HANDOFF.md).

**Focused verification through `212535bf` and guest `5d4f414`** — Results for imports (01–02), shelf and chapter navigation (03–04), Updates, downloads and illustrated reading (05–07), speech cleanup (08), playback (09), private selections (10–11) and restore (12) are in the [validation log](../../RELEASE_HANDOFF.md#validation-log). These runs used several revisions. Repeat the matrix on one candidate. Four app bridge signatures still fail compatibility against the release baseline.

**Source API status for gates 23 and 25** — Existing ABI 1 novels and optional factories remain unchanged. Media and extractor signatures are frozen at SDK `00cb069`, pending [compatibility results](source-compatibility.md) for both guest styles, alternate hosts, upgrade, offline reopen and rollback. The standalone [CLI](source-cli.md) still lacks verified distribution artifacts and trusted digests. No publication is authorized.

### Release gates

Use the [master plan’s acceptance criteria](productivity-roadmap.md#product-readiness-and-release-gates) for each gate. The workflow list above samples the product. Every remaining parity gap still belongs in the phase 22 inventory.

- [ ] 22. Classify every parity gap and intended difference.
- [ ] 23. Close confirmed feature gaps and shared engine ownership issues.
- [ ] 24. Complete UI, accessibility and localization coverage.
- [ ] 25. Demonstrate authorized live integrations and failure recovery.
- [ ] 26. Meet agreed startup, chapter opening, frame time and memory targets on older hardware.
- [ ] 27. Demonstrate data safety, recovery and security.
- [ ] 28. Cover supported platforms and lifecycle transitions.
- [ ] 29. Complete stability and stress runs.
- [ ] 30. Demonstrate packaged installation and upgrade safety.
- [ ] 31. Complete private alpha and public beta.
- [ ] 32. Record final acceptance and required approvals.

### How to report progress

Keep these IDs fixed. Attach fixes to the affected row. Put new proposals in the [roadmap](productivity-roadmap.md) and record any explicit release scope change with its date and previous totals. A newly discovered release blocker reopens the relevant gate immediately.

At each milestone, report only changes since the previous revision, updated counts, blockers and the next open outcome. Link implementation commits in the coding column. Mark verification passed only with a candidate revision, platform and result in the [progress log](progress.md). Reopen affected rows after changes. Keep failed, blocked and deferred checks visible.

**Next on a frozen release candidate** — Start with 01–04 on one disposable library, then interrupt a download and exercise 06 and 12. Compare chapter opening and shelf navigation against the [prior measurements](rendering.md) before claiming a speed improvement.

## Active product work

Independent video subtitles have focused offline evidence in the [progress log](progress.md). Keep live provider and device acceptance open until a permitted movie and episode advance with synchronized text on the matching build. Verify denial, language changes, service replacement and recovery with an existing track.

Begin phases 22–29 alongside the core CLI. Follow [track B](productivity-roadmap.md#b-product-readiness) and the [capability matrix](capability-matrix.md). The first release journey covers acquisition or import, library and categories, online and offline reading, resilient downloads, speech playback, migration, backup and recovery. Preserve secondary features and audit their visible actions. Optional expansion can wait. An unsupported operation needs a localized explanation, and every setting needs a tested effect or a clear capability limit.

Use an isolated application ID and synthetic profile when profiling the authorized physical Samsung. Never run raw Flutter device tests against the phone. Record ABI and OS, build mode, fixture scale, startup definition, cold and warm repeats, first visible shelf, chapter opening, frame timings and memory. Record power state, battery sampling duration and uncertainty. Keep charging runs separate from discharge evidence. Do not equate time in ADB launch with time to a usable reader. Test sleep, background, process restart, offline reading and audio controls on the disposable package only. Keep other applications and device-wide settings untouched.

Record whether each result came from static inspection, automated fixture, debug device, profile device, release artifact or an authorized live integration. Track consent and scope separately from release approval. Validate archive contents and distribution inputs for CLI binaries, playground entry points, test fonts and fixtures, development configuration, logs and secrets. Retain all phase 30–32 sign-off and user authorization requirements.

Build Windows and Android releases from a fresh export of the frozen candidate’s tracked files in a short, non-personal path. Use neutral dependency caches and output directories and preserve dependency locks. Generated plugin metadata and native source paths can retain the checkout prefix despite Rust path remapping. Rebuild from clean inputs to fix leaks. Never edit linked binaries. Inspect each archive for home-directory paths and review private data separately. Exclude static libraries from Windows bundles. Check 16 KiB ZIP entry and ELF load segment alignment for every packaged Android native library.

## Platform record

| Candidate target | Existing development evidence | Missing release evidence |
| --- | --- | --- |
| Android | Physical Samsung, ARM64 API 34, isolated debug integration probe and [profile rendering](rendering.md#first-physical-android-measurements) on synthetic data. [Five paired starts](android-startup.md#physical-android-measurements) of the real app and 24-volume synthetic SQLite fixture reached a usable shelf at 2.39 s cold and 0.77 s warm by median. A silent [Media3 session](android-workers.md) handled synthetic commands. No enabled speech provider was visible. A fresh signed download probe completed scheduled recovery after a forced process stop and relaunch, 96 offline text checks, explicit resume and cancellation checks using local pages. Older separate API 34 emulator runs. | Chapter open missed 100 ms. Idle RSS exceeded 150 MB on the repeat. Startup missed both targets. Release startup and memory, displayed jank, discharge, lower-end hardware, document providers, notifications, actual audio controls, background behavior, signed upgrades, stability and beta remain open. |
| Windows desktop | Local native integration, engine and storage checks | Packaged install and upgrade, maintenance, system lifecycle, accessibility, long-running profiling and beta |
| Browser backed by Windows | Chrome against the real local server, HTTP and persistence exercises | Supported browser/version matrix, production serving setup, remote behavior, keyboard and screen reader checks, upgrade and beta |
| Windows WebView2 | Local app mode, controlled source and export workflows | Supported runtime versions, approved real verification challenges, lifecycle, packaged install/upgrade and beta |
| Headless server and CLI | Windows installation and real process tests, controlled WASM, HTTP and engine measurements | Supported OS builds and package checks, version compatibility, sustained load, live use and upgrade evidence |
| Additional desktop, browser and mobile targets | Determine from reviewed support commitments in phase 22 | Actual platform build, functional, accessibility, lifecycle, performance, recovery and rollout checks for each supported target. Hosted CI configuration alone cannot close these rows. |

## Phase 22 inventory

The L3, R2 and D3 checks used a private Windows-backed library with two
Markdown books. Five of 173 chapters in the second book shared one title.
At 420 × 840 Chrome opened that book from its overflow menu in a second tab.
A simulated null popup handle produced the localized failure. A missing ID
produced the missing-book notice. Conflicting query IDs caused no lookup.
The reader opened chapter 121 at 37%. After reversing the search, Jump
cleared an excluding term, kept a matching term and centered the active
chapter. Selecting chapter 8 opened its own text. The server recorded a
bookmark only there. Selecting a range among the five matches marked only
4, 8 and 121 as read. Reload, CLI reads and the integrity check agreed.

The original tab still offered chapter 121 after the second tab saved
chapter 8. The checked write showed a conflict and kept the second tab's
position on request. The regression tests cover looking up one fresh book
before resuming, including a failed lookup, Back and a superseding action.
An explicit row still requests that chapter. The detail buttons keep the
existing restart and first-readable fallback. The list is a searchable
bottom sheet on the tested phone-width browser. Reference image 08 shows
a side drawer. Screen-reader and physical gesture comparisons stay open.

After the fix the second tab saved a mid-chapter position in chapter 173.
Resume in the original tab opened the same passage. The tabs produced
identical screenshots with controls hidden. The same check using the
shelf shortcut matched in chapter 4. After restarting in WebView2 mode
the CLI reported chapter 4 at 26.0874%, one bookmark on 8 and exactly
three read chapters (4, 8 and 121). Database verification passed.

A separate Windows Debug probe exercised the runner's command-line
handoff and the book menu in two hidden processes. The child opened
book 2 with one lookup, Back worked and closing it left the parent able
to open book 1. An invalid ID did not launch a child. This used a
memory-backed preview and the Flutter runtime without plugins. Packaged
native startup, OS window management and real lock transitions stay open.

On the Windows server, an existing two-chapter synthetic import reopened after migration from schema 23 to 24. A separate CLI changed the position while Chrome was reading, then changed it again during the conflict prompt. The earlier prompt could not overwrite that second edit. A new review offered the latest 83% position. Choosing the current visit saved 36.0704%. The server in WebView2 mode and the CLI agreed after restart.

The compiled guest returned two pages for each of four catalog paths in Chrome. A three-chapter linked book downloaded successfully. After shortening a single synthetic chapter in the stopped test profile, the health sheet found one issue. Repair restored the 116-character text, read status and bookmark, and the next scan found three healthy chapters. Cancelling cleanup sent no write. A second client changed the selection while the next review was open. The app refused it and showed all five offline chapters. After a fresh review the app removed two read copies and retained the bookmark, progress, two protected local chapters and one unread download. The shelf reflected the counts and the CLI confirmed them after restart. The guest used private cached pages. Live source behavior remains open.

The Windows-backed Chrome run used a fresh Markdown import. At 420 × 840 all five destination shortcuts reached their expected outcomes, including the empty-source explanation and reopening the same passage from History. At 1000 × 685 the rail opened the download queue and keyboard navigation opened search. Cancelling the file picker left Lora intact. An imported Roboto face survived a preset change, reload and cancelled deletion. Confirmed deletion restored Lora at the new size. A secure loopback Chrome context actually granted and released the screen wake lock three times across reader sessions and a settings sheet. Denying permission in that isolated context produced the localized warning. These checks do not establish device power behavior, TalkBack or a physical E-Ink display.

The [workflow inventory](workflow-inventory.md) records 33 comparisons with the [reference evidence](phase-22-evidence.md), including 19 checked-in UI states. The initial comparison inspected source and existing captures. It leaves runtime gates open. Track the browser voice consent path (T4), unenforced network preferences (D3), scheduled backups (B2), linked catalog completeness (S4) and Android Back (N2) as immediate decision points.

Trace the active default route, preferences and behavior before comparing a screenshot. Preserve the reference installation, app IDs, files, data and signing keys. Record expected result, observed result, platform, test or screenshot, severity, owner and follow-up for every workflow. Use separate states for verified, partial, missing, deliberate difference, platform limitation and blocked. A navigation entry alone proves only that it opens.

| Area | Workflows to exercise |
| --- | --- |
| Library and organization | First run, existing and empty shelves, categories, rules, sorting, filters, search, selection, bulk changes, removal and restart |
| Reading | Details, chapters, navigation, progress, text and layout preferences, typography, themes, E-Ink, gestures, keys, accessibility, localization and RTL |
| Sources and jobs | Existing approved repositories and modules, upgrades, challenge and permission handling, downloads, refresh, retries, interruption, recovery and offline reading |
| Language and speech | Translation, queue, glossary, replacement rules, profiles, playback, audio focus, service lifecycle and hardware controls |
| Data portability | Supported file formats, exports, user-selected storage, old and current backups, preview, restore, rollback and device transfer |
| Personal library | History, statistics, achievements, annotations, bookmarks, notes, quotes and their behavior across restore or source replacement |
| Accounts and privacy | Tracking, sync, conflicts, sign-out, permission denial, credentials, lock, consent, diagnostics, community and moderation where applicable |

## Repeatable storage checks for phases 27 and 29

### Recovering missing chapters

An offline Chrome session on the Windows server declined a ZIP review,
rejected a damaged gzip file and refused a stale approval after the CLI
filled a chapter. A second book recovered two of three chapters. Opening
all three retained the original middle text. The CLI confirmed both books,
four readable chapters and both bookmarks after restarting the same test
profile in Windows app mode. The 50,000-page limit now spans
repeated fields and delimited lists. Separate tests cover concurrent
updates, missing tables, interrupted writes and the scheduled reader lock.
Eight extra browser tests passed with a private runner copy using URL
separators and the shipped Arabic and Spanish catalogs. The stock Windows
Chrome test runner returned 404 for CanvasKit. Live runs used the normal app.

The Samsung test package passed eight private provider cases and Media3
controls with simulated focus loss. The probe and ordinary debug APK
passed manifest and compiled class checks. This covers neither external
grants nor elapsed schedules. No enabled TTS service was present. A process
exit before cleanup can leave a bounded private picker copy.

### Reading and exporting imported text

The Windows debug CLI and loopback server exercised a synthetic EPUB
with a hidden heading, navigation text and one visible chapter. The
reader showed the visible title and all three paragraphs in order.
Export and reimport kept one book and the same chapter text. A 101-level
heading and a truncated PDF failed without adding books. A valid text PDF
retained both pages in order. Separate TXT and Markdown imports retained
the English, Persian and Spanish passages. The Markdown book reopened in
chapter two. The CLI separately exercised a 4,096-byte multibyte heading,
longer headings of 4,097 and 8,193 bytes, and an 8,193-byte book title.
Listing and export succeeded for all four. Correcting a formerly misread
title can change the identity of a reimport. The original book is retained.

Chrome at 420 × 840 used the Windows server with external requests
blocked and CanvasKit supplied from the local build. Before the fix,
Persian characters in the TXT chapter displayed as boxes although the
CLI returned the original text. The bundled 255,280-byte Noto Naskh
Arabic face restored the glyphs. The license page showed the font's
copyright and OFL text offline. The seven reviewed RTL comparisons now
load the exact production face. The bundled fonts cover all 54 Arabic
and 52 Persian code points in the Arabic block used in those catalogs.
The same offline check now renders all nine previously missing native
language labels, including Bengali and Hindi. Ten subsets add 1,254,632
font bytes. Chrome showed Traditional Chinese and RTL Arabic at 320 pixels.
This covers interface strings, with separate checks needed for book glyphs,
emoji, scanned PDF text and actual device file pickers.

The reader takes its base direction from the first letter or explicit
direction mark within the first 512 UTF-16 units. A neutral prefix
inherits the interface direction. The same direction applies to page
measurement, individual pages and selection. Turning pages still follows
the interface. Mixed paragraphs share a chapter base direction. The
reader preserves the original text and note offsets. With Persian selected,
the English sentence retained its final period after a browser reload.
After a WebView2 restart against the same isolated database, the CLI
confirmed all four books, both paragraphs and the bookmark in the mixed
chapter, the Markdown position and a successful integrity check.

Use synthetic temporary libraries. The ordinary suite forces SQLite to hit a per-database page cap during an upgrade and an import. It verifies retained text, progress, bookmarks, rollback and a clean retry. The ownership tests add a hard link to an open library, require reads and writes to fail and check that normal access recovers after removing the alias.

Run the concurrent restore scenario from the engine directory when changing startup, restore, ownership or pool behavior.

```sh
cargo test --locked -p omnira_engine --test backup -- --exact repeated_restores_preserve_concurrent_reading_across_reopens --ignored --nocapture
```

In two Windows development runs the ten integrity checks passed after 120 restores, 60 repeated imports and 240 progress and bookmark updates per run. The first run reported 2.738 seconds inside the test loop. The second took 2.523 seconds wall time for the test process and peaked at 13,062,144 sampled working-set bytes at 50 ms intervals. These are separate observations. Keep the exercise free of timing assertions. Actual device storage exhaustion, long sessions and physical interruption still require separate testing.

### Reader appearance and opening

Chrome on the Windows server restored the illustrated sample and opened
the bookmarked text and pictures. One request now returns chapter text
and its saved translation. Showing the original restores its illustration.
The separate photo check runs only in an eligible foreground reader.
Chrome cancelled selection, rejected a bad file, previewed a still PNG,
saved it and refused a stale removal after a second client changed it.
Chrome on the restarted WebView2 server reopened the French translation,
photo and shadow. Confirmed removal left the embedded illustration intact.
A 6 MiB selection originally read six chunks. The repeat read none and
sent nothing to the server. An offline emoji still lacked a web glyph.

The Android unit suite passed 75 cases. The Samsung probe passed 73
including window-level brightness requests, an out-of-range request,
release and the native photo round trip outside backups. The ordinary
debug reader retained launcher and links without synthetic display flags.
This does not measure luminance or exercise a real photo provider.

### Illustrated reading

The compiled fixture preserved text, an image and more text in order.
The host rejects revoked grants and partial downloads. Synthetic tests
cover rollback, pending history, reimport and damaged image data.
Windows passed 70 native cases with two platform skips. The isolated
Samsung passed 72 cases, including Arabic page reflow and a native
two-chapter import, export, backup and reopen. Only the test window
uses the shell permission and display flags in the inspected debug
and profile APKs. The ordinary debug APK was inspected without install.

Chrome against the Windows server rejected a missing picture, imported
two chapters, exported three images and reimported without duplication.
The checked backup preview and restore in a fresh WebView2 server profile
agreed on one addition. Chrome resumed the image-only chapter in order
with the first bookmark intact. Replay skipped the duplicate. Both import
and restore notices stayed on their own screens during immediate navigation.
The CLI extracted identical PNG bytes
before and after recovery. An outdated revision left progress and the
destination unchanged. These were synthetic offline checks. External
providers, large media collections and video playback remain open.

### Reading history and translation approvals

The Windows debug CLI restored a synthetic book containing three chapters
with the same heading. It started with a 60-second completed visit to A.
Each of seven cases merged, replayed, exported, restored to a fresh profile
and replayed again. The control used the original order. The other cases
changed the order or the active source, including a simulated reconnection
and undo. Six cases originally miscounted completions. All seven now report
two sessions and 120 seconds. Distinct chapters receive ten words of credit
and repeat visits to A receive five. The local 42% position, read state,
bookmark, text, history, highlight, note and quote cards survived.

A later checkpoint using the same session and reordered key A reached
120 seconds. A different chapter in A's original slot could not extend
the 60-second session. The Rust tests include a real reconnect and undo,
a changed link after review, refusal of a conflicting key and exact replay
of a retained chapter with no remaining link. Previously detached records
have no durable chapter identity. Their session time survives but a reused
ordinal can still affect completion credit.

The same build used a synthetic loopback translation responder. An edit
one millisecond later was the control. Previously, a same-time edit was
lost on a late reply or a retry after interruption, HTTP 503 or timeout.
Both late replies now returned conflict (exit 5). The other requests
returned unavailable (7) and timeout (124). All four retries returned
conflict before contacting the responder. All four original and four
reopened integrity checks passed. The actual HTTP adapter also rejected
a late reply after an edit through a second client. The upgrade test
requires explicit new approval for old replacements and verifies the
new operation succeeds. No external service or account was used.

On the Windows-backed Chrome client, two reviewed uploads added one new
book and then merged a second visit into the duplicate. Reading Hub showed
two minutes and two chapters. A replay, a third visit and a later
checkpoint through the CLI left three visits, four minutes and ten words.
The conflicting preview failed. Reopening Reading Hub showed the four
minutes. The local position, bookmark, history, note, two quotes and all
three offline passages matched after the merge. The restore notification
counts books and duplicates, not newly merged personal records.

The same browser approved a translation through a loopback responder.
Another client changed the stored translation without changing its time.
The reply was refused and cancelling left just one provider request. The
reader still showed its earlier view until refresh, which loaded the
other client's edit. A second explicit approval succeeded. The result
survived closing the responder and reopening the chapter. This exercise
used synthetic text, no account and no API key.

### Protected browser sessions and diagnostics

The same isolated Chrome profile imported a test font. A normal restart
read it. After enabling app lock, a direct chapter launch showed only
the lock page. No shelf, saved font or chapter request was observed.
A failed unlock only submitted verification. A successful unlock then
loaded the shelf, saved font, selected chapter and translation. The
test disabled its temporary lock through the authenticated settings flow.
This tests the app's privacy boundary. Server access control is separate.

A controlled browser clipboard first denied the diagnostic report. The
UI reported the failure. On a second attempt the test received one bounded
plain-text report without the synthetic title, note, host or book text.
The host clipboard was untouched. Actual OS clipboard behavior, screenshots
and lifecycle protection require separate platform checks.

### Concurrent category review

On Windows, the CLI assigned synthetic books 2 and 3 to the first
category and book 1 to the second. Chrome selected both books in the
first category and opened the editor. After the CLI removed book 2 from
the first category, the still-open editor added both books to the second.
The first category contained 3 and the second contained 1, 2 and 3.
After a browser reload, cancelling the reopened editor left the selection
unchanged in storage. The CLI connected to the same synthetic profile
after a Windows WebView2 app-mode restart. Both category sets, three
sessions, four minutes, the bookmark, note and two quotes survived.
Database integrity passed. This reproduced a stale approval.

After the transaction check, the same two-client replay rejected both
editing categories and removing memberships. The first category kept 3,
the second kept 1. Chrome selected only 3 for fresh approval. Repeated
CLI edits with the old reviews returned exit 5 and changed nothing.
New reviews succeeded. The Windows-backed web UI retained the settings
scroll offset and font query across rapid tab changes. After an app-mode
restart, the CLI confirmed all three books, the reader bookmark and the
final category sets (empty and 1). Integrity passed.

### Rollback during a batch cancellation

Two Windows debug CLI runs used the schema 24 Downloads recipe scaled to
1,280 books, 25,600 chapters, 128 jobs and 2,432 pending chapters. An
isolated test trigger raised a SQLite write error halfway through bulk
cancellation. A rolled-back calibration verified 64 jobs and 1,216 pending
rows remained at the failure point. Check each failure for exit 6 and
`storage`, reopen through a new process and compare every job, pending row,
token, owner and linked chapter. Read offline and change progress between
rounds. Remove the trigger from the fixture, cancel one job and retry the
batch. Check downloaded text, marks, progress and database integrity again.

All 12 simulated failures rolled back exactly. All 16 integrity checks passed.
The runs took 6.401 and 5.766 seconds, with 178 processes, no unexpected
exits and a maximum sampled working set of 19,443,712 bytes across 617
observations. The debug binary digest began with `48bfa1757ac0`. Each
run used a fresh offline profile. No physical disk exhaustion, process
termination during a write or real network outage was involved.

## Evidence for phases 23–32

Use a row per platform and workflow, keyed by reviewed revision and package digest. Record fixture version, build mode, device class, prerequisites, steps, expected and actual outcome, evidence location, known limits, test owner and local fix commit. Keep private materials outside version control. Recheck affected rows against the candidate after a change.

| Phase | Evidence required to close the gate | External dependency to record if missing |
| --- | --- | --- |
| 23 | Every confirmed gap resolved or explicitly accepted with scope and impact. Representative success, denial, offline, cancellation and retry tests on applicable clients. No inert production actions. | Product decisions for intentional divergences |
| 24 | Complete screen × locale checklist, no app-authored literal labels, reviewed visual changes, focus and interaction tests, real assistive technology pass. | Native screen readers, devices and language reviewers |
| 25 | One approved end-to-end success and failure/recovery record per supported service. Verify policy isolation using authorized roles and two-device reconciliation. Use synthetic content or specific consent. | Explicit account and action authorization, test roles and devices. No unrequested messages, charges or moderation actions |
| 26 | Repeated comparable cold and warm runs with median, tails, frame misses, power, thermal and memory samples. Record duration, target, workload, before/after and exceptions by platform. | Representative lower-end hardware, measurement tools and controlled conditions |
| 27 | Expected and recovered counts and sampled content agree after restart. Preview matches apply. Damaged originals and local edits survive. Zero unresolved critical privacy or data-loss issues. Dependency and license report reviewed. | Consented backup copies, storage providers, transfer pair and privacy review |
| 28 | Each supported combination built and exercised. Restart, loss of network, OS rejection, worker and audio lifecycle outcomes documented. | Hardware, OS/browser matrix, notifications and physical controls |
| 29 | Record soak duration, queue and library sizes, memory trend, crash count, restart outcomes and post-run integrity. No unexplained growth or release-blocking failures. Use isolated low-storage fixtures. | Long-running devices and dedicated temporary storage |
| 30 | Package inventory and checksums, size, dependency notices, privacy/store review, opt-in and disabled reporting tests, clean install and all supported upgrades with rollback proof. Validate CI on real runners. | Authorized signing environment, prior signed builds and review owners |
| 31 | Approved cohort and channel, anonymized participation and workflow coverage, triage log, fixed build and successful retest per blocker. Require genuine private alpha and public beta feedback. | Authorization to distribute and contact, consenting participants and a feedback channel |
| 32 | Explicit per-platform decision, completed rows, linked evidence and unresolved risks. Any unmet required gate keeps that platform on hold. | Release owner review and separate authorization for any external release |

For release triage, block on known security exposure, lost or overwritten data, an unusable core path or a release-blocking crash. Reproduce in a safe profile, fix the owning layer, verify recovery, add a regression test and retest the package. Keep emulator, loopback and synthetic service results clearly labeled. Allow no external transmission of raw reports, credentials, account identifiers, private books, screenshots or backups.
