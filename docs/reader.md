# Reading and navigation

The default is continuous vertical reading within one chapter. Reader settings in More and the quick sheet inside a book both use `ReaderTypeControls` and `ReaderNavigationControls`. Font, line height, alignment and margins take effect in the open chapter. The Reset action for margins restores the values derived from the current type size.

## Paper and typography

The reader offers 14 paired backgrounds and ink colors from IReader's `ReaderThemePreferences`. The two color controls also accept hex values. Colors are local to chapter text and can be reset independently of the app palette. A nearly invisible foreground uses a light or dark fallback.

The default typeface is Lora at 20 logical pixels with line height 1.55 and weight 400. The paragraph gap follows half the type size, rounded down and limited to 4–24 logical pixels. A manual override supports 0–24, including no extra spacing. Weight and paragraph spacing share one reset. Page measurement and the selectable chapter body use the same layout spans. Extra leading stays attached to the first complete grapheme after an existing line break so selection, narration and note offsets remain unchanged.

### Local fonts

On Android, Windows or the server-backed web app, open **Typography → Import Font** and select a trusted local TTF or OTF file up to 16 MiB. A single custom face can be active. Choosing another replaces the app's copy after the new one is usable. Delete Font removes the selected copy after confirmation and restores the previous built-in choice. The original file stays in place. On web, the browser sends a copy to the configured NextReader server. A standalone preview uses bundled fonts.

The picker streams a bounded file into memory. A worker checks the [OpenType directory and checksums](https://learn.microsoft.com/en-us/typography/opentype/spec/otff), core tables, Unicode mapping, names and outline offsets before passing a face to [Flutter’s font loader](https://api.flutter.dev/flutter/services/FontLoader-class.html). This preflight rejects collections, web font containers and malformed data. It does not interpret every glyph or provide a sandbox for untrusted font programs. A stricter structural check can reject some otherwise renderable fonts. Use only local files from a trusted provider.

Only the validated name, size and SHA-256 digest go into `readerFont.v1`. The app uses the digest as the registration name and verifies the saved bytes against the record on startup. A missing or damaged file leaves the built-in face in place and the broken entry available for removal. Listening preferences can keep an independent layout through `ReadingPreferences.preview` while sharing this active face.

Rust stores validated faces in `reader-fonts-v1` beside the library. It flushes and publishes each complete copy atomically. Existing native records reopen as they are. The first successful read of an older server file upgrades it in place. If conversion fails, the original remains available for another attempt. Cleanup only removes verified, marked copies and keeps the current selection. Damaged or unrecognized files remain on disk.

New imports are limited to 32 stored records and 64 MiB per library. A failed preference write retains the previous face. Flutter may keep a registered face until restart even after its file is removed. One process registers at most 32 local faces and 64 MiB of source font data.

## Display settings

- **Selectable Mode** enables long-press selection, copying and passage annotations in the reader. As in IReader, this setting starts off. Existing notes and highlights remain visible either way.
- **Bionic Reading mode** gives the first half of a word, including the midpoint, a heavier weight. The renderer counts whole grapheme clusters, keeps the exact source text and intersects emphasis with existing highlights. A word split between pages keeps the same weights on both sides. For predictable memory use, words over 256 UTF-16 units keep their normal weight. A single surface over 65,536 units or 8,192 emphasis runs falls back to normal weights. Page mode measures short chunks, so it can apply emphasis throughout a longer chapter.
- **Show Reading Time** adds a small clock to the active chapter. Its tooltip and accessibility value give elapsed time for this visit to the book. It pauses when the reader is covered or the app leaves the foreground. This in-memory counter is independent of saved reading statistics.
- **Show Scrollbar** applies to continuous and infinite reading. **Full** accepts taps or drags on the track. **Partial** allows dragging the thumb. **Disable** keeps the indicator visible without taking touch input. The track follows the trailing edge for right-to-left layouts.
- **Reduced Animations** skips animated page turns and keyboard scrolling while keeping the underlying Page Transitions setting. The system preference for reduced motion also applies.

## Moving around

| Input | In continuous mode | In page mode |
| --- | --- | --- |
| Tap the chapter | Show or hide controls | Outer 30% on each side moves back or forward. The middle shows or hides controls. |
| Swipe | Scroll vertically | Swipe horizontally in reading order |
| Page Up / Page Down, Up / Down | Move 85% of the viewport | Previous or next page |
| Space | Move forward one step | Move forward one page |
| Left / Right | Previous or next chapter | Previous or next page |
| Ctrl + Left / Right | Previous or next chapter | Previous or next chapter |
| Home / End | Start or end of chapter | First or last page |
| Android volume up / down | Move backward or forward one step | Previous or next page |

Android volume navigation is opt-in. Only the resumed, visible reader owns the request. Opening a menu, switching apps or leaving the reader releases it. Volume inversion and tap inversion are independent. Page transitions respect the system reduced motion setting for programmatic steps. Disabling tap zones makes a brief tap anywhere on the page show or hide the controls. Dragging or pressing and holding leaves text selection available.

Use the slider to seek within a chapter. The chapter button opens the searchable list at the current chapter. A picked chapter uses the same offline checks, on-demand download and progress path as a chapter opened from the book screen. Advancing past the end completes the chapter and opens the next one or closes the finished book.

Reloading the same chapter keeps the current position. If the read fails, Retry keeps that position or the requested search result. Moving to a different chapter starts it at the beginning unless you selected a specific passage. Page mode opens the page containing the saved position. Incognito keeps these changes within the open reader.

### Infinite reading

Select **Infinite** in either reader settings surface to keep reading from one downloaded chapter into the next. Standard Scroll Mode and Page Mode still open one chapter at a time. Infinite mode starts with the chosen chapter and lets you scroll back as far as that starting point. Previous Chapter and the chapter list can start a new stream elsewhere in the book.

The stream follows the active IReader controls in `ReaderSettingTabs.kt`, `InfiniteScrollReaderMode.kt` and `ReaderChapterStream.kt`. It reads the next two local chapters and requests up to three more as the viewport reaches the last quarter of the loaded text. It stops at a missing, empty or failed chapter. **Next chapter** uses the existing explicit open and download workflow. Background stream reads never request source downloads, and the stream never skips an unavailable chapter.

Chapter positioning comes from the top of the viewport. Reaching the end of a scrollable list selects the final visible chapter. The slider, bookmark action, notes, player and activity timer belong to the visible chapter. The footer operates on the last loaded chapter, including on tall displays that show several short chapters together. Leaving the book saves the current chapter and its progress unless incognito is active. A one-off translated chapter uses the single chapter layout.

The lazy chapter list retains text for visible rows and a separate cache of up to eight sections with a budget of 4,194,304 UTF-16 code units. Original and transformed text both count, with shared strings counted once. A single oversized section can occupy the entire cache. Two local reads can run at a time, duplicate requests for older content share work, and late results from a disposed stream are ignored. The stream builds whole visible chapters, so very large individual chapters can still take time to lay out.

## Auto Scroll

Tap Auto Scroll beside the progress slider in a scrollable chapter. The speed controls replace the slider while the chapter moves. The saved level ranges from 1 to 8 and defaults to 1. NextReader follows the active overlay in IReader's `AutoScrollSpeedControl.kt` and `ContinuousReaderMode.kt`. Each level moves one physical pixel per 16 milliseconds. Flutter's scroll position handles animation at the device refresh rate.

The reader stores only the speed. Touching the text, using a navigation key or wheel, opening a menu or sending the app to the background stops automatic scrolling. Returning to the app leaves it stopped. At the end it can advance once to an already downloaded chapter, then waits for user input. An unavailable chapter requires a manual action before any network request. In Infinite mode a single step stops at the next chapter boundary even when several more chapters have loaded. Automatic scrolling never closes a finished book.

## State and ownership

- `features/reader/domain/reader_options.dart` owns the validated options record and gesture mapping. `ReadingPreferences` stores this record under `readerOptions.v1`. A malformed record falls back to default controls.
- `ReaderChapter` renders the heading, active position, time and text surface in all three modes. `ReaderScrollEvents` handles scroll metrics, pointer cancellation and progress events in both vertical modes. `ChapterStream` owns the bounded local cache and fetch order.
- `ReaderPage` owns the current chapter, visibility, serialized progress writes and activity clock. Existing incognito, annotation, translation, speech and display behavior shares the same lifecycle. Position is stored as a fraction, so conversions between continuous and paged views are approximate.
- `pagination.dart` measures bounded runs of text with Flutter's text engine using the actual locale, alignment, style, system scale and viewport. Layout yields between chunks. Changing the text, type or available space invalidates previous results. `PagedChapter` keeps the current character anchor across repeated reflows and builds pages lazily.
- `NotebookBody` owns annotation loading and validation. `ChapterBody.window` clips spans to each page and converts selections back to the original chapter's UTF-16 offsets. Search jumps open the corresponding passage in the original text. Transformed text remains protected from writing mismatched annotations.

### Following spoken text

The reader observes the active speech session without starting a native connection. `ReaderPage` passes the same narration identity and displayed text to playback and to `spokenParagraphs`. New paragraphs use half-open UTF-16 ranges. The original IReader `TTSTextHighlight.kt` accepts inclusive ranges, so any platform adapter must convert these before handing them to Flutter.

A current spoken paragraph takes priority over the search focus while the existing note colors remain underneath. Stopping playback restores the search target. Switching chapters or translations invalidates the previous range. In continuous mode the existing caret-based reveal scrolls to the passage. In page mode an updated range selects the page containing its first character without measuring the entire chapter again. Paragraph following is the default. Speech settings can switch to sentence ranges or turn highlighting off. It stays on the chapter the user opened when the audio queue advances.

Speech chapter jumps use signed offsets relative to the chapter where playback started. The availability check and loader both reject entries outside the book or without local text. When neither neighbor can play, the controls stay hidden. A one-off translated chapter plays on its own. No speech navigation action requests a download.

Listen opens the full player with the book, current displayed text, chapter index and reading preferences. Back from that player pauses its matching active session by default. Closing its settings or sending the app to the background leaves the session with the platform. Back from the reader does not pause the same session a second time.

The migration follows the behaviors in IReader's `ReaderPreferences.kt`, `ReaderText.kt`, `ReaderScreen.kt` and `VolumeKeyNavigation.kt`.

## Verification

Run from `app/` with the Flutter SDK on PATH.

```sh
flutter test --no-pub test/reader test/architecture_test.dart test/sources/script_files test/speech/speech_feed_test.dart test/speech/listening_preferences_test.dart test/speech/chapter_navigation_test.dart test/notebook/chapter_body_test.dart test/notebook_route_test.dart test/preferences/reader_controls_test.dart test/preferences/settings_page_test.dart test/reader_display_test.dart test/reader_rules_test.dart test/activity_test.dart test/downloads/workflow_test.dart test/statistics/activity_route_test.dart
```

The widget tests use synthetic books and a simulated Android method channel. Confirm physical key behavior separately on an Android device, including the system volume overlay when the setting is off or the reader is covered.
