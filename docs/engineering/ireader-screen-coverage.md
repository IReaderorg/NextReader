# IReader screen and feature coverage

[Execution order](productivity-roadmap.md#execution-order) · [Workflow inventory](workflow-inventory.md) · [Active defaults](phase-22-evidence.md) · [Parity record](../../PARITY.md) · [Release evidence](production-readiness.md)

The local `ireader-images` README and its 94 images were reviewed on 20 December 2026. There are 92 distinct images. Entries 2 and 66 duplicate 1 and 65. The sequence below follows the owner's index. Keep the originals private and outside release packages. Use synthetic data for repeatable comparisons.

The images establish the arrangement of actions, menus, typography and visual states. A selected color, font size, account state, sample count or reading position is personal configuration. Confirm the active IReader implementation and clean defaults separately. Keep NextReader branding. Compare both defaults and configured states, including the warm gold theme, dark reader, compact cover grid, floating navigation, overlaid reader controls, drawers and tabbed sheets.

## How to close a row

Every row below starts **open for full comparison**. Existing implementation and partial results are recorded against the linked workflow IDs. An open row can contain working features. For each action, compare the entry point, default, gesture, state change, persistence after reopen, cancellation and failure result. Record the test, build and platform for each outcome. Split the row when some actions remain open. No route, label, screenshot or successful settings write is sufficient by itself. A safety or platform difference needs an explanation in the parity record and a localized response in the product.

Continue the workflows outside the pictures, including onboarding, keyboard and Back, imports and repair, source updates and grants, downloads, migration, job recovery, app lock and redacted diagnostics. Review every setting and menu in the running product, including scrolled and conditional actions. Preserve optional functionality even when live evidence needs a service, hardware or consent.

## Navigation and motion

1. Replay all five destinations in both directions. Check repeated activation shortcuts, returning to the same scroll position, nested Back, selection before Back, quick reversals, interrupted transitions, keyboard, touch and accessibility focus. No missed input, duplicate route, blank surface, stale private frame or lost reader position.
2. Measure the library with covers, search, details, chapter list, reader open and close, horizontal settings paging, chapter drawer, page turns, continuous scroll and listening controls. Repeat while downloading. Reuse the [render probe](rendering.md) and [startup measurements](android-startup.md). Record the input-to-visible delay, median and p95 build and raster times, slow frames, continuous-scroll gaps, peak and idle memory and cold versus warm behavior. Compare the same revision inputs, data, refresh rate, viewport, renderer, load and power conditions.
3. At 60 Hz each stage has about 16.7 ms per frame, at 120 Hz about 8.3 ms. Track every overrun. Investigate sustained gaps, spikes on the first transition and missed chapter, memory and startup targets. Distinguish frame timings from displayed frames. Keep separate results for the current Samsung, older or low-memory physical devices, Windows and the browser. A faster host or reduced motion alone cannot establish smooth default navigation on older hardware.
4. Centralize motion and surface costs. Test animated defaults, explicit maximum performance, system and reader reduced motion, E-Ink, disabled loading animation, thumbnail quality and disabled haptics independently. Verify focus, progress feedback and cancellation in all modes. Inspect repeated builds, live blur, full-resolution cover decoding and synchronous work before optimizing. Prefer bounded visible work and preserve the original visual hierarchy.

## Screen comparisons

### Library, navigation and updates

| Images | Workflows | Actions and observable outcomes to compare |
| --- | --- | --- |
| 1–2 · `library_grid.jpg` `library_grid_dup.jpg` | N2–N3, L1 | Five floating destinations, compact grid, covers, total/read/unread badges, category count, search, filters and overflow. Check focus, Back and repeated activation from every tab. |
| 3–4 · `library_filter_sheet.jpg` `library_sort_sheet.jpg` | L1 | Filter by unread, completed, downloaded and in progress. Try both directions for title, last read, last update, unread, date added, fetched, chapter count and source. Combine filters, reset and reopen. |
| 5–6 · `library_display_sheet_1.jpg` `library_display_sheet_2.jpg` | L1 | Compact, comfortable, list and cover-only modes, automatic and manual columns, read/unread/download/local/language badges, last-chapter shortcut, category tabs, All, exclude categorized titles, counts and resume card. Check badges after offline reads. |
| 7–8 · `library_more_menu.jpg` `edit_categories.jpg` | L2, S4, F1, X5 | Compare library update, all books and category scopes, OPDS, EPUB and PDF import, random opening, remote sync and refresh. Add, reorder and show empty categories. Verify counts, selection and concurrent edits. |
| 9–10 · `updates_category_menu.jpg` `history_more_menu.jpg` | S4, D1, X2 | Group updates by day and filter categories. Select, refresh, delete and download one or many. Check history by date or book, resume, search, filter and individual or confirmed bulk deletion. |

### Sources, details and chapters

| Images | Workflows | Actions and observable outcomes to compare |
| --- | --- | --- |
| 11–12 · `sources_more_menu.jpg` `source_details.jpg` | S1–S3, B5 | Installed count, recent and language groups, versions, type, icons, pinning, global search, repository setup, browse preferences and migration. Check status, language, package and version identifiers and broken-source reporting. Preserve identity without running legacy code. See [universal sources](universal-sources.md). |
| 13–14 · `book_detail_overview.jpg` `book_detail_more_menu.jpg` | L3, B5, X6, F1 | Banner, cover, metadata, source, status, chapter/read/tracking progress, library actions, browser, migration, collapsible synopsis, genres, reviews, chapter count and resume. Verify share, EPUB export, information, download and archive. |
| 15–17 · `book_detail_chapters_filter.jpg` `book_detail_chapters_sort.jpg` `book_detail_chapters_display.jpg` | L3 | Unread, downloaded, bookmarked, read, duplicate and locked filters. Exercise default, name, source, number, fetched, upload, bookmark and read ordering. Compare source title and chapter number display with repeated names. |
| 18–19 · `book_detail_chapters_search.jpg` `book_detail_chapters_multiselect.jpg` | L3, D1, X1 | Search, clear, highlight, jump to current and download. Count, range, invert and clear selections. Download, translate, bookmark, mark read, mark previous read and remove downloads after reordering. |
| 20–21 · `webview_fetch_actions.jpg` `webview_blank_loading.jpg` | S3–S4 | [Public preview](universal-sources.md#reader-controlled-webview-actions) has progress, supported fetch actions, approval and cancel. Controlled Chrome runs covered both actions and denied a revoked write. Keep live sign-in and challenge checks separate. |

### Reader

| Images | Workflows | Actions and observable outcomes to compare |
| --- | --- | --- |
| 22 · `reader_controls_overlay.jpg` | R1–R2, X1 | Overlay title, bookmark, refresh, expand, search, translate, chapter art, browser and report. Check chapter scrubber, contents, playback, auto-scroll and settings. |
| 23–24 · `reader_chapter_complete.jpg` `reader_chapter_reviews_sheet.jpg` | R2, X6 | End marker and title, pull up to continue, open comments, load chapter reviews and write. Check empty, failed, offline and signed-out states. |
| 25–26 · `reader_chapters_drawer.jpg` `reader_generate_chapter_art_dialog.jpg` | L3, R2, X6 | Contents drawer, jump, sort and overflow. Verify art prompt modes Auto, Character and Scene with cancellation and explicit content consent. |
| 27–31 · `reader_settings_reader_1.jpg` `reader_settings_reader_2.jpg` `reader_settings_reader_3.jpg` `reader_settings_reader_4.jpg` `reader_settings_reader_5.jpg` | R1, R3 | Default and Comfortable presets, size slider and steps, font, alignment, weight, indent, paragraph distance, line height, directional alignment, margins, content and letter spacing, auto-scroll interval and offset, scrollbar padding. Reflow without losing position. |
| 32–33 · `reader_settings_general_1.jpg` `reader_settings_general_2.jpg` | R3, X1 | Model, origin and target languages, translated content, bilingual mode, translate next, translate now and glossary. Compare page, continuous and infinite scrolling. Protect prior translations during late replies. |
| 34–36 · `reader_settings_general_3.jpg` `reader_settings_general_4.jpg` `reader_settings_general_5.jpg` | R2–R4 | Full, partial and hidden scrollbar, auto-scroll, immersive mode, Bionic Reading, browser integration, screen awake, selection, reading time, volume navigation, paragraph translation menu, reduced animations and text replacements. Verify actual input and rendering changes. |
| 37–38 · `reader_settings_general_6.jpg` `reader_settings_general_7.jpg` | T1, X1–X2 | Speak translated text, switch to side-by-side or interleaved bilingual layout and copy a quote. Test an untranslated chapter and denied clipboard. |
| 39 · `reader_settings_colors.jpg` | R3–R4 | Per-window brightness and return to system brightness, paper presets, custom image, four-sided text shadow, custom background and text colors. Check contrast, legibility, E-Ink and lock. |

### Speech and audio

| Images | Workflows | Actions and observable outcomes to compare |
| --- | --- | --- |
| 40–41 · `tts_player_view.jpg` `tts_settings_drawer.jpg` | T1–T4 | Chapter and translation controls, timer, rewind, previous, play, next, forward and settings. Switch original/translated, sentence highlighting, page/immersive modes, replacements, custom colors, font size, alignment and sleep timer. |
| 42–43 · `tts_studio_voices_engines_1.jpg` `tts_studio_voices_engines_2.jpg` | T1, T3 | Voice test bench, device, cloud and local server engines, REST or OpenAI Audio protocol, endpoint, protected key, test, fetch, voice selection, safe model preview, speed, pitch and reset. Verify actual synthesis with consent. |
| 44 · `tts_studio_cloud_models.jpg` | T3–T4 | Account for VoxCPM, Inflect Nano, Fish Speech, Edge TTS, Bark and Gradio choices and their availability. Preserve existing profiles and never send text merely to populate the picker. |
| 45–47 · `tts_studio_playback_cache_1.jpg` `tts_studio_playback_cache_2.jpg` `tts_studio_highlighting.jpg` | T1–T4, D1 | Auto-next, follow speech, skip blank paragraphs, sleep off or 15/30/45/60 minutes, independent native and remote text merging, presets, download and replay cached audio. Compare active and inactive paragraph highlights while seeking. |

### Translation and text

| Images | Workflows | Actions and observable outcomes to compare |
| --- | --- | --- |
| 48–49 · `translation_suite_ai_models.jpg` `translation_suite_context_style.jpg` | X1 | Compare offline and local models including Ollama, endpoint, model name, context size, paragraph count, auto/custom limits, general/literary/creative/dialogue style, neutral/formal/casual/humorous tone, novel style and custom prompts. Inspect the actual request. |
| 50–52 · `translation_suite_glossary.jpg` `translation_suite_text_cleanup.jpg` `glossary_books_list.jpg` | X1 | Search and add glossary entries per book and verify counts. Test navigation, promotional, watermark and bracket cleanup presets, plain and regex replacements, delete and preview. Preserve the original text. |
| 53–54 · `settings_community_translation_1.jpg` `settings_community_translation_2.jpg` | X1, X6 | Optional backend, key, test and save, contributor name, sharing, AI-only, community-first, badges, backend status, preferred language, mature-content preferences, minimum rating and schema details. Test opt-out and revocation. |

### Profile, reading statistics and creative tools

| Images | Workflows | Actions and observable outcomes to compare |
| --- | --- | --- |
| 55–56 · `profile_top.jpg` `profile_bottom.jpg` | X2, X6 | Avatar, level, title, joined date, balance, rank, streak, online status, social counts, totals, XP and daily check-in. Verify badges, favorite books, comments and community link. Prevent duplicate claims. |
| 57–58 · `reading_stats_hub.jpg` `reading_stats_details.jpg` | X2 | Compare chapters, books, time, streak, level, XP and daily goal. Compare total time, currently reading, speed, last read, daily average, longest streak, all 14 reference achievements, next unlock and favorite genres. IReader’s circular arrow opens a reset confirmation. Verify cancellation, pull-to-refresh in NextReader and reopening after another client merges sessions. |
| 59–60 · `leaderboard_hall_of_readers.jpg` `spirit_stone_shop.jpg` | X6 | Podium, reader list, title, level, streak, chapters and pinned own rank. Compare balance, title rarity, pricing, ownership and transaction recovery. Require authorized account evidence for purchases. |
| 61–62 · `character_art_upload_pick.jpg` `character_art_upload_ai.jpg` | X6 | Choose an image and enter character, description and book. Compare model and style, prompt, generate, review and submit. Check cancellation, refusal, moderation and private input handling. |
| 63–64 · `my_quotes.jpg` `quote_card_editor.jpg` | X2 | Quote count, grid, search, add, themed card preview and carousel. Edit quote, book and author. Save, reopen and share only on request. |

### General, appearance and reader defaults

| Images | Workflows | Actions and observable outcomes to compare |
| --- | --- | --- |
| 65–67 · `settings_general_1.jpg` `settings_general_1_dup.jpg` `settings_general_2.jpg` | N1, L1, D1, S2, X1 | Languages, translation, updater, history, notifications, confirm exit, smart categories, library FAB, character art, search update policy, last-update time, new chapter downloads, translation warning and rate delay. |
| 68–69 · `settings_general_3.jpg` `settings_general_4.jpg` | N2–N3, D3, R4, X1, X6 | Translate titles and descriptions, maximum performance, thumbnail quality, disable haptics, disable loading animations, realtime leaderboard and download delay. Verify pacing, feedback and rendering under load. |
| 70–71 · `settings_appearance_light_themes.jpg` `settings_appearance_dark_themes.jpg` | R4, N1 | Material You, true black, cover-derived theme, UI typeface, 20 light and 20 dark reference themes and primary, secondary and toolbar color controls. Check the system theme switch and independent reader colors. |
| 72–74 · `settings_appearance_colors.jpg` `settings_appearance_novel_info.jpg` `settings_font_picker.jpg` | L3, R3–R4 | Hex colors, export one theme, back up all, import, hide backdrop, choose floating or inline actions, relative timestamps, font search and preview. Verify malformed theme recovery and offline font availability. |
| 75–76 · `settings_reader_1.jpg` `settings_reader_2.jpg` | R1–R3, D3 | Verify shared defaults for size, paragraph indent/distance, line height, auto-scroll interval/offset, scrollbar padding/width, next-chapter preload, Wi-Fi-only and reading speed. Check that the open reader and subsequent sessions agree. |
| 77–78 · `settings_tracking_1.jpg` `settings_tracking_2.jpg` | X5–X6 | Tracker auto-sync, interval, Wi-Fi restriction, status, progress and score updates. Verify count, last sync, history, manual sync and clearing tracker data without losing local edits. |
| 79–80 · `settings_similar_titles.jpg` `settings_security.jpg` | S2, X3 | Similar-title visibility and Explore scope, source, matching and count. Verify lock, secure screen, hidden covers, mature source lock and security guidance across lifecycle changes. |

### Sync, backups and maintenance

| Images | Workflows | Actions and observable outcomes to compare |
| --- | --- | --- |
| 81–82 · `settings_supabase_1.jpg` `settings_supabase_2.jpg` | X3, X5–X6 | Personal Supabase setup guide, SQL copy, share and import, protected configuration, test and save. Select books, chapters, bodies and progress. Check separate community backend, automatic sync and Wi-Fi policy. |
| 83–87 · `settings_sync_cloud_1.jpg` `settings_sync_cloud_2.jpg` `settings_sync_cloud_3.jpg` `settings_sync_cloud_4.jpg` `settings_sync_cloud_5.jpg` | X5 | Status, manual sync, Google Drive, personal Supabase, WebDAV including Nextcloud and TrueNAS, local Wi-Fi console and Disabled. Select library, chapter status and content, progress and history, tracking and reader settings. Exercise launch, change and Wi-Fi triggers. |
| 88–89 · `wifi_sync_1.jpg` `wifi_sync_2.jpg` | X5 | Known devices, discovery, start and refresh, server and client roles, manual address, nearby list, empty state and connection status. Test peer approval, disconnect, concurrent edits and offline recovery. |
| 90 · `backup_and_restore.jpg` | B1–B5 | Create, customize, preview, restore, cloud destination, automatic backups and count, age and size retention. Verify IReader migration, permissions, interruption, a full destination and recovery from the last good copy. |
| 91–93 · `settings_advanced_1.jpg` `settings_advanced_2.jpg` `settings_advanced_3.jpg` | B3, F1, X3–X4 | Separate cache and cover clearing, EPUB and PDF import, repair database and categories, advanced network settings. Check the scope of clearing non-library books, chapters and database contents, resetting reader settings, themes and categories and deleting databases. Test only on disposable data with explicit confirmation and recovery checks. |
| 94 · `about_screen.jpg` | X4, X6 | NextReader identity, build type, version and time, update check and release notes, website, community, repository and donation entry. Validate destinations and availability without transmitting private data or making payments. |
