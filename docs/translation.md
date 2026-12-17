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

This implementation covers literal replacements and a user-selected LibreTranslate server. Legacy regex filters, rule import/export, cloud dictionaries, other providers, automatic translation queues, persistent translated chapters and web translation are outside this implementation.

## Integration and tests

`app/lib/features/translation/translation.dart` owns the provider and settings bindings. Pass original text to `applyReadingRules` and `showChapterTranslation` independently. Listen to `readingRulesChanged` for edits. A null translation result leaves the current display intact. Discard stale results after chapter changes.

Run from `app` with `flutter test --no-pub test/translation test/sources/catalog_test.dart test/sources/port_http_test.dart`. Tests use in-process clients, local preference fixtures and disposable text. They do not require a server or token.
