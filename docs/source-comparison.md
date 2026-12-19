# Comparing sources

Choose **Compare sources** from a library book’s menu or the comparison button on a source’s book details page. Opening the comparison sends the displayed title to each visible, enabled source that supports search. Change the title and submit to search again. **Cancel** stops queued work and discards late results. Changing source access clears the comparison and requires a fresh search.

## Reading the results

Rust searches the first page from each selected source and keeps one candidate. A normalized exact match ranks first, followed by a title contained in the other title, then by overlap between distinct words. The first result wins a tie. A source may return a loosely related title, so open the card to check its details before saving.

Rows are ordered by chapter count, then title similarity. The badge compares the count with the copy you opened. The latest title comes from the last distinct chapter key in the source’s own order. Comparing leaves the library and reading progress unchanged.

- An empty search or a page without usable book keys and titles contributes no card.
- A failed search or a disabled, removed or replaced installation appears under **Unavailable sources**. The engine checks the selected source ID and SHA-256 digest so a replacement cannot inherit a pending query.
- If only the chapter list fails, the matched book remains available to open. An unknown count has an error badge. A successfully loaded empty list has a count of zero.

## Limits and verification

Each comparison accepts up to 128 distinct installations and a title of up to 4,096 UTF-8 bytes. The engine allows three active comparisons with up to three workers each. Each worker considers a search page of up to 4,096 books, then reads up to 100 chapter pages for the winner. Chapter keys are deduplicated within a budget of 10,000 distinct keys and 8 MiB of key data. An exceeded chapter budget produces an unknown count so a partial list cannot outrank a complete one.

Native Flutter and the local server share the engine operation. The host can request WebView verification for an approved origin. Only the matching pending request can resume. A declined request leaves the other sources running. Each search and each details lookup, including its chapter pages, allows up to three verification attempts. Tokens expire after three minutes without polling. A native HTTP request already in flight can finish before the worker exits.

## Focused tests

From the repository root, build the existing synthetic fixture and run the engine and widget checks.

```powershell
Push-Location engine
cargo build --locked --manifest-path source_examples/fixture_novel/Cargo.toml --target wasm32-unknown-unknown --release
cargo test --locked -p nextreader_engine --lib source_comparison
cargo test --locked -p nextreader_engine --test source_comparison
Pop-Location
./tool/dev.ps1 test -TestPath test/sources/source_comparison_test.dart
```

The fixture runs through the compiled WASM host against a temporary loopback HTTP server. Only the test host permits loopback source requests. No external novel sites or real library records are required.
