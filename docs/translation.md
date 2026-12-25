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

[Library backups](backup.md#reading-rules) include terms and notes. **Sync glossaries** asks for approval to upload all terms, including disabled ones, notes and book titles as [private entries on the selected project](community.md#what-leaves-this-library). A retry updates matching entries and preserves local edits. Avoid placing secrets in these fields.

## Translate a chapter

Choose **Translation server** and enter a trusted HTTPS origin with an optional port. You can include the provider’s exact path or let the app add it.

| Provider | Path | Additional settings |
| --- | --- | --- |
| LibreTranslate | `/translate` | Source and target language |
| OpenAI-compatible | `/v1/chat/completions` | Model required, custom instructions optional |
| DeepL | `/v2/translate` | Source and target language |

The provider picker also includes Ollama, Google Translate, Hugging Face,
OpenAI, OpenRouter, DeepSeek, NVIDIA, Claude and Gemini. Android device
models depend on build and device support. Model and endpoint choices
stay on this device. Refreshing a model list is a separate action. A
provider key can be entered in the native client. Plain HTTP Ollama on a
private IPv4 address is limited to port 11434 without credentials or
redirects. Use it only on a trusted network.

Omit credentials, query strings and fragments from the URL. A service on the same device can also use `http://127.0.0.1:5000` or `http://[::1]:5000` when device policy permits. The Rust engine contacts the provider directly. In the browser, loopback points to the Windows computer running NextReader. In the native phone app it points to the phone.

Choose a source language code or `auto`, then a target code such as `en`. Language support depends on the server. Saving settings does not contact it.

Open the chapter translation sheet. Check the displayed origin and language direction. Enter an API key there only if your server requires one. Press **Translate** to send this chapter. The provider receives the prepared text, language choices and optional key. OpenAI-compatible servers also receive the model and instructions. The provider may retain this information. A single-chapter request excludes book metadata, other chapters and glossary notes.

Text, translated results and keys stay out of the translation preferences. The field retains the key in memory for a possible retry during the current request. Changing servers clears it. Closing the sheet cancels an active foreground request. Cancellation cannot recall data already received by the provider. The listening player can also request a translation for playback. That result stays in memory.

### Queue several chapters

On the book page, long-press a chapter, select the other downloaded chapters and choose **Translate**. Check the chapter count, language direction, server and glossary choice before confirming. You can also choose **Queue** from the reader’s translation sheet. Closing the sheet after approval leaves the background queue running.

Open **View queue** from the confirmation or **Text & translation → Saved translations & queue**. **Pause** stops background work after the current batch. **Resume** continues it. **Cancel** stops one chapter. **Clear** removes inactive jobs across all books and discards their partial results. It keeps saved translations and tasks marked as interrupted in another session.

After a restart, check whether a translation is still running in another session. Choose **Retry** to take over an interrupted task or **Remove** to discard it. Review the server and re-enter a key if the provider requires one. The engine can reuse confirmed batches while the original text, reading rules and provider settings still match. If the provider accepted the last batch before the connection failed, retrying it could incur a second charge. Background progress is stored locally as unencrypted text and excluded from portable backups.

### Limits and recovery

- A library holds up to 512 rules across all kinds and scopes. Source text is limited to 256 UTF-16 code units, regular expressions to 128, and targets and notes to 512 each.
- Reading rules accept at most 2,000,000 UTF-16 code units of input and enforce that limit on intermediate and final replacements. Translation accepts up to 500,000 before and after preparation.
- The engine limits compiled filters to 256 KiB per expression and 2 MiB for the set, with a nesting limit of 64. It also limits cumulative matching work across the chapter. A large chapter can exhaust that budget even when every rule is individually valid. Simplify patterns or disable some rules and retry.
- The worker preserves paragraph separators, avoids cutting surrogate pairs and groups up to 32 fragments or 2,000 UTF-16 code units per request. A chapter has at most 256 requests.
- Each request times out after 40 seconds. The engine enforces a 256 KiB decoded response limit while streaming. Total output is bounded at 2,000,000 UTF-16 code units. A saved translation can contain at most 2 MiB of UTF-8 text.
- A library holds up to 256 tasks, including completed entries. A background selection can contain up to 32 MiB of original and previously translated text combined. Try fewer chapters or clear finished tasks if the selection does not fit.
- The engine runs one foreground and one background job at a time per library. **Retry** resumes at the first unconfirmed batch. Changing the glossary choice or server starts a new request. Partial results are never applied to the book.

### Saved translations

If you edit a translation while a replacement is running, your edit stays
in the library. A late reply cannot replace it. Some interrupted jobs
from older versions lack a record of the text they would replace. If
**Retry** reports a change, check that the other session has stopped,
remove that job, review the saved translation and start a new request
only if you still want to replace it. A new request can incur a charge.

The queue saves completed translations. Foreground chapter translations
are saved by default. Turn off **Save this translation** to preview a result
without replacing a saved copy. Leaving the chapter discards the preview.
The glossary switch defaults on and can be changed per request.

After enabling next-chapter translation in the reader, review and select
the named downloaded chapter before pressing **Translate**. It uses the
same provider, language choices and key. Only the successful foreground
save can enqueue that chapter. Stale or occupied chapters are skipped.
A separate sharing choice applies only to the reviewed foreground result.

Reopening a chapter checks its original text against the saved fingerprint before showing a translation. Editing a reading rule leaves the original chapter unchanged. The native app and Windows-backed web app can read fingerprints saved by either older client.

Open **Reader Settings → General** to enable **Bilingual Mode**. It pairs each original paragraph with its translation and keeps any extra paragraphs. **Show saved translations when advancing** opens the next chapter with its matching saved translation. With this setting off, use **Show translation** in the reader menu. Neither setting contacts a provider.

**Saved translations** lists the chapter, language pair and text length. You can delete a translation there. Removing a book also removes its saved translations. A [library backup](backup.md) includes translations and their language settings. Keep backups private because the text is unencrypted.

During an upgrade, the engine checks legacy files in `translations/<book-id>/<chapter-index>.json`. It imports matching entries in a transaction and checks the original files again before removing the imported copies. It leaves malformed, stale or unrelated files alone. A brand-new library ignores preexisting translation folders to avoid reusing another library's IDs.

The importer accepts up to 100,000 directory entries and 512 MiB of data, with up to 2 MiB of text plus 16 KiB of JSON per file. Exceeding the aggregate limit or losing read access interrupts the import and preserves the files for a retry. A successful import records completion so leftover files cannot bring back a deleted translation.

## Integration and tests

`app/lib/features/translation/translation.dart` connects the approval sheet and queue to the [translation engine](translation-engine.md) through `TranslationService`. The reader uses `PreparedChapterReader.readPrepared` to load the original chapter and optional display text from one snapshot. Playback can pass original text to the same Rust processor through `prepare_text`. Keep the original for saved translation fingerprints. Listen to `readingRulesChanged` for edits and discard late results after chapter changes. See the [server methods](web-server.md#reading-rules-and-translation-settings).

From `engine`, run `cargo test --locked --test reading_rules --test reading_rule_backup` for storage, migration and restore, and `cargo test --locked --lib reading_rules` for matching. From `app`, run `flutter test --no-pub test/translation` for the editor, reader, approval sheets, queue and native adapter. These tests use synthetic books and a loopback provider. They require no live credentials.
