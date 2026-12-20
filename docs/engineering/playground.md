# NextReader Playground

Open one component without setting up a library, server or device profile. Use
the search box to find its English ID or translated name. On a narrow window
the catalog opens from the menu. Use Tab and Shift+Tab to move between controls,
Enter or Space to activate buttons, arrow keys for sliders and Escape to
dismiss a menu or sheet. The preview uses its own navigator.

## Launch

Run from the repository root with the usual [SDK setup](../../README.md).

```powershell
./tool/dev.ps1 playground
./tool/dev.ps1 playground -Device chrome -Story reader
python -B tool/dev.py playground --story downloads
```

For direct Flutter development with the existing package configuration, run
from `app/`. Use the separate entry point and hot reload (`r`) after an edit.

```text
flutter run -d chrome --no-pub -t playground/main.dart
flutter run -d chrome --no-pub -t playground/main.dart --dart-define=NEXTREADER_STORY=book-details
```

An explicit `NEXTREADER_STORY` takes precedence over the browser URL. Without
the define, paste one of these query strings after the preview's root path,
before any URL fragment. The preview controls provide selectable text for
the current query, including the selected viewport. Only catalog options
appear there. Text field edits, glossary values and other temporary data stay
out of the link.

```text
?story=reader&lang=fa&theme=ink&width=320&height=680&scale=1.75&long=true
?story=chapter-row&lang=ar&dir=rtl&width=800&height=1024
?story=downloads&lang=es&theme=dark&state=partial
?story=states&state=error
```

| Option | Accepted values |
| --- | --- |
| `story` | One ID below. The default is `library`. |
| `theme` | `light`, `dark`, `ink` |
| `lang` | Any supported AppStrings tag, including `en`, `es`, `fa` and `ar` |
| `dir` | `ltr` or `rtl`. Omit to follow the selected language. |
| `width`, `height` | 320 through 1440 logical pixels. Rotate exchanges the two. |
| `scale` | 1 through 2 |
| `long` | `true` for longer sample titles and reader text |
| `state` | `loading`, `empty`, `error`, `offline`, `partial`, `success` for `states` and `downloads` |

The phone, tablet and desktop presets keep their requested layout sizes when
the window is smaller. The outer catalog scales the visible frame down to fit.
Check physical touch sizes at actual scale. The screenshot tests render
without this outer frame.

## What to open

| Section | IDs |
| --- | --- |
| Foundations | `colors`, `typography`, `spacing`, `shapes`, `motion`, `elevation` |
| Primitives | `buttons`, `fields`, `icons`, `switches`, `checkboxes`, `sliders` |
| Components | `book-card`, `chapter-row`, `dialog`, `sheet`, `navigation`, `search`, `empty-panel` |
| Features | `library`, `reader`, `book-details`, `downloads`, `sources`, `translation`, `speech`, `community`, `settings` |
| States | `states` with the selected `state` |

The previews are deliberately small. The shelf uses BookViewport and
BookTile. Select a card for BookHeader and ChapterRow, or long-press for
selection. ReaderChapter renders ChapterBody using in-memory reading
preferences. ReaderAppearanceControls handles appearance settings.
ReaderNavigation switches to the rail on wide viewports. The two source rows
show the same InstalledSourceTile in management and discovery modes.
Compare these controls with the [IReader references](../ireader-ui-reference/README.md),
especially the shelf, chapter lists, reader and source hub. Preserve NextReader's
WebAssembly badge and project identity.

The downloads story mounts DownloadsPage with a temporary PreviewLibrary,
a queue of synthetic snapshots and a source registry with no installations.
Its entire navigator, including storage cleanup, stays inside that scope.
Pause, retry and cancel change local rows. No transfer or clock advances the
progress. The error scene fails its first load and succeeds on retry.
The loading scene stays pending until another scene is chosen.

The glossary story opens RuleEditor for one in-memory term. It previews the
editing interaction only. The speech story uses PlaybackBar without starting
audio. Community previews a recoverable connection issue without sign-in.
No story creates application services, opens a real library, reads credentials,
installs modules or sends book content. Leaving a scene or resetting the
preview discards edits. Shared controls and AppStrings are the production
sources of styling and labels. New catalog labels have English, Spanish,
Persian and Arabic text. Other languages use the app's normal fallback.

## Why this catalog

[Widgetbook's knobs](https://docs.widgetbook.io/knobs/overview) can expose
per-example parameters directly in a component explorer. Most of the
controls needed here are shared across examples. A single typed Preview
can configure both a Flutter widget test and the live navigator, keeping
the same examples, theme, locale and transient state. This approach adds
no package, build step or runtime route to the app. It costs a small
maintained catalog and a manual entry per story. Reconsider Widgetbook
if the catalog starts needing many independent per-component editors.

To add a story, register a stable ID and typed label in
`app/playground/catalog.dart`, bind an existing production widget in
`preview.dart` or one of its sections, and supply local data and callbacks.
Limit dependencies to the preview's scope. Avoid application composition
roots, default service providers, platform stores, web requests and files.
For a control shared with the app, change its production owner once. Keep
the fixture and the test font in the development target. The regular entry
point and production routes have no playground imports.

## Verification and visual review

```powershell
./tool/dev.ps1 test -TestPath test/playground/playground_test.dart
./tool/dev.ps1 test -TestPath test/playground/visual_test.dart
python -B tool/dev.py verify --feature playground
```

The behavior tests exercise every story at 320 logical pixels with enlarged
Persian text. They also cover accessible button names and touch sizes,
keyboard activation, locale and direction overrides, selection through the
catalog, local retry, navigation into cleanup and reset. The visual tests
render representative phone, tablet and desktop scenes, including
320 × 680, 540 × 320, 430 × 932, 800 × 1024 and 1280 × 760. They set device pixel ratio
1, explicit locale and scale, turn off theme transitions and capture the
loading indicator after 500 ms of test time. With motion disabled the
indicator is a labeled hourglass. Animated modal routes receive fixed pump durations.
Keep the same Flutter tester version, host OS and font files for baseline
comparison. Run these screenshots on the project's Windows test host.
Investigate renderer or SDK changes separately from intended UI changes.

Three phone scenes capture interaction states at 320 × 680. Use the same
catalog settings and actions when reviewing their screenshots.

| Scene | Preview and action | Check |
| --- | --- | --- |
| `navigation-phone-fa` | Persian navigation, E-Ink, 200% text. Press Tab twice and Enter. | Updates has focus and selection. All five icon buttons retain their labels and localized shortcuts in RTL order. |
| `chapter-selection-ar` | Arabic chapter row, dark, 160% text. Press Tab then Shift + Space. | Selection replaces the transfer controls. The offline status appears once in the accessibility label. Space clears selection. |
| `dialog-clear-es` | Spanish downloads, offline state, 200% text. Open the queue menu and choose Clear queue. | Read the entire removal warning. Escape keeps the paused job. Confirming clears only the synthetic queue. |

The short dialog test uses a 320 × 420 viewport to check that the final
line scrolls into view while both actions stay in place.

Four more tests use the same fonts and production controls. The chapter
review tests open the health sheet over the chapter row. The cleanup tests
open the storage page from Downloads. They use in-memory data and check
accessible tap targets and labels.

| Scene | Setup | Check |
| --- | --- | --- |
| `health-report-ar` | 320 × 680, Arabic, dark, 160% text. One repairable issue and two missing chapters. | Repair and Close are disabled while the request is pending. |
| `health-failure-es` | 540 × 320, Spanish, E-Ink, 200% text. Fail the scan. | Tab to Retry and press Enter. Open the reported chapter after the next scan. |
| `cleanup-protected-fa` | 320 × 680, Persian, E-Ink, 160% text. Use the partial downloads scene. | Eight of 24 chapters are available offline. All eight are protected and cleanup is disabled. |
| `cleanup-confirm-es` | 320 × 680, Spanish, 160% text. Add one linked book to the empty scene. | Escape keeps both copies. Confirming removes only the read copy. |

The test loads the same Roboto weights, Lora, Material Icons and
[Noto Naskh Arabic](../../app/assets/fonts/NotoNaskhArabic-OFL.txt) regular
face as the app. The unmodified Naskh version 1.07 from the Flutter SDK
has SHA-256 `6B999662F669B2C9B00C10CE4A110B6F5179C20F3F77E5CCB897E3AB965CF9F5`.
The separate [Noto Sans Arabic](https://github.com/google/fonts/tree/main/ofl/notosansarabic)
version 2.012 remains a test-only font. Its SHA-256 is
`63111B5B2E074DD48CC67692E0A2726D86EE94C1C37FE8598257B7B4E87E869E`.
The [SIL Open Font License](../../app/test/playground/fonts/OFL.txt) is
beside the test file. Do not register this font in the production assets.

1. Run the tests without updating any files. Missing or changed expected
   images must fail. Inspect the expected image, actual image and isolated
   and masked differences from Flutter's `test/playground/failures/` output.
2. Check clipping, contrast, glyphs, focus order, touch sizes and RTL order.
   Compare the affected component in the live catalog and its production
   caller. Correct accidental changes in the component.
3. For an intended change, regenerate only the exact affected test. The
   following example runs from `app/` after explicit review.
   ```powershell
   flutter test --no-pub --update-goldens --name '^reviewed scene reader-fa-ink$' test/playground/visual_test.dart
   ```
4. Review the resulting PNG under `app/test/playground/goldens/`, run the
   entire group again without update flags and include only approved images
   with the relevant change. Never automate baseline acceptance or commit
   generated failure reports.

For behavior involving storage, permissions, source execution or persisted
data, run the real [Windows-backed server](../web-server.md) through
`./tool/dev.ps1 serve` with a separate synthetic test data directory. Check
the corresponding app route, the operation, error recovery and the result
after reload. Use `./tool/dev.ps1 app` for native WebView handoff and
`./tool/dev.ps1 native` for native integration. Android verification needs
an explicitly chosen test device. A catalog capture covers the rendered
example only. It cannot certify phone rendering, background services, live
provider access or persistence.
