# Feature migration checklist

The following workflows have implementation and test evidence. Rows below remain open until every listed behavior is checked on each target platform.

| Workflow | Verified coverage | Remaining checks |
| --- | --- | --- |
| Library and chapter storage | SQLite migrations, deduplication, bookmark and progress, category transactions, unavailable chapters, activity pages, clearing history, layout controls, multi-select, bulk changes and undo | Automatic categories, more filters and long-library performance |
| Linked books | Shared book details, per-URL offline copies, chapter updates and revocation during a fetch, partial refresh, pause, cancellation, interrupted queue recovery and retry | Platform background scheduling, notifications and storage controls |
| Highlights, notes and search | Native Windows round trip for UTF-16 ranges, stale writes, case-insensitive search, and atomic chapter changes. Portable annotation archives, reader selection, search, note editor, notebook navigation and filtering | Cross-device anchor behavior and complete editor comparison |
| IReader backup | Bounded legacy decode, dry-run, category and identity mapping, rollback and concurrent merge | Consented real backup compatibility and device storage providers |
| Source migration | Android-size widget test for manual review, including unmatched chapters. Native Windows verifies source replacement, preservation of offline text, one-step undo and stale worker rejection | Verify a real restored IReader backup on Android. New chapters remain after undo. |
| External worker | Isolated Android ARM64 and Windows packages. Both JavaScript interfaces tested with synthetic review, installation, search, saving, removal and offline reading. Worker cancellation and exact-site grants | Installing a user-selected LNReader script and completing an end-to-end catalog journey |
| User sources | Local list, six-section editor, guided navigation, update and delete confirmation, file and JSON entry points, sharing with IReader links, same-site pagination, cover selectors and filtering. Narrow and RTL tests | More rule syntax, selector suggestions, automatic detection and comparison against real user definitions |
| Device privacy | Native Argon2id checks on Samsung and Windows, simulated app lock and delayed resume, authenticated source visibility with immediate background revocation, cover blur and system screen protection requests | Device-owner enrollment, real unlock prompts, capture checks and device transfer |
| Repository management | Add, edit, reorder, pause, refresh and remove repositories. Version review, 18+ visibility, revocation, script fingerprint checks and explicit website approvals | Real repository updates across all formats, sign-in and source-specific controls |
| Activity and statistics | Rust session storage, local goals, reading history, reading time and reading hub. Privacy switches and device tests with temporary records | Complete reference comparison, community statistics and sync |
| Trackers | Settings and selected-book routes, mock account, search, link, manual update, automatic progression and incognito tests for the [tracking adapters](docs/tracking.md) | Real provider opt-in, browser auth callbacks, device credential store and account recovery |
| NextReader backup | Native .nrb round trip, duplicate merge, read-state preservation and no-overwrite publication. Folder picker and Android persisted document access | User-selected Android document providers and very large libraries |
| EPUB, TXT, Markdown and PDF | Offline engine tests for import, EPUB export and text PDF extraction | Real fixtures on devices, OCR and visual PDF layout |
| Sources | JSON rules, supported Legado subset, [reviewed ports](docs/source-ports.md), version checks, mixed indexes, pagination, source-specific ordering, global search and bounded cover thumbnails | Unported APK and JAR editions, full JavaScript APIs, logins, verification flows and provider-specific settings |
| Speech | Android foreground service, Windows synthesis, engine and voice selection, pause, paragraph navigation, restoration, sleep timer, spoken-paragraph focus, full player with independent typography and chapter queue | Audible and hardware controls on devices, remaining engines and UI |
| Reading rules | Per-book and global substitutions, glossary and provider tests, local original text toggle and consent before translation | More providers, real opt-in provider test, persistent translations and background jobs |
| Interface | Flutter tests for onboarding, shelf, navigation, search, incognito, categories, history, reader gestures, imported TTF and OTF, continuous offline chapters, page swipes, keyboard and preview-before-restore. 31 language catalogs and Persian navigation after restart | Complete screen-by-screen comparison, remaining English text, real device accessibility |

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
