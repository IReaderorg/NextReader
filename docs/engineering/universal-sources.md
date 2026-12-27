# Universal sources and the shared factory

[Execution order](productivity-roadmap.md#execution-order) · [Current ABI and checks](source-compatibility.md) · [Source CLI](source-cli.md) · [Workflow inventory](workflow-inventory.md) · [UI checks](ireader-screen-coverage.md#sources-details-and-chapters)

This is the implementation and verification plan for phases 11, 14–16, 20 and 22–29. **Keep the shipping catalog unchanged.** Work in the Omnira host and the separate `nextreader-sources` SDK, factory and build tools. Keep explicitly authorized ports in isolated trials until real in-app acceptance. Read the [shared migration reference](../../../nextreader-sources/MIGRATIONS.md) before revisiting an extension. No hardcoded sites, public index changes or publication. Read IReader and its `source-api` as a reference only.

## Baseline and compatibility

The v1 host accepts exported WebAssembly entry points with tagged JSON. Existing guests use the `Source` trait, listings, filters, search, details, chapter lists and content. The external SDK already has a simple HTML helper. The v1 response can include `ImageUrl`, but inspecting output alone misses losses in aggregation, persistence and display. The index builder can publish a separate PNG and an optional `icon_url`. Installation and presentation still need end-to-end checks.

| Existing module | Local locked release build (bytes) | Packaged WASM (bytes) | Separate PNG (bytes) |
| --- | ---: | ---: | ---: |
| Test Source | 117,016 | 101,682 | — |
| FreeWebNovel | 150,718 | 129,211 | 30,512 |

These are separate baselines. Packaged sizes are from the locally available repository revision `2b97c283c3f4`. Compare identical compiler, optimizer and packaging steps before attributing any improvement. Track raw WASM, optimized WASM, actual compressed transfer, index and icon costs separately. Preserve the digest of the installed bytes.

## Measured migration

The original pair at `4709ab3` built with the standalone SDK at `6a61549` before the optional factory at `436939a`. Test Source moved in `56ef198`, then FreeWebNovel in `10f101c`. Both retain their v1 IDs and normal actions. The [controlled comparisons](source-compatibility.md#repeat-the-checks) run the original and replacement on the same inputs and exercise upgrade, reopen and rollback with linked reader data. No repository was published.

| Existing guest | Release WASM bytes | Optimized bytes | Gzip bytes |
| --- | ---: | ---: | ---: |
| Test Source, original → direct SDK → migrated | 117,016 → 116,696 → 116,737 | 101,421 → 101,514 → 101,552 | 45,074 → 44,953 → 44,892 |
| FreeWebNovel, original → direct SDK → migrated | 150,718 → 150,262 → 162,087 | 128,997 → 128,673 → 138,648 | 55,067 → 55,083 → 58,479 |

At `9052e8a` the build remaps local paths, folds duplicate code and verifies both packages before upload. Two independent directories produced identical bytes for all seven files. Test Source now measures 116,673 raw, 101,070 optimized and 44,359 gzipped bytes. FreeWebNovel measures 162,007, 138,156 and 57,837 respectively. Together this saves 1,175 compressed bytes over the first migrations. FreeWebNovel still costs 2,770 compressed bytes more than its original with the new page parser. Gzip is optional. Verify the digest after decompression. The test index was 1,234 bytes with its longer base URL. The separate icon stayed at 30,512 bytes.

## What to reuse from IReader

The read-only `source-api` reference at `1773288d520e` splits a family of sites into listing and search, detail, chapter list and content fetchers in `SourceFactory.kt`. Pre-fetched pages share the same parsing rules. Reuse that separation. Name the two chapter orders explicitly. The original factory reverses document order when its reverse flag is false, while the existing Rust helper reverses only on request. Test the final order and pagination across pages before adopting either default.

`CatalogSource.kt`, `HttpSource.kt`, `simple/ChapterContent.kt` and `model/Page.kt` distinguish catalog types, optional capabilities, ordered prose and images, deferred pages, movie links and subtitles. Keep existing source identifiers stable when a display name changes. The current external template ignores its chapter page argument. Exercise the next URL, last page and repeated-page refusal. Keep rules and selectors specific to any one site outside the app.

## Delivery order

Follow the [active implementation order](productivity-roadmap.md#universal-source-implementation-order) for S1–S12 and E1–E3. The six steps below retain the original migration requirements and acceptance criteria.

1. **Keep old sources working.** Pin the unmodified v1 binaries, imports, request tags, Rust trait implementations, struct construction, existing IDs and keys. Exercise old guest on new host, ordinary updated guest on old host, missing optional data, malformed declarations, unsupported required features and rollback. Preserve working installations, grants, library links, offline data, notes, history and progress. Never infer authority from a label or icon.
2. **Separate media kind from capability.** Extend the contract additively. Model a work with stable items and ordered content. A standalone film can have a single playable item. A series can group episodes by season. Prose can contain illustrations. A comic can consist entirely of ordered pages. A source may mix kinds. Optional data must not change the required v1 memory interface, imports or existing Rust struct literals. Discover extensions before calling them. Treat legacy responses as v1. Preserve unknown identifiers, skip unsupported optional presentation and give a localized explanation for unsupported actions. Reject incompatible required versions before activation.
3. **Support images throughout.** Separate package icons, catalog covers, illustrations and ordered pages. Validate URLs, repository and image permissions, redirects, digests when provided, encoded size, dimensions, decoded pixels and types in Rust. Avoid sending credentials to unrelated origins. Bound concurrency and memory. Keep optional icons outside WASM, cache by verified identity and content, invalidate safely on replacement and render a local fallback for absent or invalid icons. Preserve the order of mixed content, page identity and offline state. A missing required page must be visible and retryable. Never mark partial content fully downloaded.
4. **Verify the SDK first, then build the optional factory and migrate both existing sources.** Follow the authoring and migration checks below before accepting either upgrade.
5. **Keep downloads small.** Keep HTTP, cookies, HTML and structured parsing, verification, image processing, caching, storage, retries and media resolution in the main Rust host. Keep site configuration and genuinely specific decisions in the module. Avoid carrying a network client, DOM, codec, image payload or duplicated general-purpose factory runtime in every WASM. Measure stripped releases with and without the optimizer, record changes to the host binary and memory, and check runtime behavior after optimization. Require comparable, repeatable savings before adopting a size optimization. Keep offline locked builds and the old artifact format available.
6. **Run through the whole app.** Use the same Rust operation for native, Windows server and useful CLI workflows. Regenerate bridge changes once under one owner. Exercise source inventory, inspect, install or upgrade, filter, browse, search, add, resolve, resume, download when supported, offline reopen, clear cache, revoke grants and roll back. Match source icons in list and detail screens. New capability badges and actions must reflect actual host support. Preserve the reading path for older modules and test with limited memory and rapid navigation.

## SDK and factory migration

The migration baseline for app consumers is the upstream SDK at `5c60a27de8ae2f2f45df6fae116d573d44a51d3c` in `IReaderorg/nextreader-sources`. New optional guest declarations live only in that repository. The app, host and isolated fixture retain the existing locked legacy SDK until the deferred drift review, immutable revision selection for the expanded SDK, both lock updates and single-checkout build gates can run together. Keep host validation independent of guest helpers and never copy changes into the mirror. No release or cutover is implied.

1. **Standalone SDK first.** Document and test the versioned public types, capabilities, host operations, errors, cancellation and extension rules. Build both current sources directly against the updated SDK without a factory dependency. Every supported operation must be available to custom implementations through the SDK alone. Keep the same ABI, registration and host permission checks for every authoring style.
2. **Completely optional factory.** Support configuration alone, any mix of defaults and custom code, or a direct SDK implementation. Allow each default to be replaced independently or bypassed entirely, including metadata, capability declarations, requests, permitted headers, settings, authentication flows, HTML and JSON parsing, reader-supplied pages, listing, search, filters, pagination, details, chapter order, content, images, media resolution and error mapping. Keep shared helpers callable independently. Test that an override replaces its default exactly once, leaves other defaults intact and can delegate to them explicitly. Validate selectors, keys and permissions before packaging. Host security and resource limits always apply.
3. **Migrate Test Source and FreeWebNovel individually in `nextreader-sources`.** Retain each original binary and capture its observable behavior first. Use the factory for shared behavior and overrides for site-specific rules. Compare compiled originals and replacements on identical controlled HTTP responses, including failure cases. Check every supported operation, stable source, work and chapter keys, ordering, pagination, content and package sizes. Verify upgrade, restart and rollback with existing grants, library links, progress, history, notes and offline files intact. Resolve differences before accepting each migration. Keep the direct SDK compile check independent of both migrated packages. Add no sources or registrations.

## Reader-controlled WebView actions

Reference images 20–21 inform the linked-book globe and fetch menu. A tap requests the saved HTTPS address once using the app’s configured client identity. The request has no browser credentials, redirects or query parameters. Rust keeps a sanitized copy of at most 1 MiB. Android renders escaped text in a network-disabled WebView. The server UI, including WebView2, renders the same paragraphs. Interactive verification stays in the separate [checked browser flow](source-compatibility.md#browser-handoff-compatibility). A live page, protected page or sign-in form cannot be imported through this preview.

The reader has three minutes to choose an advertised parser and approve one update. Preparation runs offline. The source, grant, book, local headings, document and action must still match. Cancel discards the review. Details preserve omitted fields. A complete list appends unseen chapters without overwriting existing headings or downloading chapter bodies. FreeWebNovel advertises details only. Test Source retains its original offline catalog.

- Show loading progress, the current origin and a single fetch menu. Offer **Fetch Book Details**, **Fetch All Chapters** and **Cancel** for the selected book when supported. Cancellation and closing the window leave the library unchanged.
- Only after a reader requests the operation, pass the bounded, accessible page to the existing parser for that source, book, origin and active session. Use the same selectors and ordering rules as ordinary source operations. A verification or sign-in page is never book data. Do not copy a browser profile, store page HTML in diagnostic output or grant broader access.
- Reject a changed page, stale permission, unsupported parser, redirected origin or incomplete chapter list. Recheck the selected book before applying an update. Preserve known chapters, progress, notes and offline files on failure. Show retry or an explanation when the platform cannot supply the page. A paginated source must reach a valid end before reporting all chapters fetched.
- Test authorized synthetic pages, blocked pages, missing markup, repeated pages, cancellation, stale responses, revoked origins and relaunch. Check native Android and Windows WebView2 separately. A remote browser or CLI cannot stand in for the user's interactive WebView.

## Acceptance examples

| Input | Check |
| --- | --- |
| Existing v1 novel and illustrated chapter | All previous actions and stored identifiers work. Mixed text and image segments retain order across download and reopen. |
| Manga, manhua and other sequential art | Distinct kinds share page handling. Preserve ordered pages, orientation or reading direction when declared, page progress, missing-page retry and offline reopening. |
| Movie and serialized video | Distinguish a film from seasons and episodes. Resolve bounded media choices, quality, expiry and subtitle metadata where provided. Do not retain temporary access tokens as identity. Verify refusal or renewal on expiry. A descriptor alone cannot establish playback. |
| Mixed or future kind | Keep stable opaque identifiers and usable supported content. Skip optional unknowns. Decline an unsupported required renderer or permission without corrupting local data or pretending success. |
| Stale or untrusted response | Test revoked origins, private redirects, oversized or malformed images and payloads, duplicate items, changing installation, denied verification, offline retry and interrupted replacement. No credentials in diagnostics. |
| Existing repository and SDK | Rebuild only current package IDs. Compare lists, sizes, digests and behavior before and after. Keep the application binary free of site-specific modules and locations. |

Report contract-only, simulated media, real compiled WASM, HTTP, rendered UI, physical device and authorized provider evidence separately. Live compatibility and actual playback require their own checks. No site addition is needed to test an extensible contract.
