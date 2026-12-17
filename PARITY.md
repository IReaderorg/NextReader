# Feature migration checklist

The following workflows have implementation and test evidence. Rows below remain open until every listed behavior is checked on each target platform.

| Workflow | Verified coverage | Remaining checks |
| --- | --- | --- |
| Library and chapter storage | SQLite migrations, deduplication, bookmark and progress, category transactions, unavailable chapters, activity pages and clearing history | Advanced filtering, bulk UI, long-library performance |
| Linked books | Shared book details, per-URL offline copies, chapter updates and revocation during a fetch, partial refresh, pause, cancellation, interrupted queue recovery and retry | Platform background scheduling, notifications and storage controls |
| Highlights, notes and search | Native Windows round trip for UTF-16 ranges, stale writes, case-insensitive search, and atomic chapter changes. Engine tests for portable annotation archives | Selection, navigation and visible management controls |
| IReader backup | Bounded legacy decode, dry-run, category and identity mapping, rollback and concurrent merge | Consented real backup compatibility and device storage providers |
| Source migration | Android-size widget test for manual review, including unmatched chapters. Native Windows verifies source replacement, preservation of offline text, one-step undo and stale worker rejection | Verify a real restored IReader backup on Android. New chapters remain after undo. |
| External worker | Synthetic search, per-origin broker policy and cancellation on Samsung ARM64. Windows isolation and synthetic Dart round trip, default build packaging | Installing a user-selected LNReader script and completing an end-to-end catalog journey |
| Trackers | Settings and selected-book routes, mock account, search, link, manual update, automatic progression and incognito tests for the [tracking adapters](docs/tracking.md) | Real provider opt-in, browser auth callbacks, device credential store and account recovery |
| NextReader backup | Native .nrb round trip with progress, chapters and collections, duplicate merge, read-state preservation | User-selected Android document providers and very large libraries |
| EPUB, TXT, Markdown and PDF | Offline engine tests for import, EPUB export and text PDF extraction | Real fixtures on devices, OCR and visual PDF layout |
| Sources | Reviewed JSON, supported Legado subset, IReader index review and two exact version ports in [compatibility](docs/extension-compatibility.md) | General APK, JAR, Kotlin JS and LNReader execution, login, challenges and provider updates |
| Speech | Android foreground service and Windows synthesis, pause, paragraph navigation, restoration, timer and chapter queue | Audible and hardware controls on devices, remaining engines and UI |
| Reading rules | Per-book and global substitutions, glossary and provider tests, local original text toggle and consent before translation | More providers, real opt-in provider test, persistent translations and background jobs |
| Interface | Flutter tests for shelf, navigation, search, incognito, categories, history and preview-before-restore. 31 language catalogs and Persian navigation after restart | Complete screen-by-screen comparison, remaining English text, real device accessibility |

Split each row into platform-specific acceptance tests before implementation. Compare behavior against the reference build and record evidence even for unavailable features.

## Sources and discovery
- [ ] Add, edit and remove repositories, refresh indexes, install external files, manage installed and remote versions, clean stale packages and recover broken installations.
- [ ] Preserve APK, desktop JAR, JavaScript and LNReader compatibility, Legado imports, user sources, creator wizard, source detection, sharing and community configuration.
- [ ] Browse popular and latest titles, paginate, filter, search globally, inspect details, related titles, source comparison and source reports.
- [ ] Preserve WebView login, cookies, verification flows, network preferences, source settings and migration of unavailable sources with progress intact.

## Books and reading
- [ ] Library layouts, categories, automatic rules, collections, sorting, filters, batch changes, history, updates, chapter health and reports.
- [ ] Local folders, EPUB import summaries, offline chapters, EPUB export formatting and backup round trips. Verify other formats against running builds.
- [ ] Reader modes, gestures, keys, typography, custom fonts, themes, E-Ink, progress, bookmarks, selection, annotations, search and sharing.
- [ ] Download queues, retries, cancellation, scheduling, storage location, cleanup, notifications and offline restart.
- [ ] Translation suite, provider settings, saved translations, book and global glossary, content filters and text replacements.
- [ ] Android system voices, engine selection, rate, pitch, highlighting, chapter transitions, sleep timer, headset and notification actions, listening progress.
- [ ] Desktop Piper, Kokoro, Gradio, custom engines, model management and Audio Studio. Verify platform availability.

## Accounts and ecosystem
- [ ] Local and cloud backup, restore, authentication, trusted devices, encryption, Supabase configuration, Drive, sync queues, conflict handling and trackers.
- [ ] Plugin repositories, marketplace, dependencies, configuration, permissions, trials, purchases, collections, pipelines, reviews, updates and broken-plugin recovery.
- [ ] Reading hub, statistics, goals, buddy, leaderboard, profiles, badges, book and chapter reviews, quote editor, stories and character art gallery/uploads.
- [ ] Community hub, developer portal, admin tools, feature store, spirit stones and donations. Verify role restrictions and entitlements.

## Application and platform
- [ ] Onboarding, tutorial, deep links, localization, privacy, biometric lock, security, data controls and all preference defaults.
- [ ] Desktop multi-window and shortcuts, mobile lifecycle, background work, notification settings, accessibility and platform-specific file access.
- [ ] Updates, changelog, help, diagnostics, crash recovery, about and licenses.
