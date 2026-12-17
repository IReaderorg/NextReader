# Reading and navigation

The default is continuous vertical reading within one chapter. Reader settings in More and the quick sheet inside a book both use `ReaderTypeControls` and `ReaderNavigationControls`. Font, line height, alignment and margins take effect in the open chapter. The Reset action for margins restores the values derived from the current type size.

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

## Auto Scroll

Tap Auto Scroll beside the progress slider in a scrollable chapter. The speed controls replace the slider while the chapter moves. The saved level ranges from 1 to 8 and defaults to 1. NextReader follows the active overlay in IReader's `AutoScrollSpeedControl.kt` and `ContinuousReaderMode.kt`. Each level moves one physical pixel per 16 milliseconds. Flutter's scroll position handles animation at the device refresh rate.

The reader stores only the speed. Touching the text, using a navigation key or wheel, opening a menu or sending the app to the background stops automatic scrolling. Returning to the app leaves it stopped. At the end it can advance once to an already downloaded chapter, then waits for user input. An unavailable chapter requires a manual action before any network request. Automatic scrolling never closes a finished book.

## State and ownership

- `features/reader/domain/reader_options.dart` owns the validated options record and gesture mapping. `ReadingPreferences` stores this record under `readerOptions.v1`. A malformed record falls back to default controls.
- `ReaderPage` owns the current chapter, visibility, serialized progress writes and activity clock. Existing incognito, annotation, translation, speech and display behavior shares the same lifecycle. Position is stored as a fraction, so conversions between continuous and paged views are approximate.
- `pagination.dart` measures bounded runs of text with Flutter's text engine using the actual locale, alignment, style, system scale and viewport. Layout yields between chunks. Changing the text, type or available space invalidates previous results. `PagedChapter` keeps the current character anchor across repeated reflows and builds pages lazily.
- `NotebookBody` owns annotation loading and validation. `ChapterBody.window` clips spans to each page and converts selections back to the original chapter's UTF-16 offsets. Search jumps open the corresponding passage in the original text. Transformed text remains protected from writing mismatched annotations.

### Following spoken text

The reader observes the active speech session without starting a native connection. `ReaderPage` passes the same narration identity and displayed text to playback and to `spokenParagraphs`. New paragraphs use half-open UTF-16 ranges. The original IReader `TTSTextHighlight.kt` accepts inclusive ranges, so any platform adapter must convert these before handing them to Flutter.

A current spoken paragraph takes priority over the search focus while the existing note colors remain underneath. Stopping playback restores the search target. Switching chapters or translations invalidates the previous range. In continuous mode the existing caret-based reveal scrolls to the passage. In page mode an updated range selects the page containing its first character without measuring the entire chapter again. Paragraph following is the default. Speech settings can switch to sentence ranges or turn highlighting off. It stays on the chapter the user opened when the audio queue advances.

Speech chapter jumps use signed offsets relative to the chapter where playback started. The availability check and loader both reject entries outside the book or without local text. When neither neighbor can play, the controls stay hidden. A one-off translated chapter plays on its own. No speech navigation action requests a download.

Closing the book can pause the matching session, including a queued continuation. IReader's default for this option is on. Closing the speech sheet, changing chapters or sending the app to the background leaves audio controls with the platform player. A failed pause request never blocks closing the reader.

The migration follows the behaviors in IReader's `ReaderPreferences.kt`, `ReaderText.kt`, `ReaderScreen.kt` and `VolumeKeyNavigation.kt`. Continuous mode currently loads one chapter at a time. A seamless multi-chapter feed is separate work.

## Verification

Run from `app/` with the Flutter SDK on PATH.

```sh
flutter test --no-pub test/reader test/speech/speech_feed_test.dart test/speech/listening_preferences_test.dart test/speech/chapter_navigation_test.dart test/notebook/chapter_body_test.dart test/notebook_route_test.dart test/preferences/reader_controls_test.dart test/preferences/settings_page_test.dart test/reader_display_test.dart test/reader_rules_test.dart test/activity_test.dart test/downloads/workflow_test.dart test/statistics/activity_route_test.dart
```

The widget tests use synthetic books and a simulated Android method channel. Confirm physical key behavior separately on an Android device, including the system volume overlay when the setting is off or the reader is covered.
