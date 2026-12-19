# Text replacements, glossary and chapter translation

## Local reading

Open **More → Text & translation** for global rules. Open **Text & translation** from the reader menu to manage that book’s exceptions.

When editing from a book, choose **All books** or **This book**. An enabled book rule overrides a global rule with the same kind, search term, case mode and pattern mode. Disabling the book rule lets the global rule apply again. Rust prepares a copy of the original text in this order.

1. **Content filters** remove any line containing matching text. Turn on **Regular expression** to use a pattern. For example, `^Advertisement$` removes a line containing exactly that word. When a filter removes lines, the engine trims the remaining text and collapses runs of three or more line breaks to two.
2. **Text replacements** run top to bottom, first global, then book-specific. Reorder them from their menus. Matching ignores case unless **Match case** is enabled. Both fields are literal text. An empty replacement removes a phrase. Later rules can match earlier substitutions.
3. **Glossary** applies only when translating with **Use glossary** enabled. The longest term at each matching position wins. The glossary runs once, so a term it inserts cannot trigger another glossary entry. The translation service may still translate the result.

Edits leave the original chapter intact. Reading and playback fall back to the original if preparation fails. Translation stops before submitting a failed preparation to the provider.

## Compatibility and recovery

SQLite schema 17 moves the old `translation.settings.v1` preference into ordered rules and device-local server settings. The upgrade accepts the older `flutter.` prefix, keeps valid entries beside damaged ones and skips rules whose book no longer exists. Partially unreadable data can remain in the local import record for recovery. Removing a book also removes its scoped rules.

Filters use Rust regular expressions. Common shorthand classes such as `\d` and `\w` and word boundaries retain the earlier ASCII-oriented matching behavior. Lookarounds and backreferences are unsupported. The upgrade preserves otherwise valid unsupported patterns as disabled filters. If the imported patterns together exceed the compilation budget, the newly imported regex filters stay disabled. Edit or remove them in **Content filters**. A new or changed pattern must compile before it can be saved.

Rules and server settings share a revision. If another window saves first, copy any draft text you need before closing the editor, review the current settings and retry. If settings cannot load, try **Retry** first. Confirming **Reset settings** clears local replacements, filters, glossary entries and server settings. Books and saved translations remain intact.

[Library backups](backup.md#reading-rules) include terms and notes. **Sync glossaries** separately uploads glossary terms, notes and book titles to your community account. Avoid placing secrets in these fields.

## Translate a chapter

Choose **Translation server** and enter a trusted HTTPS origin with an optional port. You can include the provider’s exact path or let the app add it.

| Provider | Path | Additional settings |
| --- | --- | --- |
| LibreTranslate | `/translate` | Source and target language |
| OpenAI-compatible | `/v1/chat/completions` | Model required, custom instructions optional |
| DeepL | `/v2/translate` | Source and target language |

Omit credentials, query strings and fragments from the URL. A service on the same device can also use `http://127.0.0.1:5000` or `http://[::1]:5000` when device policy permits. Loopback on a phone points to that phone. The web client also depends on the provider allowing requests from the browser.

Choose a source language code or `auto`, then a target code such as `en`. Language support depends on the server. Saving settings does not contact it.

Open the chapter translation sheet. Check the displayed origin and language direction. Enter an API key there only if your server requires one. Press **Translate** to send this chapter. The provider receives the prepared text, language choices and optional key. OpenAI-compatible servers also receive the model and instructions. The provider may retain this information. A single-chapter request excludes book metadata, other chapters and glossary notes.

Text, translated results and keys stay out of the translation preferences. The field retains the key in memory for a possible retry during the current request. Changing servers clears it. Closing the sheet cancels outstanding work. Cancellation cannot recall data already received by the server.

### Limits and recovery

- A library holds up to 512 rules across all kinds and scopes. Source text is limited to 256 UTF-16 code units, regular expressions to 128, and targets and notes to 512 each.
- Reading rules accept at most 2,000,000 UTF-16 code units of input and enforce that limit on intermediate and final replacements. Translation accepts up to 500,000 before and after preparation.
- The engine limits compiled filters to 256 KiB per expression and 2 MiB for the set, with a nesting limit of 64. It also limits cumulative matching work across the chapter. A large chapter can exhaust that budget even when every rule is individually valid. Simplify patterns or disable some rules and retry.
- The worker preserves paragraph separators, avoids cutting surrogate pairs and groups up to 32 fragments or 2,000 UTF-16 code units per request. A chapter has at most 256 requests.
- Each request times out after 40 seconds. The client enforces a 256 KiB response limit while streaming. Total output is bounded at 2,000,000 UTF-16 code units.
- Requests run one at a time. **Retry** resumes at the failed batch. Changing the glossary choice or server starts a new request. Partial results are never applied to the book.

### Saved translations

The reader and translation queue save completed translations in the library database. Reopening a chapter checks its original text against the saved fingerprint before showing a translation. Editing a reading rule leaves the original chapter unchanged. The native app and Windows-backed web app can read fingerprints saved by either older client.

**Saved translations** lists the chapter, language pair and text length. You can delete a translation there. Removing a book also removes its saved translations. A [library backup](backup.md) includes translations and their language settings. Keep backups private because the text is unencrypted.

During an upgrade, the engine checks legacy files in `translations/<book-id>/<chapter-index>.json`. It imports matching entries in a transaction and checks the original files again before removing the imported copies. It leaves malformed, stale or unrelated files alone. A brand-new library ignores preexisting translation folders to avoid reusing another library's IDs.

The importer accepts up to 100,000 directory entries and 512 MiB of data, with up to 2 MiB of text plus 16 KiB of JSON per file. Exceeding the aggregate limit or losing read access interrupts the import and preserves the files for a retry. A successful import records completion so leftover files cannot bring back a deleted translation.

## Integration and tests

`app/lib/features/translation/translation.dart` binds the provider and settings repository. The reader uses `PreparedChapterReader.readPrepared` to load the original chapter and optional display text from one snapshot. Playback and translation can pass original text to the same Rust processor through `prepare_text`. Keep the original for saved translation fingerprints. Listen to `readingRulesChanged` for edits and discard late results after chapter changes. See the [server methods](web-server.md#reading-rules-and-translation-settings).

From `engine`, run `cargo test --locked --test reading_rules --test reading_rule_backup` for storage, migration and restore, and `cargo test --locked --lib reading_rules` for matching. From `app`, run `flutter test --no-pub test/translation` for the editor and provider workflows. These tests use synthetic data and require no live provider credentials.
