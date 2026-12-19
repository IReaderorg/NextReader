# Offline reading profile

Open **Reading Hub** to see your local reading level, the split between reading and listening, and badge progress. No online account is required. The profile follows the active library’s recorded sessions and goals. Incognito reading and periods with reading statistics disabled add no new activity. The profile copy action writes a localized summary to the clipboard. It omits book titles, account information and device details.

Changing your daily goal updates the reading prompt. Resetting statistics clears recorded sessions and therefore the profile totals, while keeping books and goals. Restoring a backup recomputes the profile from restored sessions and the goals retained by the destination library. There is no separate profile record to migrate or synchronize.

## Scoring and badges

Each completed chapter adds 10 XP, each whole minute of recorded activity adds 2 XP and each earned badge adds 50 XP. Listening time is part of total time. The starting rank is Apprentice Reader. Page Seeker starts at 200 XP, Chapter Scholar at 600, Library Archivist at 1,500 and Grand Chronicler at 3,500. The final rank has a full progress bar as XP continues to grow.

| Milestone | Target |
| --- | --- |
| First Chapter | 1 completed chapter |
| Page Turner | 25 completed chapters |
| Novel Devotee | 100 completed chapters |
| Streak Starter | 3 consecutive active days |
| Weekly Habit | 7 consecutive active days |
| First Hour | 60 minutes |
| Deep Diver | 600 minutes |
| Audio Explorer | 30 minutes listening |
| Wordsmith | 50,000 words |

A streak badge uses the longest streak. The reading prompt uses the current streak. If a reader has started a daily goal without reaching it, the prompt rounds the remaining time up to whole minutes. Listening and reading percentages always add up to 100. An empty history shows the reading side of the bar and zero elapsed time for both modes.

## Engine and compatibility

The existing `reading_statistics` operation computes `insights` from its completed snapshot. Rust emits locale-independent rank and prompt identifiers, bounded badge counters and units, visual and listening percentages and daily and session averages. Flutter renders translated labels and formats numbers and dates. The new response field is optional. When an older server omits it, the hub retains the history, goals, activity chart, core statistics and saved quotes.

Run `cargo test --locked --test statistics` and `cargo test --locked --lib domain::statistics::` from `engine`. The tests cover repeated checkpoints, local goals on restore, exact thresholds, long histories, reset, invalid time splits and the old response shape. From `app`, run `flutter test --no-pub test/statistics test/more/epub_diagnostics_hub_test.dart test/l10n/workflow_labels_test.dart test/bridge/http_api_test.dart`. The native integration suite exercises the same projection across a library reopen and reset.

### Representative history

The decade fixture creates 7,300 synthetic sessions across 3,650 days, split between visual reading and narration. It verifies one chapter credit per pair of visits, nine earned badges, 328,950 XP and a 365-day chart. On a Windows development host, 21 runs of the headless Rust test build with SQLite and compact JSON serialization took 22.7 ms at the median and 23.9 ms at the 95th percentile. The full response was 33,487 bytes, with 1,016 bytes added by the optional insights field. The measurement excludes bridge transport and Flutter rendering. Device and release-build timings can differ.
