# Text replacements, glossary and chapter translation

## Local reading

Open **More → Text & translation** for global rules. Open **Text & translation** from the reader menu to manage that book’s exceptions.

- **Text replacements** use literal text. Matching ignores case unless **Match case** is enabled. Leave the replacement empty to remove a phrase. Reorder entries from their menus. Enabled rules run top to bottom, first global, then book-specific. A book rule supersedes a global rule with the same search term and case mode. Later rules can match earlier substitutions.
- **Glossary** stores a term, preferred translation, category and optional notes. Search, edit, disable or remove entries by scope. Glossary substitution runs after the reading rules and only when translating with **Use glossary** enabled. The longest matching term wins and each match is replaced once. The translation engine may still translate the resulting phrase.
- Edits change a copy of the chapter. The library’s original text remains intact. If local rules are damaged or exceed the expansion limit, reading falls back to the original text.

The settings store keeps a single versioned preference with up to 512 entries. It stores your terms, notes, server origin and language choices in normal application storage. Avoid adding secrets to entries or notes. Changes use a single writer. Resetting unreadable settings requires confirmation.

## Translate a chapter

Choose **Translation server** and enter a trusted [LibreTranslate-compatible endpoint](https://docs.libretranslate.com/api/operations/translate/). An HTTPS origin with an optional port and optional `/translate` path is accepted. A service on the same device can also use `http://127.0.0.1:5000` or `http://[::1]:5000` when device policy permits. Loopback on a phone points to that phone. HTTPS is required to reach a different machine.

Choose a source language code or `auto`, then a target code such as `en`. Language support depends on the server. Saving settings does not contact it.

On Android or Windows, open the chapter translation sheet. Check the displayed origin and language direction. Enter an API key there only if your server requires one. Press **Translate** to send this chapter. The server receives the prepared text, language pair and optional key and may keep them. Book metadata, other chapters and glossary notes are excluded. The client refuses redirects and does not surface raw server errors.

Text, translated results and keys stay out of the translation preferences. The field retains the key in memory for a possible retry during the current request. Changing servers clears it. Closing the sheet cancels outstanding work. Cancellation cannot recall data already received by the server.

### Limits and recovery

- Reading rules accept at most 2,000,000 UTF-16 code units of text. Translation accepts up to 500,000 after preparation, also checked before preparation.
- The worker preserves paragraph separators, avoids cutting surrogate pairs and groups up to 32 fragments or 2,000 UTF-16 code units per request. A chapter has at most 256 requests.
- Each request times out after 40 seconds. The client enforces a 256 KiB response limit while streaming. Total output is bounded at 2,000,000 UTF-16 code units.
- Requests run one at a time. **Retry** resumes at the failed batch. Changing the glossary choice or server starts a new request. Partial results are never applied to the book.

### Saved translations

The reader and translation queue save completed translations in the library database. Reopening a chapter checks its original text against the saved fingerprint before showing a translation. Editing a reading rule leaves the original chapter unchanged. The native app and Windows-backed web app can read fingerprints saved by either older client.

**Saved translations** lists the chapter, language pair and text length. You can delete a translation there. Removing a book also removes its saved translations. A [library backup](backup.md) includes translations and their language settings. Keep backups private because the text is unencrypted.

During an upgrade, the engine checks legacy files in `translations/<book-id>/<chapter-index>.json`. It imports matching entries in a transaction and checks the original files again before removing the imported copies. It leaves malformed, stale or unrelated files alone. A brand-new library ignores preexisting translation folders to avoid reusing another library's IDs.

The importer accepts up to 100,000 directory entries and 512 MiB of data, with up to 2 MiB of text plus 16 KiB of JSON per file. Exceeding the aggregate limit or losing read access interrupts the import and preserves the files for a retry. A successful import records completion so leftover files cannot bring back a deleted translation.

## Integration and tests

`app/lib/features/translation/translation.dart` owns the provider and settings bindings. Pass original text to `applyReadingRules` and `showChapterTranslation` independently. Listen to `readingRulesChanged` for edits. A null translation result leaves the current display intact. Discard stale results after chapter changes.

Run from `app` with `flutter test --no-pub test/translation test/sources/catalog_test.dart test/sources/port_http_test.dart`. Tests use in-process clients, local preference fixtures and disposable text. They do not require a server or token.
