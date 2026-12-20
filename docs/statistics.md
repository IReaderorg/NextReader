# Reading statistics

NextReader keeps an on-device log of timed reading and listening. Opening a book, changing a bookmark or marking a chapter read does not add reading time. Upgrading an existing library preserves its reading positions and starts the log empty. An IReader backup can supply chapter progress but does not tell NextReader how long the reader spent on each day.

## Recording activity

The reader should collect elapsed foreground time with a monotonic clock. Submit a cumulative checkpoint each minute and when the reader pauses or leaves the chapter. Only submit while tracking is enabled and the reader is outside incognito mode. Pause the timer in the background and during interruptions. Listening replaces the reading timer for the same interval. These lifecycle and privacy decisions belong to the caller. The engine receives no device lifecycle or incognito flags.

Each reading session covers one book, chapter, local date and mode. Start a fresh random session ID when any of those change. A session ID holds 16 to 96 ASCII letters, digits, hyphens or underscores. Keep personal details out of it. Pass elapsed milliseconds since the session started and progress from 0 to 1. The engine ignores sessions shorter than five seconds. A later checkpoint of 75 seconds replaces an earlier checkpoint of 60 seconds for the same ID, adding 15 seconds to the total. Replayed and delayed checkpoints cannot subtract time. Reusing an ID for a different session fails.

The engine requires an available chapter and a valid book. A day accepts up to 25 hours to allow for the end of daylight saving time. Date values count civil days from January 1, 1970. In Dart, construct a UTC date from the local year, month and day, then use its day count. Split a session at local midnight. A change in the device time zone does not shift past entries to another date.

## Dashboard

- Rust derives the [offline profile, level, badges and activity mix](reading-insights.md) from the same totals. A reader can review the summary and copy it without sending activity to a service.
- Today, week and month include listening. The listening figure is a subset of total time. Weeks start Monday and months follow the calendar.
- The chart returns up to 365 consecutive days ending today, including days without activity. Totals, longest streak, active days and completion counts include all logged dates through today.
- A streak counts consecutive days with recorded time. Reading yesterday keeps the streak through today. After a missed day, the current streak resets. Goal settings do not affect streaks.
- A chapter earns credit once an eligible session reaches 80% progress and has words to count. The final chapter earns credit for completing the book. Rereading adds time. Completion counts use each chapter and book only once, including across source changes and overlapping backups.
- Word counts are estimates from whitespace-separated words and progress at the first qualifying checkpoint. Words per minute divides credited words by all logged time, including listening. This estimate can undercount text without spaces and does not measure reading speed during a single passage.
- A goal of zero disables that period. Daily, weekly and monthly minute targets have limits of 1,440, 10,080 and 44,640 respectively.

## Retention and backup

Clearing chapter history leaves reading statistics intact. Removing a book detaches its sessions and retains the date, elapsed time, listening flag, chapter number, credited words, completion flag and opaque identifiers. The log contains no chapter text, title, author or URL. The book identifier derives from a digest and can still be matched to the same book. Treat it as private.

Resetting statistics deletes the reading sessions while preserving goals, books, annotations and reading positions. A previous [portable backup](backup.md) can restore sessions after a reset. Review the merge summary before applying a backup.

When chapters move within a linked or imported book, overlapping portable
backups use the [chapter identities](backup.md#reading-sessions-and-goals)
to count the same completed chapter once. A later checkpoint for that
chapter can extend the time even if its number changed. A different chapter
at the old number cannot extend that attached session. Historical activity
without a chapter key still has only its opaque book identifier and number.
An earlier incorrect merge cannot be reconstructed from those values.

## Implementation and verification

The domain use cases and repository contract live in `engine/src/domain/statistics.rs`. SQLite schema version 7 stores one row per session, with an optional row for goal settings. A write transaction checks session identity and elapsed time before accepting the newest checkpoint. The dashboard groups these rows by date within a single read transaction. There is no independent counter to become inconsistent on retry.

The reference behaviors follow IReader's `ReadingTimeEffect.kt`, `ForegroundReadingTime.kt`, `ReaderStatisticsViewModel.kt` and `ReadingChallengeRepositoryImpl.kt`. NextReader uses local calendar boundaries and distinct chapter and book completions. It does not import challenge rewards or synchronize statistics with a server.

Run `cargo test --locked --offline --test statistics --jobs 2` from `engine/` after dependency setup. The tests use synthetic books and temporary libraries.
