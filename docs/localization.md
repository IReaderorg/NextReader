# Interface languages

The app ships 31 interface catalogs using IReader’s existing translations. Select **App language** and search for a language by its own name or code. The system entry uses the first supported device language. Arabic and Persian use the platform’s right-to-left layout. Changing the interface language does not translate a book or contact a server.

## Integration

Import `package:nextreader/l10n/app_strings.dart`. Configure the Material app with the following bindings.

| Material app property | Binding |
| --- | --- |
| `locale` | `AppStrings.localeFor(settings.languageTag)` |
| `supportedLocales` | `AppStrings.supportedLocales` |
| `localizationsDelegates` | `AppStrings.delegates` |
| `localeListResolutionCallback` | `AppStrings.resolve` |

Use `context.l10n.library`, `context.l10n.bookAdded(title)` and `context.l10n.ruleCount(count)` at build time. Reusable widgets receive localized labels from the owning context. Keep the original text, names and language metadata supplied by books and sources separate from app labels.

`showLanguagePicker(context, selected: tag, onSelected: saveLanguage)` returns the selected BCP 47 tag through the supplied callback. Persist an empty string for the system setting. Use `context.l10n.languageName(tag)` to display the current selection. The application owns the saved preference and rebuilds on changes.

## Coverage and fallback

The catalog covers 502 keys for onboarding, navigation, books, chapter actions, settings, security, downloads, reading, speech, translation, user sources, source migration, tracking, the Reading Hub and common controls. The JSON files total about 605 KiB. Only the requested locale is loaded. Typed English fallback is also compiled into the message accessors for startup and isolated widgets.

Missing or malformed translations fall back per message to IReader’s English wording. Coverage is partial. Uzbek currently has 370 selected messages, Malay 348, most other non-English packs 440, and Simplified Chinese 443. Screens still containing hard-coded English need to adopt the typed getters.

- Reading Hub counters use the selected locale’s decimal digits and separators. Reading speed uses the corresponding IReader unit where available.
- Some newer IReader controls such as Reading goals and Connect have English source strings only. Explanations specific to NextReader retain their original English until a verified translation is available.
- Android’s legacy `in` maps to Indonesian `id`.
- IReader’s `values-my` file mixes Malay and Burmese. The selected navigation and workflow entries are primarily Malay. The importer maps them to `ms` and excludes Myanmar-script entries. Burmese is unavailable as a distinct interface language.
- Chinese uses `zh-CN` and `zh-TW`. Traditional-script requests and Hong Kong or Macao locales select Traditional Chinese unless Simplified is explicitly requested.
- The importer validates numbered and sequential string and integer arguments, preserves literal percent signs and supports Android plural quantities. The current English rule-count messages use separate singular and plural resource identifiers. The runtime selects the form with `intl` and inserts user-provided arguments once. Entries with damaged placeholders are omitted.

## Rebuild from IReader

The importer reads the [IReader Compose resource directory](https://github.com/IReaderorg/IReader/tree/1773288d520e6e45fbd0f71abe347c12f1f5a4a8/i18n/src/commonMain/composeResources) in a sibling checkout. It uses the Python standard library, performs no network requests and never changes the original project. The bundled [notice](../app/assets/l10n/NOTICE.txt) and [Apache 2.0 license](../app/assets/l10n/LICENSE.txt) identify the source, contributors and conversion. The app registers them with Flutter’s license registry.

Run from the project root.

```sh
python -B tool/l10n/test_import.py
python -B tool/l10n/import_catalog.py --source ../IReader
python -B tool/l10n/import_catalog.py --source ../IReader --check
cd app
flutter test --no-pub test/l10n
dart analyze lib/l10n test/l10n
```

Add messages to `tool/l10n/catalog.json` using the exact upstream XML identifiers. For formatted text, include the ordered argument names. An optional `english` field on a plain label may adjust capitalization or a trailing period or colon to fit the host screen. The importer rejects other wording changes and preserves the original translations. The welcome sentence has one special case. Its single IReader name becomes an app-name argument, so each supported language can welcome users to NextReader in its own word order. The importer derives their types from English. It checks the Apache license, writes changed files through a staging file and reports obsolete catalogs. When deliberately changing the upstream revision, update its reference in the importer and review the resulting resource diff and attribution. Keep generated catalogs and `catalog.g.dart` together in the same milestone.
