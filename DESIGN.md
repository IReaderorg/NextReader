# IReader interface parity

Match the active IReader screens and preference defaults at the revision in [BASELINE](BASELINE). Retain the approved folded N and the NextReader name. A shared Flutter control owns each repeated behavior. Use native keyboard, accessibility and touch handling. Do not ship an inactive destination to imitate a screenshot.

| Reference in IReader | NextReader owner | Intended match |
| --- | --- | --- |
| AppThemeViewModel, FontManager, AppTypography, Tachiyomi | app/lib/design/theme.dart | Default Roboto controls, Material type weights and line heights, blue #0057CE on #FDFBFF, light blue #AEC6FF on #1B1B1E, OLED and E-Ink |
| MainStarterScreen, ModernBottomNavigation, HomeTitle | app/lib/design/navigation.dart | Library, Updates, History, Sources, More, 24 dp icons, 56 dp targets and a compact tablet rail |
| ReadingEmptyState | app/lib/design/open_book.dart and controls.dart | Reusable 200 × 144 open book, optional section badge, title and actions |
| LibraryScreenTopBar, LibraryPager, BookImage, LibraryBadges | app/lib/features/library/presentation | Search, filters, category pages, compact grid, comfortable grid, covers, list, unread and downloaded counts |
| LayoutComposables and LibraryPreferences | app/lib/design/theme.dart and settings.dart | Two columns on phones, adaptive 152 dp wide grid, 14 dp side gutters, 12 dp column gap and 14 dp row gap |
| Browse and source listings | app/lib/features/library/presentation/book_tile.dart and book_viewport.dart | Shared shelf and catalog layouts, independent layout preferences, labels, pressed states, bounded source artwork and missing covers |
| ReaderTextDefaults | app/lib/settings.dart | Lora 20, 31 dp line height, regular weight, 20 dp horizontal and 16 dp vertical margins |

The browser fixture is a rapid visual check. Review the same flow in an empty real library and a populated one. Check 320 and 390 dp phones, landscape and tablet widths, text scaling, keyboard focus, dark, OLED, E-Ink, animations disabled and RTL. Preserve category selection, scroll position, open chapter and player state. Verify new parity work against the original source and a rendered build before marking it complete.

## Changes still under review

Use [PARITY](PARITY.md) for remaining behaviors. Review remaining chapter menus, settings groups, repository management, reading gestures and account screens against their active IReader routes. Only mark a screen complete after its content, errors, accessibility and actions have been tested.
