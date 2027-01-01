# Engineering progress and resume point

**1 January · illustrated source punctuation.** The host now round-trips the existing percent-escaped punctuation in Arknights book and chapter keys. The exact sample failed the regression before the patch. The rebuilt Windows reader rendered page 1 of 58 of Generalissimo, Forward! from the Arknights Comics v4 package. The locked source-host suite passed 151 unit and 22 integration tests. Four external-fixture tests were ignored.

**1 January - illustrated source chapter keys.** The Elan School and Swords Comic archives emit chapter keys with one terminal slash. Omnira now projects those keys to same-origin library URLs and restores the original bytes for resolution. The regression failed on Elan School before the fix. All 149 source host tests passed. The Windows-backed server rebuilt successfully. The rebuilt Windows-backed reader opened Elan School chapter 1, showed eight pages, and rendered page 2 after advancing. Swords Comic page rendering is still open.

**31 December · trusted video stream discovery.** `80e74dc3` treats installed sources and extractors as trusted. Watch now looks up every server four at a time and follows extractor menus three levels deep, up to 48 child lookups. Before, it followed four children one level down. Grouped server searches accept extractor hand-offs and additional destinations. The host allows eight extractor hops, 64 handles and 256 tracks per menu, up from 4, 16 and 64. The new widget regression failed on the previous discovery code because only four mirrors were requested. Passing checks: 148 source host tests, 67 engine video tests, 65 Flutter video tests, Flutter analysis and the architecture check. The CLI chain test passed. `chain_binds_the_catalog_reference_and_the_terminal_grant` fails with identical output on the base revision. Omnira-sources `ae8c818c9` (CineStream v20) moves nine stale regional roots to CSX's current list and passed 348 offline cases and 170 native tests on the raw module. Open: the optimized package, the Windows-backed player and the device. Follow-up `9c8c79b9` gives an anonymous non-step provider lookup eight GETs on any public HTTPS origin, up from two on one origin. Lookups with a session keep two. The offline CLI now replays provider fixtures under the same budget and access as the app. Omnira-sources `70cfa3d16` (CineStream v21) uses this: when a site's own root fails like a moved site, it reads CSX's address list once and retries at the listed root. Passing checks: 148 host tests, all CLI suites except the base-revision extractor failure, and 351 CineStream cases plus 171 native tests. `compiled_source_lists_a_cover_over_http_and_reuses_the_approved_thumbnail` also fails on `80e74dc3`. The pinned CLI rejects the new fixtures. Use a CLI built from this revision.

**31 December · novels, manga, movies and series.** Revised the opening and closing scenes of the trailer from `4f84e779` and added a [reading and playback guide](../../README.md#read-listen-or-watch). The library and text reader use Flutter previews. The manga and filmstrip sequences are original illustrations. Chrome played the linked trailer locally and showed the complete banner loop. The still image, four widths and all 80 local README references passed. The 18-second exports each decoded 540 frames with the same audio track. Published GitHub rendering remains unchecked.

**31 December · Omnira trailer.** The new [18-second loop](../media/omnira.svg) follows illustrated covers into the library and opens The Night Ferry in Night Focus. The [MP4](../media/omnira-trailer.mp4) adds an original instrumental score and holds the closing title. Chrome played the video locally and showed the full animation cycle, with a still for reduced motion. All 75 local README references resolved. The 1280 × 640 MP4 decoded through all 540 frames with 18 seconds of audio. Check the README and video link on GitHub after publication.

**31 December · README discovery.** Updated the banner from `0ba67c94` with close-ups of offline chapters and Night Focus. Added a descriptive heading, a download button, a format guide and LNReader migration steps. The local Markdown preview passed 74 link and media checks. Chrome showed the animation and reduced-motion still at widths from 320 to 1,012 pixels. The latest release listed the documented Android, Windows and CLI packages. Verify the rendered README on GitHub after publication and compare referral traffic with the previous period.

**31 December · README animation.** The 12-second [Omnira banner](../media/omnira.svg) uses the existing Flutter previews for Library, offline chapters and Night Focus. Chrome loaded the local README header at 320, 375, 880 and 1,012 pixels wide. Frame comparisons confirmed animation by default and a [still image](../media/omnira-still.webp) for reduced motion. All local README media references resolved. Check the rendered banner and Install link on GitHub after publication.

**30 December · gray cover skeleton.** Pending, missing and failed covers now share one brief shimmer. The image and neutral-color regressions failed before the respective fixes. On an isolated copy of `afd29ee3` with the cover changes, all 60 focused Flutter tests and four affected screenshots passed, along with formatting, analysis and architecture checks. The broader run passed 86 cases and reproduced the existing Spanish cleanup dialog mismatch with identical output on the base revision. The isolated widget run omitted the Rust build hook. The shared tree had a separate missing `parts::captured_text` function and a stale contract stamp. Recheck the integrated build after that work lands. Browser and device checks remain open.

**30 December · follow-up to `7fd3f3fd`.** The desktop test in `665132ec` separates rendered document Fetch from the approved cookie handoff. `bd1d7dd3` covers short Windows export locks and invalid extractor routes. `21b2ff11` preserves existing tracking links while keeping missing books private across migration and restore. The recovery selection passed 114 tests. The Windows migration fixture now seeds a real book and checks a missing one separately. All three account tests passed. CLI interruption and LAN checks passed.

The integrated UI run passed 296 tests covering queue and history isolation (`70695603`), interrupted page turns (`7f69fa3f`), lazy language selection and landscape keyboard layout (`ecb7439c`), player recovery, speech and WebView controls. Android ran 189 JVM tests. On Windows the stock Flutter browser runner used backslashes in the CanvasKit and test paths and stalled before the first case. The separate runner normalized only those paths. Chrome passed 14 browser cases in JavaScript. The file guard suite requires a native temporary directory, so its 25 tests and three Android scheduling cases ran on the Dart VM. See the [platform handoff](../../RELEASE_HANDOFF.md#current-integration) for the remaining gates.

The [v3 source catalog](source-compatibility.md#sdk-013) retained the published SDK 0.1.3, all IDs and grants. Local app `187fbc10` filters captions by the selected or inherited video edition while retaining shared tracks. Both regression cases failed before the fix. The 89 focused engine tests, Rust formatting, strict engine, CLI and host Clippy, and 28 contract checks passed. Recheck mixed-edition playback on the isolated client.

**30 December · release integration.** Use the [handoff](../../RELEASE_HANDOFF.md#current-integration) for platform checks and [SDK 0.1.3 evidence](source-compatibility.md#sdk-013) for package versions. The six earlier CineStream failures were resolved in v13. All 153 native tests passed, and the CLI replayed 199 cases on each of the raw and optimized builds. The current Archive preset reached HTTP 206 for Big Buck Bunny and Pioneer One S1E1 after approved redirects. Player verification is separate.

Local app commits `214798d0` and `0b0f6e2e` cover extractor validation and independent ABI 1 upgrade fixtures. The combined engine ran 1,640 automated tests. The optional suites ran separately, including the historical guest pairs. In five alternating debug runs against 500 synthetic books with 100 chapters each, refresh selection reduced 1,000 reads to four and serialized 77,180 bytes instead of 8,585,882. Median read time went from 1,346,907 to 12,085 µs. Measure real startup, navigation and frame times on hardware separately.

**SDK 0.1.3 published.** [Release run 52608197261](https://github.com/IReaderorg/Omnira/actions/runs/52608197261) published [omnira_source_sdk 0.1.3](https://crates.io/crates/omnira_source_sdk/0.1.3) from `86df0ed8`. The downloaded archive SHA-256 is `145dbd985ea058a8b010712923e5ea36bf8c75a59bdeb130ce9b82327acff746`. All 37 Rust files and the original Cargo manifest matched the checkout. Omnira-sources `e4d17697` updates 378 pins and 367 verified lockfiles and uses the released helpers in CineStream v12. The locked WASM workspace check passed. Test Source, FreeWebNovel, Blender Open Movies and CineStream passed a combined 79 offline cases on raw modules and again after optimization. Source repository publication is separate.

**29 December · independent video subtitles.** SDK 0.1.3, the negotiated host role and the offline source CLI are in `9e076c89`. The engine and both player transports are in `d53bb193`. Omnira-sources `84436b68` adds CineStream v11 service lookups. Use matching builds and the [subtitle setup](../../README.md#choose-video-subtitles).

Focused checks passed for the SDK, 136 host unit tests, 17 host WASM tests, 30 CLI tests, 65 engine video tests and three server media contract tests. One optional host fixture was ignored. A parallel video run hit `source.rate_limited` in an extractor test. After isolating the new test origin, serial and parallel rechecks passed. A synthetic installed WASM exercised approval, duplicate removal, cancellation, a timed WebVTT line and revocation. Each CineStream build passed 41 offline CLI cases. The 24 reference guest cases passed. Six pre-existing CineStream native failures remain recorded in the source migration reference.

The Flutter player in `4771be74` passed 67 Windows widget tests, focused analysis, localization and architecture checks. The Flutter Chrome runner stalled before tests in JavaScript and WebAssembly modes. A separate headless Chrome check on the generated player document distinguished the SDH label from the es-MX tag. A local six-second silent WebM advanced with a one-to-three-second cue. The showing track had no active text at 0.26 s, the expected line at 1.51 s and no text at 3.43 s.

No external provider traffic, device acceptance or release was tested. Verify an approved service with a permitted movie and episode on the Windows-backed app and a separate device probe. Confirm advancing playback, text synchronization, language choice and a denied search without loss of the active track. Wyzie remains unavailable pending a credential-safe service route.

**29 December · Android signing.** The first APK consumed the process's keystore variable, so the second failed with a missing-secret error. The release script now checks all inputs first, decodes one temporary keystore for the batch and excludes signing credentials from verification commands. The regression failed on the old code and all nine release tests passed after the fix. Android SDK 36.0.0 signed and verified three temporary fixture APKs with one disposable certificate and checked alignment. Hosted signing on a new tag remains open.

**29 December · release builds.** [The rc.3 run](https://github.com/IReaderorg/Omnira/actions/runs/52587918909) spent 2,620.8 seconds on Android assembly. The macOS CLI job was cancelled before any steps ran, which skipped signing and draft creation. [Release tags](signed-releases.md) now build the three APKs in parallel with Gradle and per-ABI Rust caches warmed on main. Tags skip test suites and can include an existing macOS CLI from a push of the same commit to main. Windows and Linux CLI archives and all three APKs remain mandatory. Actionlint, offline checks of the workflow matrix and four macOS artifact scenarios passed. All 30 focused packaging, signing and launcher tests passed in an isolated checkout. The existing checkout failed an unrelated workspace registry ownership check and its registry was left untouched. On the next new tag, check Ubuntu APK assembly, cache hits, elapsed times, signing and draft contents. No hosted release or device run was performed locally.

**29 December · source publication and movie lookups.** Omnira-sources `3b426882` fixes [the BacaKomik failure](https://github.com/IReaderorg/Omnira-sources/actions/runs/52561561549/job/162641571298). The job's digest prefixes identified 223 changed packages among 1,683 previous entries. Mangack already had v2. The remaining 222 now declare v2 and the validator reports all conflicts. The version rehearsal, 92 packaging tests, BacaKomik inspection and seven Mangack cases passed. A fresh hosted publication remains open.

Omnira-sources `5c330977` restores the BollyFlix movie listing and FastDLServer to GDFlix route. The engine scopes anonymous public HTTPS media and captions to playback, leaving source network rights unchanged. Focused checks passed for 132 host tests, 61 video tests, Clippy, 51 compiled BollyFlix and extractor cases, eight CineStream cases and 24 reference cases. A separate Windows server binary installed all three modules in a disposable profile. Windows denied replacing the default executable. Six existing CineStream native failures reproduced on the unchanged revision. Two series fixtures exceed the CLI's two-response limit. The Dune sample reached a GDFlix listing with an additional intermediary. Verify an authorized terminal stream in the player before claiming playback parity. No live media or device check.

**29 December · Mangack chapter lists and Browse covers.** In a disposable Windows server, Absolute Sword Sense chapter 1 failed with `source.limit` after the guest read the index twice. Omnira-sources `1a96f1f7` also normalizes chapter labels and declares the image CDN. The optimized v2 guest returned 215 chapters and a plan with 49 page references. No page images were fetched, and the package was not published. The shared [cover preview](../cover-preview.md) accepts ten raster formats and keeps the existing decode limits. Focused checks passed for 49 engine tests and 31 offline CLI cases across Mangack, FreeWebNovel and Test Source. Image rendering for the live chapter and device verification remain open.

**29 December · desktop verification.** [Verify desktop](https://github.com/IReaderorg/Omnira/actions/runs/52544739234/job/162571719789) failed 27 Flutter cases on `612939c0`. Local fixes `920342d9` and `aca97182` restore approval prompts, release completed repository reads, update the Persian heading snapshot and exercise the current verification and listening controls. Flutter 3.50.3 passed 182 focused tests in an isolated copy of the committed Flutter code and 174 in the working tree with the native build and pending gallery edits. These runs overlap. Formatting, Flutter analysis and architecture passed. The full hosted workflow and canceled macOS CLI job still need a fresh run after publication.

**29 December · illustrated library keys and WebP covers.** Local fix `70640999` and sources note `befb7d5b`. The browser previously showed placeholders and the app rejected relative keys during save. Focused checks passed for 52 Rust tests, 20 Flutter tests, 25 compiled guest CLI cases, formatting, library Clippy, Dart analysis and architecture. The optimized local Mangack guest returned 24 linked identities. A disposable Windows server returned a PNG thumbnail and saved the approved still WebP as PNG. The browser reopened a synthetic linked book and displayed the artwork after reload. The compiled guest also handled synthetic details, chapters and an image reference offline. The unoptimized live listing returned `source.limit`. The installed module digest differs. Rebuild the server after the running executable is released, reload Browse and recheck a permitted live save and first page. No device or release verification.

**29 December · Glacier icon.** Asset revision `86b85a5c` passed the architecture check and PNG, ICO and mask checks. Verified the web build, Windows debug executable and bundled mark, and launcher resources and mark in all three Android release APKs. Windows native integration passed 73 tests with two skipped. The debug APK build timed out on a shared Flutter lock. All three release APKs passed the package checker. No Android device was connected. Check the normal and themed launcher masks on the separate probe when available.

**29 December · source builds and catalog split.** [Repair and discovery evidence](source-compatibility.md#sdk-012) covers the authorized sources pushes through `46d507a7`. The app revision `20fe0e83` includes the discovery contract and generated bindings. Keep unrelated app and local-only source patches out of publication. See the [release handoff](../../RELEASE_HANDOFF.md) for pending checks.

**29 December · published SDK.** [0.1.2](https://crates.io/crates/omnira_source_sdk/0.1.2) matches the archive reviewed at `47c7b064`. Source main `6fbd4fc4` uses the exact registry pin.

**29 December · source WebView integration.** Shared Rust checks reject restricted documents and bind a rendered page to the interrupted command. Android and Windows have isolated source visits and session recovery. These coding checkpoints await verification. Keep all port queues paused per the [release handoff](../../RELEASE_HANDOFF.md).

Use the [phase plan](productivity-roadmap.md) for priorities and the [main roadmap](../engineering-roadmap.md) for engineering goals. Check the current Git status and recent commits before resuming. Keep the two existing Windows Flutter registration changes out of unrelated commits.

## 2026-12-29 UTC Development disk use

Local commit `4f59cf50` makes full debug symbols opt-in. The [Rust build guide](rust-builds.md#development-disk-use) records the Windows comparison, override and automatic cleanup policy. Inactive Cargo intermediates and older Flutter build intermediates accounted for about 85 GiB reclaimed locally. Existing executables and local profiles were retained.

Development launchers now prune old checkout-local build intermediates before work. A disposable Windows SDK target aged nine days went from 104.1 MB to 59.5 MB. All 23 unit tests passed before cleanup and after rebuilding. Synthetic copies of 22 Flutter directory layouts were recognized. Of 84 focused tooling checks, 82 passed together. The sandbox denied creation of a hard link and the existing workspace registry failed its ownership check. The hard-link case passed separately with filesystem access and the workspace case passed in an isolated checkout. The registry was left untouched. No background job or platform build was required.

The clean SDK unit test target shrank by 28%. The full-symbol override restored the original debug level and passed the same 23 tests. All 30 SDK tests including integration cases and doctests, SDK formatting, strict SDK Clippy and seven build measurement tests passed. Workspace formatting still flags eight unchanged files in the source CLI, host and engine. Full workspace, app and device checks remain unverified.

## 2026-12-28 UTC Playback and extractor integration

Engine `f74d4b4f` adds scoped extractor routing and playback sessions. Player `2a1688ca` keeps server failures local and preserves the active video during subtitle recovery. Omnira-sources `b92cd429` keeps 22 drafts out of release packages and retains CineStream v6 as a preview. All 23 optimized identities, versions, grants, media labels, sizes and digests matched. The same 255 offline cases passed on raw and optimized modules. Test Source and FreeWebNovel added 24 passing cases on each build form. Native source tests (92), packaging/tool tests (74), strict Clippy on native and WASM, release WASM and formatting passed. Four more dense ARD replays and four temporary-cookie cases passed. The cookie denial made zero requests. The existing user CLI is unchanged. Use a locally reviewed build with `probe` and `extractor` for these checks. The public SDK pin remains 0.1.1.

- In `engine/`, locked offline workspace tests passed 1,454 cases. All 19 opt-in tests passed separately, including the SDK fixture, service retry, restore and refresh comparison. Both historical ABI 1 pairs passed upgrade, reopen, rollback and artwork checks with the original names. Current guests ran separately against their own IDs. Twelve preserved input digests matched. Formatting and strict workspace Clippy passed.
- Flutter formatting, analysis, architecture, 31 locales and the release web build passed. The Windows suite passed 1,655 tests. Chrome passed the five player tests and the browser-only backup case on JS and WASM. Its three native-only cases passed on Windows. Stock Flutter 3.50.3 on Windows stalled before running a Chrome case. The disposable runner only normalized two Windows URL paths in `flutter_web_platform.dart`. Tests and the installed SDK stayed unchanged. Repeat with a corrected stock runner.
- On Windows with a disposable profile, C3TV's 1080p English recording advanced to 56 seconds with subtitles. The CLI read 612 cues. ARD's 400-entry series yielded five HLS resolutions and 135 German cues. The app rendered German captions, switched to 360p, resumed at 35 seconds after restart and played to 66 seconds at 540p.
- VaPlayer returned HTTP 404 before media lookup could produce any stream for two permitted films and a pilot. CineStream v6 loaded all six episodes and kept them accessible after the failed server choice. Discovery catalogs returned 403. Six other CSX drafts are display-only pending authorized extractors. Keep new ports paused. See `MIGRATIONS.md` in Omnira-sources for exact stages and conditions to retry.

## 2026-12-28 · ARM64 release inspection

The [first release candidate](https://github.com/IReaderorg/Omnira/actions/runs/52358001739/job/161942537670) built the APK but stopped before inspection when PowerShell could not find `adb`. The inspector now uses the SDK build-tools directly and keeps the optional platform-tools fallback. The original missing-command failure reproduced with an isolated PATH. The corrected inspector accepted a synthetic ARM64 archive using either SDK variable or the fallback, and rejected an invalid APK. All 42 Android tooling tests, startup and worker package checks and actionlint passed. Hosted signing and approval remain separate checks.

## 2026-12-28 · Manual release dispatch

The [manual run on main](https://github.com/IReaderorg/Omnira/actions/runs/52355675509) skipped every job because only tags could enter the release workflow. The [release guide](signed-releases.md) covers the new tag field and the separate signing run. Actionlint and six release tests passed. A disposable Git repository exercised tag creation and dispatch with a simulated API, tag reuse and rejection of an existing tag at another revision. The previous development check completed 1,395 active Rust tests with 19 ignored in an isolated target. The Windows ZIP passed inspection and disposable signing with 104 entries. These checks do not establish production signing or approval.

## 2026-12-28 · GitHub Actions recovery

At `33d95420`, [the CLI run](https://github.com/IReaderorg/Omnira/actions/runs/52348103949) failed five illustrated transfer cases on all three hosts. `efac3f9b` reads both verified chapter revision prefixes and still rejects changed metadata. Windows passed 24 transfer tests, 150 active CLI tests and the cancellation check. [The application run](https://github.com/IReaderorg/Omnira/actions/runs/52348103879) passed Android and stopped at desktop catalog reproduction. `cde8bd82` regenerated four catalogs and restored Rust formatting. `e03962d4` repaired Dart formatting and lint failures. `e77b9af6` fixed strict Clippy diagnostics in playback tests. Windows passed workspace Clippy, architecture checks, 12 catalog tests, 513 engine unit tests and a clean tooling run of 297 tests with one skip. An existing server held the default debug executable open. The isolated server build passed all 133 active tests. Keep the combined check and hosted runs open.

The eight reviewed snapshots in `835f7b27` passed 26 exact visual checks. The reader setting search correction in `afdb0028` and widget tests in `5aaffc3e` passed 141 focused checks. [Signed release drafts](signed-releases.md) use the protected tag environment. The ARM64 build passed identity, alignment, APK v2 and v3 and detached signature checks with disposable keys. Actionlint and five release tests passed. Production signing, the hosted release run, Windows distribution, installation and upgrade remain open. No release decision is implied.

## 2026-12-28 · Omnira 1.0 release fixes

The [release handoff](../../RELEASE_HANDOFF.md#current-integration) records app `4885f61c` and sources `6cf97a27`. After the diagnostic worker and repository preview repairs, `./tool/dev.ps1 check` passed 1,355 Rust and 1,612 Flutter cases. All 19 opt-in Rust cases passed separately. The unsigned Windows x64 evaluation MSI passed the 100-file payload and privacy checks. Samsung restart, offline, private backup and simulated audio focus passed. The release server and Chrome passed the reader, Library, search, installation, history, playback, background queue and recovery journeys with synthetic profiles. Continue the browser-specific suites, draft, platform, performance and isolated installation checks on these exact inputs.

## 2026-12-28 · Omnira 1.0 offline draft repairs

Local coding checkpoints reach app `4fc2677d` and sources `12076d1b`, with the [migration decisions](../../../Omnira-sources/MIGRATIONS.md#offline-draft-repairs-28-december) in `7dc27725`. The previous pair passed 154 of 167 draft modules in both offline forms. Verification resumed on 28 December. App `bf188373` and sources `75859e45` passed 57 focused Rust tests, seven extended fixture tests, 81 SDK tests, strict native and WASM Clippy and all 344 offline cases across the 13 repaired drafts using the local CLI from `2cde9c26`. The full candidate remains open. Resume from the [current integration](../../RELEASE_HANDOFF.md#current-integration) and [gate order](../../RELEASE_HANDOFF.md#exact-continuation-order). The earlier installer predates the current host.

## 2026-12-27 · Omnira 1.0 cleanup baseline

The [preserved baselines](../../RELEASE_HANDOFF.md#preserved-baselines) record the pre-cleanup revisions and earlier isolated candidate. Keep unfinished providers out of production.

## 2026-12-27 · Earlier release verification

The [combined integration](../../RELEASE_HANDOFF.md#current-integration) is on local main at app `670b0336` and sources `df532b4`. The corrected Playground passed 71 tests. See the [repair record](../../RELEASE_HANDOFF.md#repair-verification) for browser failures on the next snapshot and the focused retests. Freeze the repaired app with the same source tree for complete verification. Keep post-candidate work separate. No release approval.

`722dbcfa` and `9da8979b` cover recovery and CLI packaging. See [focused results and open gates](../../RELEASE_HANDOFF.md#validation-log) for the two-host replay, native release artifacts and Samsung measurements. Complete the remaining integration, then freeze both revisions before resuming verification.

`b7b8a1f2` and `0be3cef` passed the combined automated checks and 11 Windows-backed Chrome journeys. Journey 11 still needs physical peer review. The [release handoff](../../RELEASE_HANDOFF.md#validation-log) records the separate historical bridge conflict, embedded build paths, physical probe results and remaining gates.

See the [current validation log](../../RELEASE_HANDOFF.md#validation-log). `4be9104c` fixes the service shutdown race that stopped the combined run. Through `76cb365c`, 113 affected Flutter cases, 95 Android JVM cases and 75 emulator cases passed. The browser license suite passed on Chrome JS and WASM with the isolated runner. Through `212535bf`, 106 focused Flutter tests, 106 engine tests, six restore-consent tests and 73 Windows native cases passed. Through `7cd4f806`, the same isolated integration run passed 76 cases on both Android 14 emulator and Samsung. The signed Samsung v1 job checkpoint was recovered before the two approved test-only upgrades. Private v2 document and simulated media controls passed. A fresh scheduled restart passed with 72 pending chapters. Silent synthesis remains blocked because no eligible speech service was visible. Through `e4015d06`, 114 server and 231 affected Flutter cases passed. See the handoff for provider and device limitations. Through `a39639e3`, the combined focused pass covered 164 Rust tests, 16 opt-in integration checks and 76 Samsung integration cases. Both local trial guests passed synthetic upgrade, reopen and rollback. Through `4ce003b3`, 123 community, download and reader cases passed on Windows. The signed Samsung startup and rendering probes ran with synthetic data. Timing concerns remain open in the handoff. Repeat the combined checks with guest revision `0be3cef`. Preserve the release baseline comparison and the open physical and service gates.

## 2026-12-26 · Omnira 1.0 verification

See [RELEASE_HANDOFF.md](../../RELEASE_HANDOFF.md#validation-log) for focused results and exact next steps. The combined Windows check at `e94344e2` passed 1,207 Rust and 1,402 Flutter tests with 19 Rust opt-ins and one Flutter browser case excluded. App `f470d9c1` and SDK `46e1e19` have targeted extractor evidence. Follow-up results through `4118c0ca` cover browser playback, illustrated reading, recovery, offline notices, privacy and startup, filtered shelf refresh and launch sync. The latest affected run passed 263 Flutter cases, 73 Windows integrations and the earlier 93 Android JVM cases on their respective scopes. The app bridge baseline, real hardware, combined platform checks and release gates are still open.

## 2026-12-26 · Coding in progress, unverified

- Local coding checkpoints on `main` include `93f76a3` (Android background work and playback), `8db97cd` (speech and download UI), `5aa795c` (shared engine and native/web contracts), `b0ae7b9` (editing, settings and localization) and `5a436dc` (Library, reading and playback integration). These are unverified commits, not release evidence.
- Omnira display naming is local in `9054747`. Retain installation identifiers, existing storage and upgrade paths and the folded-page launcher icon. App navigation and library changes span `c9b8491`, `458c3a6`, `c1818b4`, `a6802a9`, `a779fed`, `515795c`, `fd18e63`, `fcf6004` and `08bb913`.
- Reading and listening changes span `4a66d81`, `fc5c53c`, `22244cd`, `4c30587`, `d3ade38`, `d888547`, `372ba42`, `e7e6058`, `4368782` and `16e4c08`. Translation, recovery and account work spans `7ef2988`, `54640bd`, `8308e9e`, `e20f834`, `d3c475d` and `7aef045`. File cancellation and bounded uploads are in `b81a297` and `0c461da`. OPDS cancellation and atomic goal saves are in `9d9af14`.
- Reading, search and listening landmarks include `18bcda0`, `ae9b70a6`, `2cd89ee`, `59d0d01`, `9d9c7bd`, `4aed772`, `e3ca9bc`, `9f0c83f`, `cec3f19`, `4871f0b` and `a3ed8e8e`. Media editions, offline tracks and seeking span `a1def8c`, `6e042a6`, `a4920ca`, `d3459b6`, `0cec8c3`, `8141f0e` and `acbd98b`.
- Library, category and recovery landmarks include `313cd03`, `5f5374f`, `d5df2cd`, `a2354fc`, `be837e0`, `5035d04`, `6b53097`, `e31e827`, `60dce48` and `8feb376`. Accounts, translations and privacy changes include `4eae452`, `d2669ac`, `cbb7d08`, `3310a56`, `333ff38`, `b0cd463`, `7bb6226` and `06353151`.
- Newer checkpoints cover selected missing-text recovery from IReader and portable backups (`82d4996d`, `dfc41f93`), Drive revision checks (`34f993eb`), chapter flag undo (`f1363e33`) and position-aware sync conflict review (`ff4fbdd7`). Try replacements with an unchanged title, stale previews, sign-out and interruption before relying on recovery.
- Large-catalog work includes `2e46e37b`, `e700e368` and `41b056d8`. Illustrated reading and scanned PDFs include `8cfd5c01`, `181388bb`, `81c38fa6` and `dee1c599`. Recheck spreads, large archives, page ordering, offline reads and cancellation before tool consent.
- Reading hours (`ea824594`), speech preview and cleanup (`7fcfe81b`, `69ae03cd`), server switching (`aba7c123`), partial captions (`6d302bce`), OPDS filtering (`6b0f2ba0`) and Android language inventory (`3f583de9`) are coding milestones only. Playback hardware, platform voices, installed models and live services remain unchecked.
- More recent unverified checkpoints include chapter heading batches (`0d4bd133`), selected EPUB export (`ed2c94b5`, `77d88bc9`), saved-translation search (`7940c7e6`, `4aaed4b2`), missing illustrated recovery (`1c2b8631`) and imported metadata (`b5d31e3f`). Older readers can omit the optional details on re-export.
- Continue from per-category views (`f5b42fd8`), stored image trims (`0ffc09e8`, `6da1c9ed`), spoken search (`1c82d8d7`), Wi-Fi review (`12f04f43`), navigation filters (`c54649db`, `7a578220`), PDF scans (`e099d8e8`, `47c07a9a`), provider limits (`ccb2e10a`) local genres (`fbdc69ab`), wide-page splits (`475e345c`) and the media sleep timer (`e7f9dcb5`). Start future checks with an isolated prior database, an old server, a long offline book and lock or cancellation during each operation.
- Pending performance measurements include navigation and retention (`7210c94`, `4379c01`), chapter and shelf reads (`8aacfa4`, `82621e9`), localized and deferred loading (`a2fe930`, `8b11a4e`, `a81d01a`) and plugin activation (`b9b4008`). Compare cold and warm starts, frame times and memory on older devices. No timing or stability claim accompanies these coding commits.
- Since `a09c1450`, local coded changes include the direct reader and drawer (`9d19aae2`, `7b41d46c`, `d7cbd701`), exact author lookup (`719a63ce`, `2d102c01`), saved OPDS addresses and local rule edits (`0b30c6e8`, `4d3fc849`, `b963bed9`), EPUB and CBZ covers (`e97920ad`) and split PDF commands (`42e33e50`). See the [fixed checklist](production-readiness.md#release-checklist) for listening, video, illustrated reading, glossary and Wi-Fi changes. All candidate checks remain open.
- From `d7cbd701` through `6b84a70c`, highlights use a smaller chapter response (`d69798de`), chapter filtering retains a page (`40030af6`), and the shelf skips unused counts (`ef0a29de`). The shared translation queue operation (`6b84a70c`) covers native, HTTP and CLI. Exercise stale selections, interruption, saved-text retention and older-host fallback when checks resume. No performance measurements or candidate results yet.
- From `6b84a70c` through `a6661c49`, the [fixed checklist](production-readiness.md#release-checklist) records the affected journeys. Schema 51 (`e9079ad2`) stores local update dismissals. Schema 52 (`74d9ff50`) indexes chapter dates per book. Retain a pre-upgrade backup for older binaries. Check upgrade space, reopen, sparse links, offline data and stale approvals on disposable copies when verification resumes. Other changes include offline font sizes (`6243a1b6`), earlier book summaries (`af2e25ea`), paged favorites (`69545de1`) and fewer redraws during transfers (`46215220`, `8941fc39`).
- From `a6661c49` through `41b628a7`, [reader and import changes](production-readiness.md#release-checklist) include sparse chapter lookups and combined provider metadata. Check older-host fallback, reordered books, changed providers, automatic offline turns and interrupted selections when verification resumes. Other changes cover notebook return (`eb683753`), bilingual pages (`ede72d19`), cleanup review (`d5248817`, `7870379`) and font browsing (`5544c2aa`, `41b628a7`). Compare cold and warm lookup time and retained memory before drawing performance conclusions.
- From `41b628a7` through `440b34ce`, the [fixed checklist](production-readiness.md#release-checklist) records the affected journeys. Schema 53 adds original IReader upload dates and genres. Keep pre-upgrade backups for older binaries. Check TXT duplicate detection, pending books, upload sorting after provider replacement and v19 restore with and without media. OPDS return (`e2d3f6ae`) and saved translation paging (`36850231`) also changed. Measure large-book return and auto-scroll on older devices. No candidate checks ran.
- From `440b34ce` through `9954987c`, see [workflow changes](production-readiness.md#release-checklist). Other local changes include review approval (`63c25cfd`), offline font recovery (`9277cd26`), model identity (`13ae6084`), backup choices (`82385072`, `630a6c0c`), Android backup ownership (`57d1e9b0`), tracker state (`b80b2c3d`) and personal progress conflicts (`9954987c`). No checks ran. Revisit interrupted Android workers, playback controls, stale accounts, and unchanged passages after cleanup. Measure shelf memory, entry latency and scrolling under load before claiming gains.
- From `9954987c` through `c2c6e452`, see [release stabilization](../../RELEASE_HANDOFF.md). Other changes include tracker decisions (`41e53df4`), favorite paging (`d652c648`), schema 54 bookmark review (`48bcc663`) and local Reading Hub rewards (`7694e403`). Earlier requests to pause source contracts are superseded for 1.0 finalization only. SDK `20a029e` retains ABI 1. No candidate checks ran. Keep all source migrations and publishing paused.
- From `c2c6e452` through `106d35eb`, the [1.0 handoff](../../RELEASE_HANDOFF.md) records the implementation cutoff. Media contracts are frozen locally in SDK `00cb069` with path dependency guidance in `9d054e0`. Check the reviewed catalog, cancellation, staged updates, restore, playback and reader lifecycles on combined inputs. No checks have run on this cutoff.
- Verification started after `2fc80659`. [Validation log](../../RELEASE_HANDOFF.md#validation-log) has the scoped SDK results at `0114198`, application fixes and checks through `3dd0d028`. Keep the profile byte limit, Flutter regressions, combined checks and all device gates open.
- The [parity notes](../../PARITY.md#reader-and-media-changes--unverified) describe the main app changes. When verification resumes, cover cancellation and duplicate handling during multi-file imports, guarded clears, offline subtitles and progress, restore on earlier data, interrupted Android work and navigation on older hardware.

- The [author CLI](source-cli.md#standalone-source-authoring) and [extension contracts](source-compatibility.md#extension-lifecycle) are drafts. See `AUTHORING.md` in the separate `Omnira-sources` checkout. The existing ABI 1 and optional HTML factory remain the authoring baseline. The separately authorized IReader novel ports are unpublished drafts in the sources checkout. They are paused while the main app takes priority. No standalone release or distribution pins are available. Keep the transitional app SDK until the coordinated migration.
- Work spans reader and book navigation, plugin and source reviews, accounts, provider recovery and switching, discovery, mixed publications, dynamic illustrated catalogs and playback. Database changes cover versions 42–50, including device-local image layouts, optional publication metadata and saved translation limits. Keep an earlier backup for rollback before opening a newer schema. Optional portable sections use v17 for provider links and v18 for saved titles and illustrated reading data. Keep these drafts and the existing user changes together for integration.
- Dedicated extractors remain manageable outside search. Versioned WASM dependency plans review each new grant, reuse compatible installs, commit once and offer an offline group rollback. Exercise conflicts, stale approvals, shared consumers, disabled packages, interrupted writes and a mixed upgrade with a new dependency when checks resume.
- Verification is paused by request. Source generation is not acceptance evidence. Resume with affected Rust, CLI, Flutter, server, catalog and boundary checks, then the combined milestone gates. Include both guests, offline replay, rollback, restore, older hardware and Android document-provider behavior. Prior receipts apply only to their recorded revisions.

## Current owners and handoff

Follow the [reordered parallel tracks](productivity-roadmap.md#execution-order). All phases 0–32 and their acceptance criteria remain. Keep the [matrix](capability-matrix.md), [parity](../../PARITY.md) and [release evidence](production-readiness.md) current. No release is approved.

| Owner | In progress or ready | Next verification |
| --- | --- | --- |
| Coordinator | Phase 14 and both Phase 15 milestones passed their full integrated runs. The [schema baselines](benchmarking.md) and [Phase 16 checks](architecture-checks.md) cover reproducible inputs and inherited findings. | Prioritize Updates and History alongside [older-device performance](rendering.md#continuous-reader-resume). |
| Rust source and queue | [Both existing sources migrated](universal-sources.md#measured-migration) after direct SDK builds. ABI 1, the optional factory, scoped artwork, reviewed updates, negotiated media and ordered images have controlled checks. | Keep the source list unchanged. Check network transitions, notification refusal, playback and authorized providers separately. |
| Product parity and UI | [33 workflow comparisons](workflow-inventory.md) and [94 reference images](ireader-screen-coverage.md) cover workflows, defaults and remaining checks. Five shortcuts, wake-lock grant and refusal, imported presets, progress conflicts and chapter repair have browser evidence. | Verify accessibility, speech cancellation and reader appearance. Continue every open screen comparison, including optional workflows. |
| Data safety | Reviewed cleanup, repair and progress checks are shared by all clients. SQL rollback, reassigned mappings and stale selection tests supplement [browser evidence](production-readiness.md#phase-22-inventory). | Retain the protected-copy and migration fixtures. Exercise recovery under load and check actual document providers separately. |
| Physical and release checks | ARM64 Samsung API 34 is the Android target. [Profile rendering](rendering.md#android-repeats-after-the-chapter-layout-change) and [app startup](android-startup.md#physical-android-measurements) missed opening and memory targets. Reserve one device run at a time. | Investigate work before the first frame and on the way to a usable shelf. Repeat the same measurements after fixes. Speech needs an available local engine. Discharge, lock-screen, lifecycle and extended tests stay open. |

Continue automated checks on frozen inputs while independent work stays in separate scopes. Keep the working playground and server changes. Preserve deferred drafts for 17, 19 and 21. Prioritize contract, performance, architecture and accessibility gates that catch current regressions. Real provider accounts, consented archives, more hardware, signing, distribution and participants remain external dependencies. Continue safe local work while those gates are open.

## Recent evidence

Verified Batch 3 (`74e6f49`, `c3c0f47`, `25549d9`, `126f12b`, `724f254`,
`79eae00`, `1595f43`) end-to-end: `tool/architecture.py` (0 new violations),
`import_catalog.py --local-only --check` (31 locales, 2644 keys), `flutter
analyze --no-pub` (0 issues across `app/`), and full `flutter test --no-pub`
(**1274 passed, 1 skipped, 0 failed**, including all 23/23 goldens). Chunk 4
preloading was updated to opt-in (default `false`) and scoped to plain
`LibraryRepository` readers so `ReaderChapterOpener.openReading` retains
exclusive explicit-entry and position-conflict semantics. Against an isolated
Windows-backed `omnira-server` (`127.0.0.1:18991`, release web build, 2
seeded Markdown books), Chrome verified `Auto-scroll speed` (`1` → `3`),
`Auto-scroll interval` (`16 ms` → `24 ms`), opt-in `Preload next chapter`
toggle, 20-palette `All`/`Light`/`Dark` filter (`Nord` applied, `Lavender` and
`Yotsuba` filtered cleanly), `Secondary color` (`#006A6A`), Library `Floating
resume button` (`Continue Reading` extended FAB), Book Detail `Jump to first
unread`, Reader `Save quote` prefilled editor, `Bilingual layout` (`Interleaved`
/ `Side-by-side`), Reading Hub `Per active day` / `Preferred reading speed`
(`225 WPM`), and Storage `Reset library layout` confirmation (`Library layout
reset to defaults.`) — with zero console or uncaught page errors (3 harmless
aborted `/rpc` requests during navigation). Browser verification also caught
3 `showSettings` call sites (`more_page.dart`, `app.dart`) missing the
`onDiagnostics` callback, wired immediately afterward.

Verified Batch 2 (`1dfc578`, `9f46fdf`, `03abbe7`, `c046925`, `d12f3c0`)
end-to-end: `tool/contracts.py verify --require-stamp` and `diff --base HEAD`
(`optionalFieldAdded ChapterInfo.added_at`, 0 errors, 0 warnings),
`tool/architecture.py` (0 new violations), `import_catalog.py --local-only
--check` (31 locales, 2610 keys), Rust `cargo fmt --check`, strict `clippy -D
warnings`, `cargo test --workspace --locked`, `flutter analyze --no-pub` (0
issues across `app/`), and full `flutter test --no-pub` (**1255 passed, 1
skipped, 0 failed**, including all 23/23 goldens). Against an isolated
Windows-backed `omnira-server` (`127.0.0.1:18991`, release web build, 2
seeded Markdown books), Chrome verified Book Detail `Date Fetched` chapter
sorting (`starlight` remained ordered with both offline chapters), Reader
`Letter spacing` (`0.00 px`), `Reading speed` (`225 WPM` adjusted to `250
WPM`), `Scrollbar width` (`2`) and `Scrollbar padding` (`4`) sliders, Appearance
`Save theme` (`Warm Dusk`), `Backup all` bundle copy SnackBar, chip deletion
disabling `Backup all`, Storage & cleanup `Reset custom themes` confirmation
(`Custom themes cleared.` and tile removed), and Material 3 `About Omnira`
version card (`Build type: Release`, `v0.1.0`) with `Copy version info`
SnackBar — with zero console or uncaught page errors (one harmless aborted
`/rpc` during navigation).

Added Book Detail `Date Fetched` chapter sorting (`ChapterOrder.fetched`)
across Rust SQLite (`ChapterInfo.added_at: Option<f64>`, strictly additive),
FRB codegen, HTTP `wire_models.dart`, and Flutter chapter sort options (reusing
`shelfDateFetched`, sorting positive timestamps chronologically and missing
timestamps last). Verified: `tool/contracts.py verify --require-stamp` and
`diff --base HEAD` (`optionalFieldAdded ChapterInfo.added_at`, 0 errors, 0
warnings), `tool/architecture.py` (0 new violations), `cargo fmt --check`,
strict `clippy -D warnings`, `cargo test --workspace --locked`, `dart format`,
`flutter analyze --no-pub` (0 issues across `app/`), and `test/library/`,
`test/chapters/` and `test/bridge/http_api_test.dart`.

Upgraded `AboutPage` to a Material 3 `Card.filled` version card displaying the
build type (`Release`/`Profile`/`Debug`), version, and a copyable build-info
action (`IconButton.filledTonal`). Affected checks passed:
`tool/architecture.py` (0 new violations), `import_catalog.py --local-only
--check`, `dart format`, `flutter analyze`, and `test/more/` (including new
`about_page_test.dart` 2/2 with 320 dp Arabic RTL 2×).

Added persisted reader scrollbar width (`2..12`, default `2`) and padding
(`0..16`, default `4`) sliders in `ReaderNavigationControls`, wired directly
into `ReaderScrollbar`'s `RawScrollbar` (`thickness`/`crossAxisMargin`).
Affected checks passed: `tool/architecture.py` (0 new violations),
`import_catalog.py --local-only --check`, `dart format` and `flutter analyze`
clean, `test/reader/` and `test/preferences/` (including new
`scrollbar_parity_test.dart` 3/3 with 320 dp Arabic RTL 2×), and unchanged
`reader-fa-ink` golden.

Added saved custom themes (`SavedTheme`, persisted in `savedThemes.v1`, max 24
entries), `Save theme` and `Backup all` multi-theme JSON bundle export/import
in Appearance (`InputChip` apply/delete, atomic bundle validation), and
conditional `Reset custom themes` confirmation under Storage & cleanup → Cache
& maintenance. Affected checks passed: `tool/architecture.py` (0 new
violations), `import_catalog.py --local-only --check`, `dart format` and
`flutter analyze` clean, `test/preferences/` and `test/downloads/` (including
new `saved_themes_parity_test.dart` 3/3 with 320 dp Arabic RTL 2×), and
unchanged `cleanup` goldens.

Added reader letter spacing (`-0.5..+2.0 px`, applied to
`ReaderTypography.prose.letterSpacing` and reset by `resetType`) and reading
speed (`100..600 WPM`, default `225 WPM`) sliders to `ReaderTypeControls` with
`estimateReadingMinutes()` surfaced in `ReaderTime`'s tooltip/semantics.
Affected checks passed: `tool/architecture.py` (0 new violations),
`import_catalog.py --local-only --check` (31 locales, 2590 keys), `dart format`
and `flutter analyze` clean on all 8 Dart files, 249/249 tests in `test/reader/`
and `test/preferences/` (including new `typography_speed_parity_test.dart` 4/4
with 320 dp Arabic RTL 2×), and unchanged `reader-fa-ink` golden.

Verified the 5-feature batch (`6eb44de`, `ca7becd`, `d24d284`, `46d2d58`,
`7b97252`, plus `a031847` and `723b1ea`) end-to-end: `cargo test --workspace
--locked` passed, `flutter analyze --no-pub` passed with 0 issues across
`app/`, `visual_test.dart` passed all 23/23 goldens (including updated
`cleanup-confirm-es.png` and `speech-large-phone.png`), and `flutter test`
passed all affected suites (`listening_player_test.dart` 7/7,
`confirm_exit_test.dart` 3/3, `home_back_test.dart`, `test/preferences/`,
`test/platform/`, `test/shelf/`, `test/downloads/`, `test/more/`). Against an
isolated Windows-backed `omnira-server` (`127.0.0.1:18991`, release web
build, 2 seeded Markdown books), Chrome verified Library overflow menu icons
and local `Refresh`, Book Detail `Share`/`Book Info` and `Chapter Number`
reordering (`1` → `2` → `10`), Appearance `Use True Black (AMOLED)` pure black
dark theme, accent `#6750A4` and `Default` reset, theme JSON export and
invalid-import rejection, Performance `Disable loading animations` and `Medium
(256 px)` thumbnails, Library `Confirm exit` toggle, and Storage `Cache &
maintenance` clearing (`1 cached images · 256 KB` → `0 cached images · 0 KB`)
plus `Reset reader settings` cancel — with zero console or uncaught page
errors.

Added persisted `Confirm exit` (`confirmExit.v1`) under Settings → Library
(`showLibraryPreferences`) using standard Material 3 `SwitchListTile.adaptive`,
keeping `PlatformSettingsPage` free of unrelated switches. When enabled, Back
from the root Library view prompts `"Press Back again to exit."` and exits only
on a second Back press within 2 seconds; nested Library search, selection, and
busy states continue to close first. Also aligned `reader_page.dart:158`
braces, `listening_player_test.dart` (`Reverse Chapter Order` / `Jump to
current chapter` tooltips), and the reviewed `speech-large-phone.png` golden
with `946bc03` (`a031847`).

Added Appearance theme parity controls using standard Material 3 components:
persisted `Use True Black (AMOLED)` (`trueBlackMode.v1`, darkening dark non-ink
surfaces to pure `#000000`), custom accent color `ChoiceChip` presets plus
validated `#RRGGBB` hex dialog (`customPrimaryColor.v1`), and portable theme
JSON export/import (`ReadingPreferences.exportThemeJson` / `importThemeJson`,
validating schema version, palette and color ranges atomically before mutating
state). Both dialogs own and dispose their `TextEditingController` in
`State.dispose()`. Affected checks passed: `tool/architecture.py` (0 new
violations), `import_catalog.py --local-only --check` (31 locales, 2583 keys),
`dart format` and `flutter analyze` clean on all 6 Dart files, all tests in
`test/preferences/` and `test/library/book_detail_parity_test.dart` (including
new `appearance_theme_parity_test.dart` 4/4 with 320 dp Arabic RTL 2×), and
unchanged goldens for `settings-rtl`, `library-tablet-dark` and `book-details`.

Added Material 3 Cache & maintenance controls to `StorageCleanupPage`
(in-memory cover/image cache clear with live count/KB readout and confirmed
`Reset reader settings` via `ReadingPreferences.resetReaderDefaults()`,
preserving theme, language, library layout, performance, and novel info
preferences), replaced remaining progress indicators in `storage_cleanup_page.dart`
and `diagnostics_page.dart` with `LoadingSpinner`/`LoadingBar`, and added
4-locale `storageHub.*` strings. Affected checks passed: `tool/architecture.py`
(0 new violations), `import_catalog.py --local-only --check` (31 locales, 2569
keys), `dart format` and `flutter analyze` clean on all 5 Dart files, 65/65
tests in `test/downloads/`, `test/more/` and
`test/preferences/performance_settings_test.dart` (including new
`storage_maintenance_test.dart` with 320 dp Arabic RTL 2×), plus `health` and
`cleanup` goldens after reviewing and updating `cleanup-confirm-es.png` (dialog
identical; new maintenance row visible behind the bottom scrim).

Upgraded the Library overflow menu (`shelf.dart`) with Material 3 leading icons,
distinct `Update Library` (source check) and `Refresh` (local shelf reload)
actions, and a `Sync & backup` entry decoupled through `LibraryShelf.onSync`,
replaced shelf progress indicators with `LoadingBar`/`LoadingSpinner`, and
refactored `BookTagChips` (`book_header.dart`) to standard Material 3
`ActionChip` widgets. Affected checks passed: `dart format` and
`flutter analyze` clean on all 4 Dart files, `tool/architecture.py` (0 new
violations from this commit; 1 `dart.importCycle` on `chapter_body.dart` comes
from the concurrent uncommitted `reader_font_choice.dart` import of
`design/motion.dart` and 2 `manifest.dependency` notices come from uncommitted
`engine/Cargo.toml`), `shelf_more_menu_test.dart` (3/3 including
`disableLoadingAnimations` and 320 dp Arabic RTL 2×), 82/82 existing tests in
`test/shelf/`, `settings_search_and_book_tags_test.dart` and
`book_detail_parity_test.dart`, plus unchanged goldens for `book-details`,
`library` and `library-tablet-dark`.

Added Book Detail parity controls using standard Material 3 components:
natural numeric chapter sorting (`ChapterOrder.number`), overflow `Share` and
`Book Info` dialog, Appearance → Novel details (`Hide backdrop`,
`Floating read button` vs inline `FilledButton.icon`), and Appearance →
Relative timestamps (`Off`, `Short`, `Long`) wired into Updates and History.
All changes stay strictly disjoint from the concurrent Google Fonts work in
the working tree. Affected checks passed: `tool/architecture.py` (0 new Dart/UI
violations; 2 manifest dependency notices belong to the uncommitted Google
Fonts `engine/Cargo.toml`), `import_catalog.py --local-only --check` (31
locales, 2537 keys including concurrent `readerFont.*` keys), `dart format`
and `flutter analyze` clean on all 8 modified files, and affected Flutter tests
(`book_detail_parity_test.dart`, `book_browser_test.dart`,
`book_localization_test.dart`, `book_refresh_test.dart`,
`settings_search_and_book_tags_test.dart`, `performance_settings_test.dart`,
`activity_test.dart`, `history_page_test.dart`, `updates_download_test.dart`).

Added IReader General Performance controls under Settings → Performance
(`Max performance mode`, `Thumbnail quality` 128/256/384/512 px defaulting to
384 px, `Disable haptic feedback`, and `Disable loading animations`), extracted
shared `LoadingBar`, `LoadingSpinner` and `triggerHaptic` helpers into
`app/lib/design/motion.dart` (preserving an acyclic import graph), replaced
the shelf resume button's per-card blur shadow with a hairline border, and
marked `MissingBookCover` `CustomPaint` as `isComplex: true, willChange: false`.
Affected checks passed: `tool/architecture.py` (0 new violations),
`tool/l10n/import_catalog.py --local-only --check` (31 locales, 2527 keys),
`dart format` (667 files, 0 changed), `flutter analyze` clean on modified files,
and 64/64 affected tests (`performance_settings_test.dart`,
`shelf_tile_test.dart`, `shelf_cover_paint_test.dart`,
`book_viewport_test.dart`, `long_library_perf_test.dart`, `activity_test.dart`,
`history_page_test.dart`, `updates_download_test.dart`, and all other
`visual_test.dart` golden scenes). Only the pre-existing `speech-large-phone.png` golden (untouched since
`5ec8d45` before the speech bar restyle) differed. Physical Android profile
render-probe re-measurement remains open because the host Gradle cache holds a
truncated `arm64_v8a_profile` jar (`invalid END header`).

The combined **Updates + History** major milestone (`f3d084e`, `b87fde4`)
passed all 19/19 integrated verification checks in 608.181 s on unchanged
inputs (`runId: c9ebf9df726c4eaa80a9e8535e45992a`), including Rust, Flutter,
contract audit, architecture, localization, LAN, web build, Windows native, and
the isolated Android probe. On an isolated Windows-backed `omnira-server`
seeded with 3 books, 2 categories and 3 reading visits, CLI `updates list` and
`history list` matched across `server` and `auto` modes. Chrome verified
Updates category filtering, multi-select bulk Mark as read and Clear updates
(preserving History), History `Today` grouping, Resume into the reader, inline
search, `Group by novel` toggle, single-chapter removal and Clear history, and
all 3 books remaining on Library with zero console errors. After stopping the
server, CLI `local` mode confirmed empty Updates and History feeds, 3 books,
5 chapters and preserved reading progress (book 1 ch 2 at 0.6, book 2 ch 1 at
0.5).

History now groups entries into `Today`, `Yesterday`, `Weekly` and `Earlier`,
adds inline search, date-range filters (`All time`, `Today`, `Yesterday`,
`Past 7 days`), persisted `Group by novel`, direct `Resume` and long-press
actions, and single-chapter removal via the additive `remove_history_entry`
operation (plus CLI `history list --search/--group-by-novel/--since/--until`,
`history remove --book [--chapter]`, and `history clear`). Filtering, Unicode
case-insensitive search, and `group_by_novel` run before pagination in Rust
through optional additive `ActivityQuery` fields (`search`, `groupByNovel`,
`since`, `until`), preserving `library_activity` for default views and older
servers. Removal clears only `visited_at`, keeping progress, read state,
bookmarks, and offline text. Root `PopScope` in `app.dart` tracks History search
so Back closes search with navigation visible before returning to Library.
Affected checks passed: `cargo fmt`, strict Clippy (`-D warnings`), engine
`activity` (4/4), server `library_activity_query` (1/1), CLI `catalog`
(14/14), dynamic contract parity (29/29), contract audit
(`verify --require-stamp` and `diff --base HEAD`: 0 errors, 0 warnings, 9
strictly additive changes), catalog l10n check (31 locales, 2513 keys),
`dart format`, `flutter analyze --no-pub`, and 101 affected Flutter tests
(including `history_page_test.dart` with 320 dp Arabic RTL at 2× text scale).
The combined Updates + History major milestone verification matrix (full
automated suite, server-backed web, WebView2, native Windows, and isolated
Android probe) is next.

Updates now support multi-select (`Checkbox` per row, `Shift+Space`, Select All,
Invert, Select Between), bulk download/bookmark/mark read/unread, toolbar
Download All Updates, and Clear Updates via the additive `clear_updates`
operation (CLI `updates clear --yes` / `--dry-run`). Clearing stores a
`omnira.updatesAfter.v1` cutoff in `app_kv` without modifying
`chapters.added_at`, preserving `Date Fetched` sorting, offline text,
bookmarks, and History. The root `PopScope` in `app.dart` stays mounted around
the body so toggling selection preserves `ActivityPage` state and Back clears
selection before returning to Library. Affected checks passed: `cargo fmt`,
strict Clippy (`-D warnings`), engine `activity` (3/3), server
`library_activity_query` (1/1), CLI `updates_list` (1/1), dynamic contract
parity (25/25), contract audit (`verify --require-stamp` and `diff --base
HEAD`: 0 errors, 0 warnings, 4 additive changes), architecture check, catalog
l10n check (31 locales, 2503 keys), `dart format` (662 files, 0 changed),
`flutter analyze --no-pub`, and 85 affected Flutter tests
(`updates_download_test.dart`, `activity_test.dart`, `home_back_test.dart`,
`http_api_test.dart`, `reader/activity_labels_test.dart`). Full automated,
browser, Windows, and isolated Android verification is scheduled for the
combined Updates + History major milestone.

Updates now filter by `All categories`, `Uncategorized` or a named category in
SQLite before `LIMIT`/`OFFSET` pagination through the additive
`library_activity_query` operation (`ActivityScope` and `ActivityQuery`).
Legacy `library_activity` and History behavior remain unchanged, and Flutter
continues calling `library_activity` for unfiltered `All` scopes. The
[contract audit](application-contracts.md) passed with 295 Rust operations,
283 HTTP operations, 282 web adapters, 300 routes, 77 terminal allowlist
entries, 4 strictly additive non-breaking changes, 0 errors and 0 warnings.
Dynamic native-vs-server contract parity passed 24/24 checks including valid
and invalid `library_activity_query` calls. Focused Rust (`activity`), server
(`library_activity_query`), CLI (`updates list`), HTTP adapter, preview, and
Flutter widget tests (including matches beyond page 1, day headers, refresh
preservation, missing-category reset, stale fetch/download cancellation,
History omitting the filter control, and 320 dp Arabic RTL at 2× text scale)
passed. On an isolated Windows-backed `omnira-server` profile seeded with
64 chapters across 3 books and 3 categories, Chrome verified that `"Hidden
Match Ch 1"` in `Fantasy` (beyond unfiltered page 1) appeared immediately
when filtered, `Empty` offered reset to `All categories`, `Uncategorized`
isolated the standalone book, and History hid the filter button. CLI `updates
list` agreed across `server`, `auto`, and post-stop `local` modes.

Schema 27 retains publication status and catalog timestamps through IReader
import, shelf pages, source replacement, undo and [portable backup](../backup.md).
The [contract audit](application-contracts.md) passed 22 checks. All eight
changes were additive. Four compatibility warnings cover request options
that require an updated engine. The original options and v1 defaults remain.
The 304 affected Rust, CLI and server tests, 19 opt-in tests and 64 UI
rechecks passed. Earlier archive tests now exercise pre-upgrade links
without timestamps as well as v15. The book preview explicitly selects
Ongoing and the existing golden still matches.

The first full run exposed five image fixtures with a new link timestamp
and one repair fixture using a positional insert. Explicit missing dates and
named columns restored the intended tests. Both the older image formats
and combined v15 image and history round trip remain covered. A subsequent
server assertion compared a shelf item directly to the smaller save result.
All 80 active server and terminal source tests passed after checking the
extra shelf fields across page, query and window and retaining the original
save response.

On Windows a copy of the three-book schema 26 fixture upgraded in place.
Chrome on the real server showed Unknown until refresh and then Ongoing.
After adding a completed book and restarting in window mode, the shelf
retained the filter, descending sort and badges. All three new orders
matched the CLI. The saved passage and single offline chapter screenshots
matched their pre-upgrade files byte for byte. Both databases passed
integrity and foreign key checks. See [schema 27 timings](benchmarking.md).

Ten focused failures preceded 189 passing Flutter tests. A second 114-case
run passed after reviewing the 48 dp title target in the book golden. The
architecture review found that the existing book and catalog navigation
cycle now includes the shared action exports. With external requests blocked,
Chrome showed all language names, explicit title search and the final row
of 110 chapters. After restarting the Windows server in window mode, the
saved passage in a 420-paragraph chapter matched pixel for pixel. Updates
retained only the requested chapter of five from the existing Test Source.

[Missing-text recovery](production-readiness.md#recovering-missing-chapters) and
scheduled backup changes passed 241 focused Rust, CLI and server tests, 19
opt-in cases, 131 host Flutter tests and 81 Android unit tests. The contract
audit found 11 additions, 294 Rust operations and 282 HTTP operations.
The physical document and media control probes passed. No enabled TTS
service was available. Keep real providers and audible playback open.

The reader now opens a saved translation with its chapter. The original
reply could attach another edition’s translation. Eleven reader and
speech regressions exposed stale replies, duplicate reads and exit races.
The fixes passed 197 focused Flutter checks and 511 affected checks.
Extracting the preferences sheet removed an import cycle. The sheet
shares the existing preference controls. The web picker is now direct
at the already locked version to prevent the original preload.
See [reader checks](production-readiness.md#reader-appearance-and-opening)
and [physical timing](rendering.md#offscreen-shelf-work).

The first combined run exposed two outdated appearance images and an
intermittent Windows HTTPS reset. The original loopback check failed
twice in 24 repeats and a split request failed three times in 12.
A staged close now sends the rejection before discarding a bounded
transport tail. The repeat check requires the entire 403 response
and verifies that a rejected request never creates a library.
Both cases passed 24 repeats each after the fix. Reviewed only the
Persian appearance controls and dark sheet for image replacement in
the live catalog and reader. Android brightness remains app-only.

On the next run four health checks competed for two diagnostic workers.
The same six-test binary failed 11 of 18 parallel repeats and passed 12
serial repeats. Reserving the pool for each health fixture passed 18 of
18 parallel repeats. The limit, busy and timeout checks stay in place.

Schema 26 and portable formats 13–14 retain pending chapter history and
embedded illustrations. The compiled guest, checked restore and EPUB
cases are in [release evidence](production-readiness.md#illustrated-reading).
The contract check passed 19 comparisons and found 286 Rust operations,
274 HTTP operations and six additions. The import summary overlay failed
in Chrome and a widget test. Thirty checks passed in nine seconds after
scoping it to the shelf. The CLI stale-image regression took 1.20 s to
reproduce and 1.96 s to verify across both modes with three transfer tests.
The [Samsung repeats](rendering.md) still miss the chapter opening target.
Next, verify reviewed missing-text recovery, backup delivery, offline
script coverage and long chapter layout on slower devices.

Linked book review now shares the existing guest parser and a single
bounded public page. The loopback test stopped its server before parsing.
With a fixed test response in the isolated server, Chrome cancelled
details, appended a chapter, updated metadata and rejected revoked access.
After a production Windows restart in WebView2 mode, Chrome reopened
the original text and bookmark. The unmodified server also refused an
unsupported guest. No authenticated document or live provider was used.
The stale-menu regression and fix ran with 116 focused Flutter checks.
All 19 opt-in Rust tests passed. The audit found 285 Rust operations.

The Android launcher previously omitted 14 plain Dart cases. Earlier
device counts cover only tests registered with the integration binding.
The revised probe checks the same synthetic loopback flows as Windows.
It presents its own shell-only test window while keeping the keyguard in
force, then closes the matching process. The signed reader is untouched.
The synthetic library also reproduced a failed read-only SQLite open.
Resolving ancestor paths as at startup retains final-link rejection.
The Samsung passed 70 cases after the fix, Windows 69. The Android-only
case exercised actual WebView drawing, opening a review, cancellation and
closure with synthetic content. Only the initial main frame can receive
the local bytes. Six Kotlin tests cover that gate and invalidation.

The [source migrations](universal-sources.md#measured-migration) passed all
12 opt-in Rust tests, including independently compiled SDK actions,
original versus migrated guests, stored icon verification and recovery.
The [UI comparison](rendering.md#paging-and-reader-controls) still shows
slow chapter openings. The bridge audit counted 280 Rust operations with
three additional profile-scoped icon operations on both GUI transports.

On the Windows server, Chrome showed the packaged PNG from a seeded
test cache in the list, sheet and settings. Test Source returned four
works. All five chapters of the selected work downloaded. After both
sources were disabled and the server restarted in WebView2 mode, Chrome
resumed the bookmarked second chapter at the same line. The missing
reactivation control failed a focused Spanish test in 2 s. The fix passed
136 source, HTTP and recovery tests in 17 s, excluding tool startup.
Both switches worked on the live server and disabling removed the icon.
The reader control regressions reproduced in 1 s and 143 reader checks
passed in 37 s. No live provider or movie playback was tested.

The [navigation comparison](rendering.md#android-with-the-navigation-and-reader-bars)
has two valid physical launches per variant and one rejected sample.
Five pager cases and three floating surface cases first failed. The
combined 147-test Flutter run took 29 s. A focused CLI contract regression
took 0.22 s to reproduce and the three checks passed in 1.48 s after the
fix, excluding compilation. All 19 native and RPC comparisons passed.

In `Omnira-sources`, `6a61549` adds optional SDK operations and
`aa71137` verifies package replacement, icon pins and optional gzip.
Both original guests built directly against the SDK before factory use.
Raw and optimized modules passed the existing controlled host tests.

The [screen inventory](ireader-screen-coverage.md) matches all 94 entries
in the supplied order, including two duplicate pairs. The reordered plan
retains all 33 phases. The [factory comparison](universal-sources.md)
records the current SDK, the two packaged module sizes and the separate
icon. It keeps existing source IDs and adds no source.

Four shelf confirmation cases and two undo cases initially failed. All
136 targeted checks passed after guarding observed revision, owner, route,
selection and privacy session. The [two-client
replay](production-readiness.md#concurrent-category-review) exposed a
change the editor could not observe. The write transaction now compares
the reviewed books, labels and memberships before applying a change.

The first reading-history comparison failed six of seven CLI cases after
chapter reordering, and it accepted the wrong checkpoint. Six Rust merge
regressions now pass, including exact replay after undo. Four translation
engine tests and a two-client HTTP test reproduced saved edits at risk.
All 159 focused Rust, server and CLI checks passed after the fixes. A
separate concurrent restore and reading run passed in 3.17 s. The CLI
replay passed all seven history comparisons, both checkpoint decisions and
four translation recovery cases. See the [transfer and replacement evidence](production-readiness.md#reading-history-and-translation-approvals).

Before the privacy fixes nine widget tests failed. Among them were two
pending link launches after a cover, a stale diagnostic copy and a saved
font request before unlock. All 208 focused Flutter tests passed after
the changes. The three architecture reports agreed with Python, with
81 inherited findings and no new ones. The contract check reported
274 operations and a current stamp.

The first combined import and startup run flagged one redundant foundation
import after moving the bundled license registrations. The remaining 18
checks passed, including the Android and Windows probes. The unused
import was removed before the repeat. That run passed the other 18 checks
and failed on Android without identifying the stage. A standalone rerun
completed all 54 cases despite an activity wait timeout. Synthetic tests
exposed an overly permissive success marker and raw log output. The
[probe check](smart-tests.md#diagnosing-the-isolated-android-check)
now requires the exact current result and reports only a stage or case
number on failure. The original failure remains unattributed.

The interrupted, signed startup probe first reported `startup_verify`.
The narrower stage identified an older schema. The probe now verifies a
private copy before upgrading the synthetic schema 23 fixture. The device
reopened all 72 chapters, then ran five paired launches. The median time
to a usable shelf was 2.39 seconds cold and 0.77 seconds warm. Three more
physical rendering runs missed the 100 ms chapter target. A 101.5 dp
selection jump on short lines failed three alignments before the layout
fix. All 111 focused checks then passed. The Windows-backed reader kept
identical pixels at 67.42% through selection and reload.

EPUB import now walks visible headings and body text under the same depth
limit. Six initial failures and a separate CLI regression exposed a second
metadata limit after the engine tests passed. All 75 catalog, transfer,
collection, EPUB, plain text and PDF tests passed together. In Chrome,
external requests blocked, imported Persian text first rendered as boxes.
After adding the bundled Naskh fallback it displayed correctly. Switching
the app to Persian then moved a Latin sentence's final period to the
beginning. Six direction tests caught the issue in scrolling and paged
reading. All 163 focused Flutter checks passed, including the seven
reviewed RTL images, chapter selection and HTTP. See [F1 evidence](production-readiness.md#reading-and-exporting-imported-text).

The first combined chapter and window run exposed one missing pair of braces and a failing CLI integrations target. The target passed all 19 cases on its own and in 14 further workspace runs. The runner did not capture an individual assertion. Keep an eye on these tests under concurrent load. Both native probes and the full Flutter suite passed on that first run.

The first two-tab check resumed a stale chapter from book details. Five new tests reproduced stale or unsafe resume behavior. A fresh single-book lookup now checks the active route and privacy session. All 208 focused Flutter tests passed. In Chrome, Resume in the original tab and the shelf shortcut each reproduced the passage saved by a second tab. The [Windows restart and separate native launch probe](production-readiness.md#phase-22-inventory) covered different parts of the workflow. The [rendering comparison](rendering.md#chrome-profile-comparison-after-replacing-inactive-editors) uses synthetic chapters and a separate profile build.

The Phase 16 Python and Rust commands agreed on all three architecture reports against both `f581e24` and `c4bca11`. The latter comparison isolated one reviewed dependency on the existing download message translator and no blocking changes. All 35 architecture tests, 17 contract tests and 44 focused verification tests passed, followed by 11 CLI checkout cases and two unit checks. The independent contract check, coverage and diff remained current.

The earlier server assertion and storage lint failures both returned Cargo exit 101. Their captured summaries now select the relevant package or checked-in test without forwarding the build output. Running the new checkout tests before adding their CLI command reproduced the failure through the actual runner. It selected `cargo test --locked -p omnira_cli --test checkout`. The same target passed after implementation.

The first combined schema 24 run passed 17 of 19 checks, including Windows and Android native tests. The two failures were 18 disallowed test unwraps and a server test expecting the older prepared chapter response. Clippy, nine storage tests and the exact server regression passed after adding diagnostic expectations and comparing the embedded position with `reader_position`. Six opt-in Rust tests passed separately.

The Spanish health sheet overflowed at 320 × 420 with 200% type. Scrolling the heading and findings together keeps the actions reachable. Back or Escape during an unfinished review could show a cleanup prompt, remove a second route, or repeat a dismissed scan. A delayed position save could also interfere with a newer route. All 168 focused Flutter tests passed after guarding those completions. A second 96-test run covered the storage and health controls and playground, including four reviewed images. The partial preview counted 24 offline chapters when only eight had content. It now reports eight before and after navigation. In Chrome at 320 × 420 the narrow report allowed repair and a rescan found two healthy downloads and one missing copy. Escape cancelled the next cleanup without a write.

The schema 24 [contract audit](application-contracts.md) reported 34 additions without a warning or error. All 16 native and in-process server comparisons passed. A fast 25% to 75% to 25% sequence exposed repeated position inputs in 97 of 100 trials with the original millisecond clock. The revised SQLite write used distinct timestamps in all 100 trials. The Windows-backed browser then rejected an outdated decision twice and saved only the position chosen after a new review. The previous database opened with its reading position and both local chapters intact.

The signed Samsung debug probe accepted the earlier completed profile after a normal database upgrade. A repeat at schema 24 checked filtered and unfiltered single-page listings, scheduled restart, all 96 offline chapters, resume and cancellation. Chrome exposed one extra request after a nonempty last page. Both single-source and global paging tests reproduced the error. All 124 focused source, migration, shortcut and HTTP checks then passed. In Chrome each of the four listing and search paths stopped after two pages. Repair and a stale cleanup review preserved all protected text and marks. The CLI confirmed both saved positions and the remaining three offline chapters after a WebView2 restart.

The benchmark process test reproduced a missing explanation when the schema and build profile both changed. All six process tests now pass, including the dry-run comparison and malformed input. Nine navigation tests failed on the earlier shell. After integrating the reader and visual changes, 197 focused Flutter checks passed, including three newly reviewed images and the existing baselines. See the [product record](production-readiness.md#phase-22-inventory) for browser results and open hardware checks.

On Phase 14, the Windows x86-64 release CLI compared the version 2 baseline against 10,000 synthetic books and 100,000 chapters with 15 warm samples per operation. All 17 cases passed the two-part threshold. The warm medians were 10.875 ms for a child process, 0.182 ms to open the engine, 19.488 ms to order the shelf and hydrate its first page, 16.940 ms for local search and 18.333 ms for HTTP search. These are development host timings. They exclude Flutter rendering.

On the recovered tree, the first integrated rerun passed 18 of 19 checks. Cargo exited 101 without a test name. The same workspace command with captured output passed 837 tests. The six opt-in cases also passed separately, including the two existing external guests, repository installation, the DNS-dependent retry, concurrent restore and refresh measurement. Android passed 60 JVM tests. Windows passed its muted speech, channel and vault checks.

On a new two-chapter Markdown import, Chrome at 420 by 840 showed identical screenshots before reload, after reload and after closing and reopening. The CLI reported chapter one at 29.487% through the headless server and again after restarting in WebView2 mode. The server settings explained transfer limits and opened the queue without Android controls.

The Phase 14 test fixture now checks that the real verification plan calls the contract audit with a required stamp, including on repeated runs. The independent audit and 10 native versus server checks passed. The diff reported nine additions with no warnings or errors. The host tooling suite ran 243 tests with one skip. Three settings tests timed out while waiting for an Android capability reply. A test host that explicitly reports unavailable scheduling fixed those failures. All 59 focused settings, policy and HTTP checks passed.

The Spanish Chrome reader on the Windows server saved chapter 1 at 56.064%. The viewport screenshots after scrolling, reloading and closing and reopening were identical. The platform page explained network and notification limits and the queue opened from its action. The backup page offered manual operations and produced a 6,102-byte synthetic archive. After restarting in WebView2 mode, RPC and CLI checks agreed on the same saved position, an independent book at chapter 2 and 50%, four offline fixture chapters, one saved translation and three categories. Preview recognized all four duplicates. Six controlled browser pages were accepted. Missing authorization, a replay, a different URL and reuse after the mismatched URL were refused.

A fresh two-launch debug run on the active Samsung verified scheduled recovery. The host authenticated a partial checkpoint and stopped only the signed probe. The next process reopened a partially complete selection, finished all 96 active chapters without manual dispatch and checked their text offline. The paused chapter stayed unavailable until explicit resume, then became readable. The cancelled chapter stayed unavailable. The test used the existing compiled WASM guest and private local pages. It does not cover live HTTP, network changes, notification denial, automatic startup without reopening, or progress during deep idle.

A release [paired benchmark](performance-baselines.md#windows-database-admission-contract-milestone) replicated slow EPUB import and queue writes. Windows database admission now requests file attributes and checks every handle without granting access to the contents. Both paired post-fix comparisons passed all 17 thresholds. The original CLI accepted only 15 of 17 cases after the earlier safety changes. Pooled admission still costs around 0.45 ms on this host.

The [signed download exercise](android-workers.md) transferred the project's compiled guest, reached a two-chapter checkpoint on the Samsung and recovered all 96 active chapters offline after host interruption. Windows ADB truncated a binary fixture at byte 818 and translated the reply line ending in two earlier attempts. The launcher now verifies decoded length, digest and one-use reply bytes. An earlier attempt at explicit resume did not complete in the measurement window. Android reported deep idle during investigation. The standard exercise checks device idle state before launching and gives resume its own timer. During deep idle the preflight returned its deferred status before creating a job. No production library or device settings were changed. Android scheduler policy checks also cover replacing a stale stricter prerequisite while preserving matching retries.

The phase 14 source audit found 266 public Rust operations, 269 server routes, 254 HTTP bindings, 62 terminal routes and 179 reachable models with a current generator stamp. Static counts describe explicit source references. Native and in-process server cases separately verify results, failures and profile isolation. The CLI verify, diff and coverage commands produced version 1 reports without using the selected application profile.

A two-client sync test caught a reading edit during upload. The old implementation could send a deleted book in a later batch or publish an out-of-date manifest. Rechecking the affected metadata before dispatch and completion passed 22 Rust cases and the CLI conflict test, including the 10,000-book bound. Prior sends cannot be withdrawn. A separate [translation recovery rehearsal](stability.md) on Windows debug used 64 jobs, 60 dropped synthetic replies and four owned server stops. All 192 concurrent CLI read and progress pairs and six integrity checks passed. These were local service tests with one active translation job at a time.

Reader reload, retry, a failed or superseded chapter switch and an initial result arriving during close now have behavioral coverage. The regressions included resetting a saved 63% position to zero. Twenty shelf and reader cases passed. The focused platform, speech, backup and HTTP run had 97 passes and one skip. Windows native speech queue, settings, muted WinRT transport, channel and vault tests passed. Android JVM checks passed 60 cases. The Samsung silent Media3 session handled play, pause, paragraph navigation and stop. No enabled speech provider was visible to the isolated test. Actual speech and physical controls remain open.

Phase 13 passed all 18 checks on unchanged inputs in 414.033 seconds, including the Samsung probe, native Windows, the web build, Flutter, HTTP, Rust and the independent tooling checks. The first run exposed stale download expectations and a platform capability message regression. After correcting both, 121 focused tests passed before the full rerun. The physical run exercised the integration probe only.

The CLI read eight redacted reports through the Windows-backed server and rejected five submissions without consent. Both previews ran without producing output. The test commands explicitly authorized synthetic requests to the loopback test service. The translation survived a WebView2 server restart alongside all three categories and chapter progress. The simulated Piper response produced a validated 3,244-byte WAV. Both temporary provider selections were restored. In the Spanish Chrome app the source result now opened the existing book, with one chapter read and all four offline. This exercise used a controlled source and provider responses. It provides no live account, audible playback or remote provider evidence.

The complete 18-step run passed on unchanged combined inputs in 331.849 seconds, with native Windows, the isolated Samsung test package, Flutter and HTTP tests, Rust, a compiled WASM source, the web build, LAN checks, analysis, architecture and localization. The first run exposed a test that still expected a missing Spanish message. Separate tests now require the translation and check English fallback with a partial catalog. Keep competing builds out of this run. An earlier 681.308-second run had a different source tree and a concurrent cold build, so the times do not establish a speedup.

On the Windows-backed server, CLI preview recognized all four synthetic books. Both the CLI and the Spanish browser rejected confirmation after a category changed. A new review and restore matched the preview. The CLI inspected the browser-created archive. After a restart the WebView2 server preserved all three categories, chapter two at 50% and four available chapters of the linked fixture. Of 76 chapters across all books, the health check scanned 74 and reported two missing offline. Real archives, sustained phone use and live service accounts remain unverified.

Phase 12 added checked restore and one-time cover exclusion, safe creation of named recovery copies and bounded EPUB encoding. A four-process stress test caught two failed concurrent restores in 120 runs before the publication fix. All 120 passed afterwards. A separate Windows race during replacement of a SQLite shared-memory file caused a concurrent profile test to fail. The new targeted Windows check passed 25 times with full revalidation and hard-link rejection. All 210 engine library tests then passed four consecutive runs, along with strict workspace linting. The transfer and catalog paths use synthetic local and loopback libraries.

The [reader comparison](rendering.md#bounded-paragraph-layout) records faster warm opens and a slower first frame in Chrome. The first [production-entry startup probe](android-startup.md) failed during setup and supplied no timing data. The signed, separate profile build and host checks passed after adding fixed stage errors and an explicit, guarded setup resume path. The authorized startup installation is now sealed. Keep the paired artifact. Use `-ReuseInstalled` or `-UpgradeProbe` on the visible device. Never clear a reader package.

The [component playground](playground.md) uses 29 entries with one independent launcher. All 61 playground tests passed, including 16 reviewed Windows images. Initial review caught an untranslated online status, a clipped rail hit area and a frozen loading indicator. The real Spanish rail also truncated Updates. Each has a regression test. Chrome exercised Persian E-Ink reading, large text, catalog search, a Spanish paused download fixture, then source pinning and book navigation against the isolated Windows-backed server. The WebView2 server returned the same four books and 73 available chapters.

See the [server comparison](performance-baselines.md#server-readiness) and [transfer checks](web-transfer.md). The idle connection loop now waits for socket readiness. The static server negotiated gzip on approved public files and validated the original representation. Three listener tests passed in 40 consecutive isolated runs. The separate mutual TLS and compiled WASM verification tests also passed.

The application build passed the browser, device and service identity checks on Windows. The reserved server accepted the matching workspace and refused mismatched identity and port checks. Its readiness probe rejected the stopped server. The real browser check distinguished the open and closed browser. The service check distinguished two fixture presets. The reserved workspace was released after the probes. The physical Samsung remains the Android target. The test runner can now report elapsed times to stderr with `-Json -ShowProgress`. Seven focused tests failed before that change and passed after it.

On the Windows-backed release web build, Spanish storage showed four books and 73 available chapters. Previewing removal of one read download and then cancelling preserved all 73 after restart in WebView2. The CLI on that server counted the same four books. Chrome also showed the translated help, About and platform preferences with their current limitations. The [v2 performance comparison](performance-baselines.md) covers 17 CLI cases with 15 warm samples each. The two small HTTP calls suggest a server scheduling delay worth measuring separately.

A4 and A7 include [warm readiness checks](warm-tools.md), [sanitized replay](reproductions.md), [isolated snapshots](fixture-snapshots.md), [14 scenarios](scenarios.md) including the controlled WASM case, [CLI metrics](dev-metrics.md) and [version 2 HTTP benchmarks](benchmarking.md). The executable ran all 14 cases with the compiled module, replayed the reader-settings case with matching revision and three assertions, restored two independent 100-book copies, read three metric groups and measured four HTTP operations. The snapshot tests also restored 10,000 books with 100,000 chapters. The standalone scenarios and external fixture are distinct. A controlled service response provides no live-provider evidence.

The localized storage, platform, About, FAQ and tutorial workflows have eight new widget cases. All eight failed against the inherited labels. All 29 related tests passed after integration, including Arabic and Persian narrow and large-text checks. The platform controls still store several policy choices with no corresponding OS worker. The localized preference notice identifies those limits.

A2, A3, A5 and A6 now include a [pinned integration queue](integration-queue.md), [verification receipts](smart-tests.md#verification-receipts) and [developer metrics](dev-metrics.md). Preserve explicit ownership and the verification gates below. Focused tooling tests cover overlapping and dependent tasks, real detached Git candidates, attribution of failures, staleness during checks, bounded receipts and deterministic reuse. A real four-run synthetic checkout executed all work initially, reused four eligible checks once, ran them again, and refused reuse after a source edit.

[Local diagnostics](diagnostics.md) now link terminal and server operations, capture bounded engine and worker observations, export redacted aggregates, and display saved storage and queue counts in Flutter. Rust passed 643 tests with two ignored by default. The separate mutual TLS and compiled WASM verification runs passed. Formatting, strict Clippy, analyzer, architecture and catalog checks passed. Flutter passed 578 tests, including HTTP. Windows native passed 64 with two skips. The isolated physical Samsung API 34 probe passed all 51 cases with a matching completion marker after the Android launch timer timed out at 11.717 seconds. This measured the debug probe and provides no production startup verdict.

On Windows, Chrome showed the Spanish storage and queue counts and passed the interactive integrity check. CLI queries on that server and a separate WebView2 window server returned one correlated search across five layers and matching aggregate counts. Both exports excluded operation IDs and fixture text and refused an existing destination. Recording was cleared. The [90-sample comparison](diagnostics.md#measurement-example) covers this local count request only. Screen rendering, native gesture correlation and real device power measurements still need separate evidence.

A1 added [resource-aware verification](smart-tests.md#parallel-checks). Eight scheduling tests, 26 planner tests, five wrapper tests and the combined tooling plan passed. The same six diagnostics checks on matching app and engine inputs took 48.506 and 47.606 seconds serially and 28.590 and 39.788 seconds with two jobs. The small warm comparison applies only to that Windows workload. Every milestone check runs afresh. The user selected a connected Samsung Android device for upcoming probe runs. The dedicated emulator is stopped. Continue with A2–A7, finish the active diagnostic milestone and retain the numbered roadmap.

## Recent verified commits

| Commit | Result | Evidence |
| --- | --- | --- |
| `b87fde4` | Combined Updates + History milestone (`f3d084e`, `b87fde4`): Updates selection, bulk actions and clear feed; History grouping, search, date filters, resume and entry removal. | All 19 checks passed in 608.181 s on unchanged inputs, including the Samsung and Windows probes. Chrome, Windows-backed server and CLI (`server`/`auto`/`local`) verified end-to-end persistence and preserved progress. |
| `2d07639` | Filter Updates by category before pagination across engine, CLI and UI. | All 19 checks passed in 475.058 s on unchanged inputs, including the Samsung and Windows probes. Chrome and CLI verified pre-pagination filtering across server, auto and local modes. |
| `54cb627` | Publication, shelf sorting and badges, schema 27 and portable v15 backup. | All 19 checks passed in 405.349 s on unchanged inputs, including the Samsung and Windows probes. |
| `aa5866c` | Resume at the saved passage, offline language names, book actions and individual Updates downloads. | All 19 checks passed in 725.889 s on unchanged inputs. A CLI integration failure in the first run did not recur in five focused repeats or the combined rerun. Cause unconfirmed. |
| `aea79aa` | Reviewed IReader text recovery and Android backup delivery. | All 19 checks passed in 467.336 s on unchanged inputs, including the Samsung and Windows probes. |
| `a157a83` | Reader opening, appearance, speech and diagnostic test isolation. | All 19 checks passed in 445.584 s on unchanged inputs. Samsung passed 73 cases and Windows 71. |
| `4288ec7` | Illustrated reading, EPUB round trips, portable backups and pending chapter history. | All 19 checks passed in 455.649 s on unchanged inputs. Samsung passed 72 cases and Windows 70. |
| `07f6422` | Reviewed linked updates, read-only snapshot parser and restored Android test coverage. | All 19 checks passed in 553.600 s on unchanged inputs. Samsung passed 70 cases and Windows 69. |
| `4dcc2c9` | Compatible guest extensions, checked source icons, paused-source recovery and fewer reader control rebuilds. | All 19 checks passed in 469.579 s on unchanged inputs, including the Samsung probe. |
| `c620da8` | Checked category writes, settings navigation, profile controls and the SDK-first migration plan. | All 19 checks passed in 447.957 s on unchanged inputs, including the Samsung probe. |
| `d5d65f2` | History and translation conflicts, privacy gates, selection checks, startup controls and the reordered reference plan. | All 19 checks passed in 490.312 s on unchanged inputs. |
| `6f9f466` | Phases 24, 26 and 27. Bounded EPUB headings, offline Persian and Arabic rendering, reader direction, signed startup recovery and safe Android failure hints. | All 19 checks passed in 497.376 s on unchanged inputs. Five physical startup pairs and three rendering runs still missed targets. Chrome, WebView2 and the CLI exercised the isolated import profile. |
| `cba1b35` | Phases 18, 23, 24 and 26. Chapter identity, manual window launches, fresh resume and read-only paragraph rendering. | All 19 checks passed in 361.738 s on unchanged inputs. Also verified 208 focused Flutter tests, the isolated native launch probe, two Chrome tabs and a WebView2 restart. The 14 profile sessions measured 28 warm chapter visits per build. Physical foreground timing remains open. |
| `b21ef92` | Phase 16 architecture checks, CLI reports and safe Cargo failure reproduction. | All 19 checks passed in 403.080 s on unchanged inputs. Both base comparisons agreed between Python and Rust. Cargo failure output selected the checked-in checkout test without exposing private paths or raw output. |
| `f581e24` | Phase 15 checked positions, source filters and pagination, repair and reviewed storage cleanup. Phase 18 coverage for the affected controls. | All 19 checks passed in 475.621 s on unchanged inputs. Six opt-in Rust tests, 168 focused Flutter tests and a separate 96 control and playground checks passed. Chrome, WebView2, the CLI and the isolated Samsung probe exercised schema 24. |
| `c4bca11` | Phase 15 benchmark compatibility reporting, home shortcuts, accessible controls, typography presets and browser screen wake. | All 19 checks passed in 405.375 s on unchanged inputs. Six benchmark process tests and 197 focused Flutter checks passed. Chrome and WebView2 used an isolated Windows server profile. |
| `01ed699` | Phase 14 application contracts, Android scheduled recovery, guarded reading positions and sync conflicts. | All 19 checks passed in 401.620 s on unchanged inputs. A separate physical restart probe recovered 96 offline chapters. Windows server and WebView2 agreed on saved progress. |
| `a9a7119` | Phase 13 operator commands, saved-book identity and speech privacy. | 18 integrated checks in 414.033 s. Controlled CLI, Chrome and WebView2 checks above. |
| `5b919e9` | Execute two existing compiled modules against controlled responses. | Both compiled guests passed with an isolated transport. No remote site, account or live challenge was exercised. |
| `e019713` | Recheck opened SQLite databases and guard recovery under storage limits. | Hard-link regression failed before the change. Disk-full migration rollback and retry passed. Ten integrity checks across 120 restores, 60 imports and 240 progress edits passed on synthetic copies. |
| `67ca27b` | Report a safe Flutter replay as soon as the suite fails while remaining checks continue. | The integration failure exposed a 264 s reporting delay. Twelve targeted checks and the integrated gate passed. |
| 5da9e46 | Checked restore and safe transfer, recovery, navigation, localized workflows and reader access | All 18 verification steps, separate source challenge, live Chrome restore under edits, CLI recheck and WebView2 server after restart passed on isolated data. Native Android passed via the physical Samsung probe. |
| 6f97d0d | Isolated Android startup and reading harness | Host guards, widget tests and profile APK identity checks passed. The first run stopped during setup on the locked Samsung. See `6f9f466` for the successful guarded recovery and first measurements. |
| 1bbe6e1 | Shared catalog, installed-source CLI, queue ownership and library updates, typed source failures and browser voice checks | All 18 gates passed against unchanged inputs in 681 s including Windows native and the Samsung probe. The separate source CLI, mutual TLS and controlled verification cases passed. In Chrome and the server CLI, two overlapping compiled-fixture pages yielded four chapters. Updates added one then zero, preserved a read and reported the unavailable second link (exit 3). The delegated queue drained after explicit resume. All four chapters survived the WebView2 restart. A simulated browser voice list allowed one local submission and zero remote submissions when the voice disappeared. |
| 8535419 | Isolate mocked Flutter launchers and report safe test-file rerun commands | The real failing visual suite returned an allowlisted relative path in 7.5 s. A private full Flutter replay took 109 s. The separate tool suite ran 179 cases with one skip in 44.4 s during native verification. See [smart tests](smart-tests.md#reproducing-a-failed-flutter-suite). |
| 76b3f86 | Samsung, Windows and browser profile rendering | All 18 integrated checks passed in 348.164 s with stable inputs. Two matched Android runs missed the 100 ms warm chapter target. [Results and conditions](rendering.md#first-physical-android-measurements). |
| f93094e | Workflow inventory and release risks | Compared 33 workflows and 19 reference captures, including the actual Android worker selection. Review is static. B2, D3, N2, S4 and T4 have priority retests. |
| f556193 | Parallel CLI and product readiness | Phase IDs 0–32 and all acceptance text matched the prior roadmap. The active handoff and release matrix distinguish code review from live evidence. |
| 5ec8d45 | Playground, shared navigation, server readiness and compression | All 18 verification steps passed on stable inputs in 321.038 s including the Samsung probe, Windows, Flutter, Rust and rebuilt web client. Chrome and WebView2 checks above. The five-file shell transferred 1,510,702 of 5,289,742 bytes with gzip. The 17 benchmark comparisons passed on two release runs. |
| dfa0223 | Warm resources, private reproduction, fixture snapshots, HTTP benchmarks and localized application workflows | All 18 fresh checks passed in 306.451 s using two jobs. The tested inputs were unchanged. Physical Samsung took 112.425 s and Windows took 22.550 s. Per-step times totalled 469.549 s with overlap. Cache state and build cost changed from the earlier run, so the wall time difference does not isolate a scheduler effect. |
| ecc2853 | Faster clean Git discovery | Five tooling checks passed. Synthetic planning and validation fell from 28 to 16 Git launches with complete independent before and after checks. |
| 3764a2a | Pinned queue, receipts and metrics | All 18 milestone checks passed in 609.275 s with two jobs on Windows. The source and environment fingerprints stayed unchanged. The physical Samsung step took 321.887 s including the first ARM64 build in this Cargo target. |
| cf05167 | Traces and storage snapshots | Full Rust and Flutter checks, interactive Spanish Chrome flow, Windows native, WebView2 server, 51 physical Android probe cases and recording overhead checked. |
| a8d709f | Parallel verification | Eight scheduler tests and an integrated tooling plan passed. The two-run warm sample averaged 34.189 s with two jobs and 48.056 s serially. |
| 1e8ce4b | Production acceptance plan | All 33 phases, the additional priorities, acceptance evidence and 30 local links checked. No platform has received release approval. |
| b19c293 | Ordered acceleration work | Preserved phases 0–21 and recorded the seven immediate priorities, task specialties, verification levels and follow-on work. |
| 80f9b72 | Localized reader and configurable EPUB exports | Chrome, CLI and WebView2 exports matched. The reimport retained both chapters. Rust, Flutter, Windows and Android results are recorded above. |

## Prior integration notes

Existing smart selection, test profiles, workspaces, synthetic services, web build reuse and benchmark baselines are available now. Earlier timings below describe individual runs and do not establish parallel speedup. Drafts remain unverified until combined. The next batches retain coverage of source updates, scenarios, playground, integrations, contracts and releases.

**Batch 3, phases 6–8.** The [CLI foundation](cli-reference.md), [fixtures](fixtures.md), [workspace helper](workspaces.md), [local simulations](services.md), [library commands](library-cli.md) and [file operations](transfer-cli.md) are integrated. The first eight headless scenarios and 13 benchmark cases are available early for later phases. Source-backed `library update` depends on the source permission checks in phase 11. Keep one owner for shared contracts, schemas and generation.

The follow-up localized the book and reader workflows and connected the EPUB options to the shared exporter. Chrome and the CLI produced identical 2,100-byte EPUBs with numbering and extra spacing. All six XML documents parsed, the two chapters reimported, and a separate WebView2 server export matched. The default Rust suite passed 622 tests, the DNS and mutual TLS cases passed separately, and Flutter analysis plus 575 tests passed. Windows had 64 passes and two skips. The isolated API 34 probe passed 51 cases. New Spanish and Arabic tests cover localized choices, text scaling and right-to-left layout. Other inherited text outside these workflows still needs review.

The library and file milestone added a shared compact refresh query, atomic insertion counts, bounded text and chapter pages, category rule previews and guarded private-file transfer. CLI operations check both application vault formats on Windows. The terminal has no interactive unlock. All 620 default Rust tests passed. The separate verification challenge, mutual TLS and offline comparative benchmark passed. Formatting, strict Clippy, architecture and localization checks passed. Flutter analysis and 571 tests passed, with 63 Windows native passes, two platform skips and 50 isolated Android API 34 probe cases. On the Windows server the CLI imported a two-chapter document, filed it, saved its position, exported an EPUB and previewed a backup. Chrome opened the second chapter and the CLI read a bookmark set in Chrome. The Spanish reader still showed inherited English controls.

The integrated `verify -Feature downloads -CompareFull` rerun passed all 11 feature and 18 milestone checks including Flutter, HTTP, web, native Windows and the isolated API 34 probe. No missed failures were reported. The plans took 248.538 s and 351.955 s with shared setup and other builds running. A separate CLI-only plan ran 7 steps in 38.957 s without Flutter. An earlier Windows run during concurrent edits failed and passed on retry. The earlier 142 affected Flutter tests took 119.22 s serially and 83.09 s with three workers. Warmup and other compiler loads differed, so these numbers are indicative.

Workspace verification completed a disposable create, status, verify preview, verification and guarded cleanup with an independent loopback port. All five planned tooling, architecture and localization steps passed. The Python tool suite ran 71 tests with one skip. Reservations are cooperative. Cleanup preserves uncommitted changes and refuses nonempty runtime folders.

The Windows Rust workspace ran 580 passing tests plus one DNS-dependent case verified separately. Mutual TLS passed. Tests exercised the guarded process registration, a conflicting hard link, stale registration, independent profile generations, real console interruption, deadline, rollback, retry and active SQLite ownership. The installed binary ran outside the checkout. The real loopback server and CLI agreed on the isolated three-book, 73-chapter library using auto, server and local modes. Chrome displayed the Spanish library with one category selected and then all three titles.

See the [performance report](performance-baselines.md) for the comparable 15-sample release runs and the noisy earlier run. The ordinary CI and packaging workflows still require real hosted runners for Linux and macOS verification. The remaining phases follow the [execution plan](productivity-roadmap.md). Treat drafts as pending until their evidence is recorded.

## Verified starting point

| Commit | Result | Evidence |
| --- | --- | --- |
| 5e723aa | Shared library pages, counted refresh and file commands | The [API measurement](performance-baselines.md) repeats across 500 synthetic books. The live server and WebView2 session preserved a Chrome bookmark. CLI, Flutter, Windows, emulator, TLS and WASM evidence above. |
| 3450501 | CLI delivery and automation | Installed and extracted Windows executables ran outside the checkout. The Python and PowerShell examples, JSON probes, executable feature checks, packaging and local workflow lint passed. Hosted platforms remain unverified. |
| 2cab29a | Independent CLI, ownership, fixtures, scenarios and performance | Windows verification above. The release executable ran outside the checkout. The WebView2 app, Chrome and all three CLI modes agreed on the isolated library. Two 15-sample release runs passed the comparison thresholds. |
| f43467e | Coordinated workspaces | Creation, status, overlap, isolated verification and confirmation-aware cleanup exercised locally. 70 Python tests passed and one skipped in this batch. |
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

### Batch 4 · coding only, based on fa785f9

Draft work from this batch covers OPDS, source upload dates, automatic chapter downloads, Library display settings, reader margins and listening controls. See PARITY.md. Native and HTTP bindings and locale bundles generated. Tests, analysis, platform runs and milestone commit deferred to the end of coding by request. The Android profile cache repair remains pending.

### Batch 5 · coding only, same working tree

Earlier drafts were recorded in `ed799a9`, `81a5086` and `49055cb`. These commits have no combined verification evidence here. See [parity](../../PARITY.md) for reader, listening, library, appearance, sync, community and maintenance changes. Schema 40 remembers provider models and 41 binds saved translations to their jobs. Portable v16 fields are optional. Bindings and locale bundles regenerated. No live posting, deployment, purchases or new sources. Check the combined tree at the end of coding, including Storage → Diagnostics, older-device performance and native playback.
