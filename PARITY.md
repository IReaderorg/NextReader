# Feature migration checklist

The following workflows have implementation and test evidence. Rows below remain open until every listed behavior is checked on each target platform.

| Workflow | Verified coverage | Remaining checks |
| --- | --- | --- |
| Library and chapter storage | SQLite migrations, deduplication, bookmark and progress, category transactions, unavailable chapters, activity pages, clearing history, layout controls, multi-select, bulk changes and undo, automatic smart categories, user-defined automatic category rules (`title/author/favorites/downloaded/finished/min-chapters`) with one-tap apply, started/unread/downloaded/finished/favorite filters, and Book Detail chapter health scan with copyable report and one-tap re-download repair | Long-library performance benchmarks |
| Linked books | Shared book details, per-URL offline copies, chapter updates and revocation during a fetch, partial refresh, pause/resume/retry/clear batch queue controls, cancellation, interrupted queue recovery, and Storage & Cleanup inspection & read-download eviction UI | Platform background scheduling and notifications |
| Highlights, notes and search | Native Windows round trip for UTF-16 ranges, stale writes, case-insensitive search, and atomic chapter changes. Portable annotation archives, reader selection, search, note editor, notebook navigation and filtering | Cross-device anchor behavior and complete editor comparison |
| IReader backup | Bounded legacy decode, dry-run, category and identity mapping, rollback and concurrent merge | Consented real backup compatibility and device storage providers |
| Source migration | Android-size widget test for manual review, including unmatched chapters. Native Windows verifies source replacement, preservation of offline text, one-step undo and stale worker rejection | Verify a real restored IReader backup on Android. New chapters remain after undo. |
| External WASM sources | Pure-Rust `wasmi` (no JIT) runtime, ABI v1 `nextreader_source_sdk`, compiled `wasm32-unknown-unknown` fixture + CLI, Rust HTTP/cookie/redirect/gzip/SSRF/CDN-cover broker, host `scraper` HTML handle table, SHA-256 external repository & local `.wasm` installer, interactive native Windows WebView2 / Android WebView challenge screen (`WebViewChallengePage` + desktop `nextreader-server` native challenge window) with automated widget & host cookie-handoff smoke tests, and Flutter empty-state UI with zero hardcoded sources | Physical Android device verification and live smoke tests across published external repositories |
| Device privacy | Native Argon2id checks on Samsung and Windows, simulated app lock and delayed resume, authenticated source visibility with immediate background revocation, cover blur and system screen protection requests | Device-owner enrollment, real unlock prompts, capture checks and device transfer |
| Repository management | Add, edit, reorder, pause, refresh and remove user-configured external HTTPS repositories (`index.json` v1), ABI/SHA-256 verification, 18+ visibility and explicit origin approvals | Live repository update checks across real external `.wasm` repos |
| Activity and statistics | Rust session storage, local goals, reading history, reading time, reading hub, Reading Badges, local styled Quotes & Quote Card Editor, and local Book & Chapter Reviews with clipboard sharing. Privacy switches and device tests with temporary records | Complete reference comparison, community statistics and sync |
| Trackers | Settings and selected-book routes, mock account, search, link, manual update, automatic progression and incognito tests for the [tracking adapters](docs/tracking.md) | Real provider opt-in, browser auth callbacks, device credential store and account recovery |
| NextReader backup | Native .nrb round trip, duplicate merge, read-state preservation and no-overwrite publication. Folder picker and Android persisted document access | User-selected Android document providers and very large libraries |
| EPUB, TXT, Markdown and PDF | Offline engine tests for import, EPUB export and text PDF extraction | Real fixtures on devices, OCR and visual PDF layout |
| Sources | Zero hardcoded sources; external Rust `.wasm` (ABI v1) installed from user repositories or local `.wasm` files, segmented Installed/Available hub with live repository catalog & update detection, persisted Pinned and Last Used sources, global search, listings, paginated TOCs, typed chapter pages, bounded CDN cover thumbnails, interactive WebView challenge verification (native + desktop window), per-source settings editor UI, and side-by-side Source Comparison across installed WASM sources | Live smoke tests across real external repositories and Android device verification |
| Speech | Android foreground service, Windows synthesis, Browser Web Speech API (`nextreader-server` web UI), Piper HTTP, Kokoro / OpenAI-compatible (`/v1/audio/speech`), Coqui, and Gradio neural TTS engines, Audio Studio profile management & live WAV synthesis tester, IReader-parity TTS Settings drawer (`TTS Engine`, `Use Remote TTS`, `Voice`, discrete Speed/Pitch sliders, Playback toggles, `Manage Text Replacements`, Color Theme/Typography/Alignment, and integrated `Sleep Timer`), pause, paragraph navigation, restoration, spoken-paragraph focus, full player with independent typography and chapter queue | Audible and hardware controls on physical mobile devices |
| Reading rules | Per-book and global substitutions, content filters (literal & regex line stripping), glossary, multi-provider translation engines (LibreTranslate, OpenAI-compatible, DeepL), local original text toggle, consent before translation, persistent per-chapter saved translations (native + `nextreader-server`), auto-load on chapter reopen, batch chapter queueing from Book Detail, and sequential background translation queue with pause/resume/retry/cancel | Real opt-in provider smoke tests on live endpoints |
| Interface | Flutter tests for onboarding, shelf, floating pill navigation, Book Detail backdrop & active chapter card, floating Reader controls & Content drawer, 12 WCAG-checked IReader preset themes (including Warm Gold, Gold Dark, Sepia, Midnight Dusk, Green Apple, Strawberry, Tako), search, incognito, categories, history, reader gestures, imported TTF and OTF, continuous offline chapters, page swipes, keyboard and preview-before-restore. 31 language catalogs and Persian navigation after restart | Complete screen-by-screen comparison, remaining English text, real device accessibility |

Split each row into platform-specific acceptance tests before implementation. Compare behavior against the reference build and record evidence even for unavailable features.

## Sources and discovery
- [x] Add, edit and remove repositories, refresh indexes, install external files, manage installed and remote versions, update all, and inspect/recover broken installations via Source Report.
- [x] Browse popular and latest titles, paginate, filter, search globally, inspect details, related titles, source comparison and source reports.
- [x] Preserve WebView login, cookies, verification flows, network preferences, source settings and migration of unavailable sources with progress intact (Windows WebView2 + Android WebView + desktop `nextreader-server` challenge window; physical Android device run remaining).

## Books and reading
- [x] Library layouts, categories, automatic rules, smart categories, collections, sorting, filters, batch changes, history, updates, chapter health and reports.
- [ ] Local folders, EPUB import summaries, offline chapters, EPUB export formatting and backup round trips. Verify other formats against running builds.
- [x] Reader modes, gestures, keys, 4-tab Reader Settings (`Reader | General | Colors | Fonts`), Reading Presets (incl. E-Ink), Bilingual Mode, typography, custom fonts, 12 IReader themes, progress, bookmarks, selection, annotations, search, chapter reviews and sharing.
- [ ] Download queues, retries, cancellation, scheduling, storage location, cleanup, notifications and offline restart.
- [x] Translation suite, provider settings, saved translations, book and global glossary, content filters and text replacements.
- [ ] Android system voices, engine selection, rate, pitch, highlighting, chapter transitions, sleep timer, headset and notification actions, listening progress.
- [x] Desktop/Web Piper HTTP, Kokoro / OpenAI-compatible, Coqui, Gradio custom neural TTS engines, saved engine profile management, and Audio Studio UI with live WAV synthesis testing.

## Accounts and ecosystem
- [ ] Local and cloud backup, restore, authentication, trusted devices, encryption, Supabase configuration, Drive, sync queues, conflict handling and trackers.
- [ ] Reading hub, statistics, goals, buddy, leaderboard, profiles, badges, book and chapter reviews, quote editor, stories and character art gallery/uploads.
- [ ] Community hub, developer portal, admin tools, feature store, spirit stones and donations. Verify role restrictions and entitlements.

## Application and platform
- [ ] Onboarding, tutorial, deep links, localization, privacy, biometric lock, security, data controls and all preference defaults.
- [ ] Desktop multi-window and shortcuts, mobile lifecycle, background work, notification settings, accessibility and platform-specific file access.
- [x] Diagnostics, help & FAQ, changelog, about and open-source licenses (updates and crash recovery remaining).
