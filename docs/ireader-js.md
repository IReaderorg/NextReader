# IReader Kotlin/JS source bundles

NextReader's isolated worker can load a selected source from an IReader JavaScript bundle. It supports the generated `SourceBridge` interface for browsing, search, book details, chapter lists and plain chapter text. APK and JAR extensions still require a different runtime. Finding a source in IReader's Android catalog does not guarantee a JavaScript build exists.

## Catalog and identity

Read `js/js-index.min.json` or `js/js-index.json` from the repository's `repov2` branch. Resolve a relative `file` beside the index. For example, `sources-bundle.js` resolves to `js/sources-bundle.js`. Multiple entries can share one bundle. Select the initializer from the exact reviewed entry and bind user consent to the source ID, initializer and bundle content. No metadata field grants access to an origin.

Keep the catalog's 64-bit integer ID as a decimal string throughout execution. JavaScript numbers can round large IDs. The generated initializer and the underlying native extension can use different IDs for the same named provider. A matching title or native ID does not authorize a library migration.

The worker accepts an optional `initFunction` on a version 1 `run` frame. Omitting it preserves the [LNReader interface](js-runtime.md). Explicit null is invalid. The IReader adapter accepts a canonical positive signed 64-bit decimal ID and a name matching `^init[A-Za-z_][A-Za-z0-9_]{0,123}$`. It looks up a function as an own property of the UMD export or global object. It never treats an initializer name as executable code. Registration must synchronously return an object with `registered: true` and a string `id` matching the approved catalog ID, before the worker services any queued fetches.

An offline synthetic example uses this single frame.

```json
{
  "v": 1,
  "type": "run",
  "id": "7700123456789012345",
  "initFunction": "initHarbour",
  "script": "globalThis.initHarbour=()=>({id:'7700123456789012345',registered:true});globalThis.SourceBridge={search:async(id,q,n)=>JSON.stringify({mangas:[{key:'item/'+n,title:q}],hasNextPage:false})};",
  "origins": [],
  "operation": {"kind": "search", "term": "Harbour", "page": 1}
}
```

## Bridge mapping

Native callers use `execute_ireader(plugin, init_function, operation, limits, cancellation, broker)`. All bridge methods resolve to JSON strings. Source keys and query values travel as data. A single operation shares one worker context and one request budget.

| Operation | SourceBridge methods | Result |
| --- | --- | --- |
| Popular or latest | `getPopular(id, page)` or `getLatest(id, page)` | Books from the page's `mangas` |
| Search | `search(id, term, page)` | Books with title, key and optional cover |
| Novel | `getBookDetails(id, bookJson)`, then `getChapters(id, detailsJson)` | Title, key, author, description, cover and chapters in provider order |
| Chapter | `getContentText(id, chapterJson)` | Plain paragraphs escaped into inert HTML for the shared chapter reader |

The initial book object has a key and an empty title. The chapter object has a key and an empty name. Both provide the required IReader model fields when only an opaque key is available. Unknown chapter numbers such as `-1` become absent. The shared result contract omits `hasNextPage`, images and other non-text pages, genre and status metadata. An empty text result fails. A provider can catch internal failures and return an empty list, so an empty listing alone cannot prove a site is working.

## Transport and limits

The self-contained bundles include Kotlin, Ktor and Ksoup. HTML parsing takes place in the bundled parser. NextReader adds no browser document, WebView, dynamic module loader, process API, file access, cookies or direct socket access. The worker supplies the Ktor features exercised by the bridge, including UTF-8 byte views, filtered headers, abort state and a single response reader returning at most 32 KiB per chunk. UTF-8 decoding expects complete, valid byte sequences. Streaming text decoding, arbitrary binary response bodies, other charsets, web challenges, WebSockets and browser storage remain unsupported.

The [worker limits](js-runtime.md#limits) also apply here. The defaults include a 3 MiB source, a 32 MiB QuickJS heap, a 512 KiB JS stack, 12 seconds per operation, 12 broker requests and 2 MiB per result. A provider that fetches one request per chapter-list page can exceed the same operation's network budget. Every request still passes the host's exact approved HTTPS origin checks. A denied origin, cancellation or transport budget failure ends the operation even if provider code tries to catch it.

Kotlin coroutine dispatch uses at most 128 pending timeout callbacks. Only functions are accepted. Callback execution consumes the same budget of 4,096 jobs as promises. Idle waits check cancellation and the monotonic operation deadline at intervals of at most 5 ms, subject to operating system scheduling. The process supervisor still enforces the external deadline. The adapter accepts up to 500 books, 10,000 chapters and 10,000 text fragments per chapter.

## Verification and limits of evidence

The reference was the local IReader extensions checkout. The `origin/repov2` snapshot had a single JS entry, FreeWebNovel. The index Git blob was `041fd6be52f88733d3aab53ba33a711a73c8af8a` and the matching bundle blob was `88389a8c9a01d5a02cd2573c23e9792d0b31ab03`. The Kotlin bridge, generated registration, Webpack export footer and bundle were inspected as text. The published script was never executed. This verifies the interface against that snapshot. Live provider behavior, actual plugin latency and phone memory usage remain unverified.

Run the following commands after dependency setup.

```powershell
cargo test --manifest-path engine/js_runtime/Cargo.toml --locked --offline --jobs 2
cargo test --manifest-path engine/js_host/Cargo.toml --locked --offline --jobs 2
```

All executable fixtures are synthetic and use in-memory brokers. They cover exact numeric identity, the UMD and global entry points, UTF-8 across chunk boundaries, escaped text, consent, invalid output, cancellation, timers, a generated bundle with 10,800 functions, and framed worker operations alongside the LNReader regressions.
