# Source compatibility checks

The [source platform plan](universal-sources.md) keeps these modules as compatibility fixtures while extending the SDK, host and image handling. The current source list stays unchanged.

These checks use existing compiled Rust guests. The application ships no modules or repository locations. Run the tests on controlled inputs before interpreting a successful manifest check as broader compatibility.

## SDK 0.1.3

[Omnira-sources 92f3bc71](https://github.com/IReaderorg/Omnira-sources/commit/92f3bc71815763cd502c3feb701fd045e2e0813b) passed all 12 [build and publication jobs](https://github.com/IReaderorg/Omnira-sources/actions/runs/52715198620). [Catalog 3c23d16b](https://github.com/IReaderorg/Omnira-sources/commit/3c23d16bcd70c22cf8b12a3334d45c75e4838683) raised 15 v1 and 1,514 v2 entries to v3. Of 1,761 IDs, 1,758 are now v3. Test Source v4, MangaDex v5 and CineStream v13 retain their versions and digests. IDs, grants, stages and index membership are unchanged. AniTube UA now accepts CSST through v3. Update AniTube UA before its CSST dependency if the installed version still caps CSST at v2.

The 1,737 packages and 40 icons matched the catalog digests. The four previously rejected guests now expose all 173 sections through grouped filters within the 32-section limit. Their published WASM passed local installer review and all 67 offline cases. The pinned CLI validated all 1,761 published IDs against their declared indexes. No live playback or reading claims follow from these checks.

[Source commit e191550d](https://github.com/IReaderorg/Omnira-sources/commit/e191550ded47b9373c229d5d7fd0a1f9a216f116) passed [Build and Publish Sources](https://github.com/IReaderorg/Omnira-sources/actions/runs/52703172562). The [published repository c0f0fd0a](https://github.com/IReaderorg/Omnira-sources/commit/c0f0fd0a128b2b4ca23b4ea25d59559041036282) retained all 1,761 IDs. The four indexes contain 424, 451, 441 and 445 entries for the main, English, Asian and world catalogs respectively. All 1,737 published modules and 40 icons matched their SHA-256 values. Local CLI installation review accepted 1,757 of 1,761 entries. `org.omnira.es.animejara`, `org.omnira.es.latanime`, `org.omnira.pt.anitube` and `org.omnira.tr.asyaanimeleri` failed with `invalid guest discovery schema`. Keep these results separate from live provider availability.

[The initial comparison](https://github.com/IReaderorg/Omnira-sources/actions/runs/52673331019) identified 1,721 changed packages. The manifest-only [run](https://github.com/IReaderorg/Omnira-sources/actions/runs/52685996224) was canceled to keep the compiled versions aligned. After [f6f553d3](https://github.com/IReaderorg/Omnira-sources/actions/runs/52693496632), eight more packages required v2 because a shared template changed their bytes. CineDoze, EMWBD, MediaFire Public, RaghavAnime, StreamCash, 9KMovies, SouthFreak and OnePaceTR passed strict Clippy, 73 raw and 73 optimized offline cases and compiled v2 checks. The final audit confirmed all 1,729 corrections, CineStream v13 and 31 unchanged entries.

The local locked workspace passed 3,737 native tests, strict WASM Clippy and 109 tooling tests. The CLI replayed 740 cases on raw modules and again on optimized packages across 75 crates covering 99 release identities and 13 templates. The pre-review MangaDex denial ran separately on its historical bytes. The current guest requests origin review for the same input. Extractor validation compares the declared media types in order while keeping extractor-only entries out of browsing. Release artifacts and live behavior need separate evidence.

The packaged Test Source v4 and FreeWebNovel v3 passed installation, saved-data upgrade from v3 and v2 respectively, offline reopen, rollback and artwork checks. Both historical ABI 1 guest pairs passed their separate host, upgrade and artwork checks. These comparisons preserve the original IDs.

## SDK 0.1.2

[The published package](https://crates.io/crates/omnira_source_sdk/0.1.2) matches the reviewed archive from `47c7b064` (41 files, 62,584 bytes, SHA-256 `09b56b6aaa46d293a25dd6c5a975f914f69ca556f438c66694a7bf74e33d10dc`). Formatting, strict Clippy, WASM compilation, 39 SDK tests and Cargo package verification passed. Keep the SDK version independent of ABI 1 and guest versions.

Source commit `6fbd4fc4` locks the registry dependency to `=0.1.2`. Offline Cargo metadata resolved 1,442 workspace members plus 366 independent packages. The reference pair ran in isolation on both reviewed CLI builds. Test Source v3 (13 cases) and FreeWebNovel v2 (11 cases) passed on raw and optimized WASM, with unchanged case results and grants against 0.1.1. Optimized sizes were 101,431 and 156,969 bytes (+16 and +2).

The [repair build](https://github.com/IReaderorg/Omnira-sources/actions/runs/52533474695) at `b16f96dc` closed the 81 compile failures seen with both SDK versions. It kept the prior SleepyTranslations and AnimeSama identities and distinguished their manga counterparts. Seven unsupported comic declarations now use the manga type. All 3,729 workspace tests, locked release builds, formatting and strict WASM Clippy passed. The eight build batches published 1,683 distinct IDs across four indexes at `08c65655`.

All 172 earlier IDs stayed in the root. CineStream advanced from 7 to 9. The other 171 packages changed bytes without a version increase. Preserve digest checks and require a fresh reviewed install for a conflicting version. Future updates must increment the version when the artifact changes. Packaging evidence covers no live reading or playback.

Discovery commit `66f11504` pins each compact child by relative path, length and digest. Merge `46d507a7` includes incremental publication from `8aedd9da`. All 91 local packaging and impact tests passed with compiled fixtures. A disposable full-size layout selected all 1,659 modules initially, then selected the two reference guests again and reused 1,657. Corrupting a child artifact selected it for rebuild.

All 12 jobs in the [combined workflow](https://github.com/IReaderorg/Omnira-sources/actions/runs/52537179692) passed. The [published repository](https://github.com/IReaderorg/Omnira-sources/tree/16ab865e86a1abc2a79c6d36541e7a3b65fd0a74) contains 423 root sources and 376, 441 and 443 in the English, Asian and world manga indexes. Reading the published bytes confirmed all three child lengths and SHA-256 digests, 1,683 unique IDs and a 1,659-package build manifest bound to `46d507a7`. No live playback was tested for this change.

## Optional media migration

The [migration reference](../../../Omnira-sources/MIGRATIONS.md) and [author guide](../../../Omnira-sources/AUTHORING.md#port-a-provider-in-stages) cover the provisional SDK additions. A guest requiring `source.playback_links` v1 must also declare content and resolution v1. An online playback index is independent. Older hosts reject a required unknown feature. When it is optional, offer direct tracks on unsupported hosts and never emit a deferred server they cannot resolve. A server selection must remain scoped to the reviewed source revision and part. Do not persist temporary links as identity.

Exercise direct ABI 1 builds, independently overridden factories, explicit index and server selection, extractor isolation, ordered images, live and replay rights, caption alternatives, redirect review and partial resume. Include unsupported hosts and saved data on upgrade, reopen and rollback. A fixture pass alone does not establish provider access or playback.

## Frozen novel API

The established ABI 1 novel contract is frozen. The source reference is `Omnira-sources` revision `9ada51dc6fc6b0cf203bbcad4fdc02272fca16d6` and its matching `Cargo.lock`. Only the established surface in that repository’s authoring guide is covered. This snapshot carries no release or verification claim.

Keep existing compiled guests runnable and existing Rust sources buildable without edits. Preserve `Source`, `protocol`, `export_source!`, struct literals, the original imports and wire formats, and novel listing, search, details, chapter and content behavior. Keep the factory optional, with independent overrides and delegation. Preserve source and item identity, grants, preferences, downloads and reading progress through upgrades and rollback.

The host selects the ABI 1 namespace before linking. The original `nextreader_host` imports and `nextreader_*` exports remain a single family. New guests use `omnira_host` and `omnira_*` together. Never rewrite a compiled guest, alias a source ID or carry permissions between IDs. With the preserved original pair, run `OMNIRA_TEST_RELEASE=historical-1` and `historical-2` for the corresponding raw modules, same-ID upgrades and packaged icons.

Use `OMNIRA_TEST_RELEASE=previous-to-current` for Test Source v3 → v4 and FreeWebNovel v2 → v3. Point `OMNIRA_ORIGINAL_WASM_DIR` at the prior raw modules, `OMNIRA_TEST_WASM_DIR` at their successors and `OMNIRA_TEST_REPO` at the packaged pair. The `previous` and `current` upgrade checks still require genuine Omnira v1 originals. The host's `current-only` mode runs the v4/v3 candidates without a baseline comparison.

Add features through optional, versioned capabilities. Omission retains legacy behavior. A breaking change requires a separate major contract, migration guidance and continued ABI 1 support. Before accepting changes, exercise direct SDK builds and both compiled reference guests against old and new hosts, including offline reopen and rollback. Defer bulk migrations using provisional features until their compatibility checks pass.

## Omnira 1.0 media freeze

The 1.0 interface shape is frozen for stabilization. Automated, interoperability and device acceptance are pending. Keep the public SDK in `engine/source_sdk`, with its direct API independent of `simple` and `templates`. Do not change the novel contract, WASM imports or permission meanings. Internal draft implementations may be simplified. Add future features under separately negotiated versions.

| Content v1 | Parts and selection | Rights and recovery |
| --- | --- | --- |
| Manga, manhwa, manhua | Stable chapter keys in optional volumes. Ordered image and text segments. Explicit LTR, RTL or vertical direction. Static content or reviewed `source.illustrated` headers followed by a selected chapter. | Bind individual page requests to the reviewed chapter, installation and origins. Keep image access separate from permission to save. |
| Movies, series, anime, serials | Movie, episode, special or track keys. Optional seasons. Direct or deferred renditions, languages, servers, captions and adaptive manifests. | A list is not stream consent. A changed catalog invalidates previous choices. Preserve progress by work, part, segment and media kind across renewed URLs. |
| Audiobooks and podcasts | Audio chapters or episodes. Stable IDs identify editions. Return a manifest or container for synchronized alternate audio. | A separate audio URL is a standalone playback choice. Seek, save and casting require explicit rights. |
| Provider and extractor | A provider uses an opaque `extract/<id>/<key>` locator. A separately enabled extractor receives the key and its cursor. Dedicated services also require `source.extractor_only`. | Only negotiated video delegation can continue to another extractor. Check every grant and intersect rights and expiry. Never forward credentials. An illustrated page or document must have one unambiguous result. |

The SDK crate release and CLI distribution remain separate approval decisions. Keep publication disabled. Use offline synthetic fixtures and the existing two compiled guests to demonstrate interoperability before calling the frozen surface supported in production.

## Extension lifecycle

The [standalone author workflow](source-cli.md#standalone-source-authoring) and the expanded host are unverified. The ABI 1 envelope and imports stay fixed. Preserve existing Rust literals, source and item keys, installed versions and grants. Legacy guests omit the new declaration. Typed `extensions.capabilities` accepts up to 32 unique IDs with a positive exact version and an optional required flag. Unknown optional declarations are skipped and unsupported requirements block activation. A host compatibility probe on the existing import is offline and discloses no profile state. Updated extended exports refuse to advertise mandatory features to a pre-negotiation host.

| Contract | Version | Minimum behavior and fallback |
| --- | --- | --- |
| HTTP, HTML, settings and filters | 1 | Original ABI 1 calls remain available to legacy guests. No access is acquired from a declaration. |
| HTTP envelope | 2 | Writes, cookie use and bearer use each require a matching v1 subfeature plus explicit session permission. No fallback from a denied request to the legacy transport. |
| `host.http.sse` | 1 | Requires HTTP v2 plus a temporary foreground event grant for each origin. Short anonymous event reads only. No background reconnect. |
| `host.http.websocket` | 1 | Provisional. Requires HTTP v2 and its own temporary foreground grant for the matching HTTPS origin. Anonymous `wss://` text windows only. No query, fragment, credentials, redirects or guest writes. Up to 16 messages, 16 KiB each, 64 KiB total and five seconds. |
| `source.accounts` | 1 | Public device-code configuration requires HTTP v2 and bearer v1. Keep the logged-out path available. The reader reviews the origin and scopes before starting a [device authorization](https://www.rfc-editor.org/rfc/rfc8628.html). Only a user action can complete or renew a session. No account credentials enter WASM or backups. |
| Incremental chapter updates | 1 | Optional, revision-bound cursor for public chapter keys. Retain the full refresh path for unrecognized or stale deltas. Only upsert results. |
| Utilities, preferences and discovery | 1 | Independent contracts. Preferences and discovery schemas are bounded and evaluated offline. Keep legacy settings and ordinary listings available to older readers when optional. |
| Source dependency sets (`source.dependencies`) | 1 | Required when present. Declare up to 16 unique direct dependencies in both the offline guest and the index, in the same order. Pin inclusive integer release bounds and optionally a SHA-256 digest. The reader resolves at most 32 packages from one repository, including the root. Legacy name-only entries retain their installed-package check. Older readers cannot approve a required set. |
| Dedicated extractors (`source.extractor_only`) | 1 | Require content and extractor v1. A dedicated service has no catalog, legacy page or media ads, discovery, filters or chapter updates. Install and enable separately. A catalog may still offer extraction without this role. Changing a working installation between these roles requires a different identity. |
| `host.extractor_routing` | 1 | Requires content v1. Keep explicit IDs for older readers. Select an enabled, reviewed extractor by exact HTTPS origin within declared dependencies. Prefer primary origin, then dedicated role. A single handoff rejects ties. Always reject loops. Up to four extractor steps within a 12-second lookup, with cancellation and independent review. |
| `host.extractor_choices` | 1 | Requires `host.extractor_routing` v1. A selected lookup can offer up to 16 opaque routes among 64 tracks for one part on its first and only page. Each choice binds its episode, previous hops, service key, installation and grants. Direct streams remain selectable. An eligible same-origin tie in a choices menu requires explicit selection of the exact installation. A missing, replaced or revoked installation cannot be substituted. Recheck grants on each hop. Older hosts use direct tracks or an unambiguous single handoff. |
| `host.extractor_context` | 1 | Requires extractor-only and resolve v1. Start a new anonymous session per selected extractor. Reuse a successful response as a referrer only on its exact origin. Cookies additionally need HTTP v2, the extractor's cookie declaration and a live grant. Never inherit the provider's session. |
| `host.playback_steps` | 1 | Requires playback providers v1. Up to four distinct approved same-origin GETs share one lookup deadline. Preserve the single-request path on earlier hosts. |
| `host.playback_editions` | 1 | Requires playback steps v1. An opted-in lookup may return up to three ordered alternatives for the same selected part. Earlier hosts require a single video segment. |
| `host.index_continuations` | 1 | Requires pagination and playback index v1. Reuse temporary pagination hints only for the exact next index cursor in the same operation. No durable state or permissions. |
| `host.playback_context` | 1 | Requires playback providers v1. Anonymous by default. Use scoped language, format and same-origin referrer preferences. A temporary cookie jar requires a separate live cookie grant. Never send session context across origins. |
| `host.playback_exchange` | 1 | Requires playback context, HTTP v2 and write v1. With write consent the host handles one same-origin token bootstrap and playback POST. Keep the token out of guest data. No redirect, account or cookie fallback. |
| `host.json_projection` | 1 | Optional bounded fields for the next anonymous catalog GET. An older reader returns the full body subject to the original limits. |
| Content, metadata, extractors and broadcast | 1 | The last three depend on content v1. Keep fetch URLs out of durable keys. Enforce both grants and the strictest applicable playback rights. A broadcast cannot fall back to an unrestricted movie. |
| `source.resolve` | 1 | Requires content v1. Plain content requests stay offline. Explicit selection permits a limited anonymous lookup with the reviewed provider and origins. Repeat the approval after a grant or package change. Keep keys stable across renewed links. |
| `source.illustrated` | 1 | Requires resolve and content v1. A marked offline index requests explicit, anonymous access to the chapter list and each selected chapter’s page list. A session is scoped to the current installation, book and origins. Keep image access and offline copying separate. Older hosts need static chapter descriptors or a required capability that blocks activation. |
| `source.illustrated.language` | 1 | Optional. Requires illustrated v1. Keep the exact saved catalog URL. For media lookup only, append the single `?lang=es` choice as `/es` after checking the module’s offline `language` select options. Support two or three lowercase letters and an optional two-letter lowercase region. Reject fragments, extra parameters and ambiguous or encoded values. Earlier hosts omit queries, so decline illustrated lookup when the edition is missing. Keep ABI 1 catalog and chapter operations available. |
| `host.illustrated_index_hint` | 1 | Optional with illustrated v1. Return the original numeric page or page.offset to the selected guest via `omnira.illustrated.index_cursor.v1`. It only changes lookup order. Require fresh chapter membership and apply all normal grants. Older hosts omit it. |
| `source.playback_index` | 1 | Requires content and resolve v1. The offline marker `omnira.playback` v1 with `catalog=online` has no parts. Fetch only after a review bound to the installed digest, profile, grants, work, kind, title and language. Up to four pages, 512 unique parts, 1,024 choices, 4 MiB normalized and 24 seconds total. Keep per-call limits. A static response or a mandatory capability is required for older hosts. |
| `source.storyboard` | 1 | Requires content v1. Ignore unavailable preview metadata. Only an authorized same-origin image can supply an on-demand frame. |
| Legacy media and supplied pages | 1 | Existing advertisements remain authoritative. Unsupported optional actions are hidden. User-approved page parsing has no network or session. |
| Bundle routing and repository index | 1 | Each variant must be selected by ID. Old clients cannot silently select a variant. Keep one stable head per source and put other channels in optional release rows. |

Use an additive field or optional capability for compatible additions. For a changed meaning, allocate a new version, keep the old decoder, document the minimum client and sunset window, and retain an explicit recovery path. No supported host release has been established for the new contracts. Keep migration to the [pinned upstream SDK](universal-sources.md#sdk-and-factory-migration) separate from the ABI.

Acceptance remains open for all current changes. Exercise old and current compiled versions of both existing guests, direct SDK and optional factory paths, missing, unknown, duplicated and malformed declarations, failed activation, saved settings and grants, reopen, rollback, package size, signature and downgrade handling. Include saved reader progress, local content, notes, history, source variants, permissions, a clean single-checkout CLI workflow and affected platform and performance gates. The historical results below apply to earlier revisions.

## What the host supports

ABI v1 exchanges UTF-8 JSON through exported memory. The host checks `omnira_abi_version() -> i32` for 1, writes the request with `omnira_alloc(i32) -> i32` and reads the pointer and length returned by `omnira_call(i32, i32) -> i64`. It calls `omnira_dealloc(i32, i32)` when the guest exports it. All three guests below export these functions.

The SDK defines manifest, listings, filters, book list, search, details, chapter list and chapter content. The host registers ten imports under `omnira_host`. The two HTML guests use HTTP, WebView and the HTML parse, select, text, attribute and drop functions. The in-tree fixture also reads settings. These guests supply no runtime evidence for `html_outer` or `setting_set`.

| Existing guest or caller | Controlled evidence | Limits |
| --- | --- | --- |
| In-tree Fixture Novel | Real loopback HTTP, gzip, redirect, two chapter pages, embedded JSON, text and illustration, cookie handshake, authenticated Persian text, logout and another handshake | The fixture advertises Genre and ignores the selected value. Its WebView is simulated. |
| External Test Source | No host imports. Four books over two pages, a Historical genre selection, search, details and five chapters of the first book over two pages. The explicit repository test installs and removes it and reopens saved text. | Its search ignores filters. The test index exercises local parsing and digest checks. |
| External FreeWebNovel | Fixed socket-free responses drive the existing guest. Region changes the latest listing URL and filters search results. The guest encodes a Persian query, parses HTML and two JSON chapter pages, handles a 429 retry, requests verification after 403 and uses the returned synthetic cookie to read Arabic text. | This exercises guest selectors and host behavior on invented data. Live service markup, real authentication and device WebView behavior remain unverified. |
| Native engine, terminal and server | Installation identity and grants, stale overview or challenge rejection, pagination, cancellation and scoped retries. The same source installation and cache rules apply to both transports. | Single-source browsing supports guest Select choices. Global search, comparison and the unfiltered endpoints pass no filter values. |
| Flutter text direction | Host tests preserve Arabic and Persian Unicode and query encoding. | Actual right-to-left layout, line wrapping and accessibility require a rendered client check. |

## Optional capabilities and artwork

The [source platform](universal-sources.md#measured-migration) keeps ABI 1. Both inspect commands report optional `media` and recognized `pageActions` only when present. Source declarations describe what the guest offers. They give no origin grant and do not imply playback. Version 1 accepts ordered text and illustrations, oriented manga and manhua pages, a film or numbered episodes with quality choices, expiry and subtitles. Unknown optional identifiers stay inert. An unsupported required declaration prevents installation.

The host rechecks the exact module in a network-closed session before dispatch. It binds a supplied public document to a book key and origin, removes controls and active content, and rejects partial chapter lists. FreeWebNovel offers details only. Its ordinary paginated JSON feed is still required for chapters.

Repository preview binds the profile, current index, source ID, module digest and HTTPS icon URL for five minutes. Icons stay separate from the module. The host checks any pins, caps PNG input at 128 KiB and 256 pixels per side, and re-encodes before display. The installed icon is optional and offline. A disabled, missing, stale or invalid entry uses a monogram. The legacy URL-only index read grants no icon access.

## Guest choices

The source browser requests choices when its filter sheet opens. It preserves the listing order controls and stages guest options until Apply. Reset removes the guest choices while preserving the previous listing order. Dismissing the sheet discards the draft. Search within the same source, paging and refresh keep the applied choices. The guest receives each choice as the exact string from its options. The engine does not infer a provider default or remove books from a guest response. A guest may honor a choice for browsing and ignore it for search.

`wasm_source_filters` asks the existing compiled module for metadata with no network grants, account cookies, settings or response cache. `wasm_source_filtered_books` verifies the reviewed module digest and both origin lists. It validates choices against that module, checks the session again, then asks the guest for one page. Query and listing requests are mutually exclusive. Older clients can continue using their existing unfiltered operations. See [the CLI examples](source-cli.md#browse-approved-sources).

The current controls support Select only. The ABI also defines Text and Toggle. Neither reviewed guest exercises those fields, so they are omitted from the selectable controls. There are limits of 16 fields, 128 choices per field, 256 UTF-8 bytes per label or choice and 64 KiB for the combined Select metadata. Identifiers accept up to 64 ASCII letters, digits, underscores and hyphens. Duplicate identifiers and option text within a field are rejected. A filtered page supports at most 512 books and 2 MiB of book fields, with a 4096-byte cap per field.

## Sessions and retry

A verified page belongs to one source installation within the selected profile. Changes to the module, approved origins, cover grants, settings or cookies invalidate earlier responses. Expired cookies are pruned. Older unbound response caches are discarded on read. Saved books, chapter bodies and source settings remain intact.

The URL cache skips custom request headers and cookie or redirect overrides. Private, no-store, no-cache and zero-age responses are excluded. Solved pages have the same limits as other entries, with up to 2 MiB per body, 12 MiB of bodies and 128 responses per source. After an oversized or still-challenged handoff the caller must verify again. A failed replacement leaves the previous installation intact. A successful account change invalidates late work through the existing catalog guard.

## Browser handoff compatibility

Before opening a verification window, call `wasm_source_begin_webview` with the source ID and exact requested page. Return its opaque receipt to `wasm_source_cache_webview_checked` with the solution. A receipt can authorize one attempt for up to six minutes, including the wait to acquire the source lock. Closing a window can leave an unused receipt. The process retains at most 64 and retires the oldest when full. Restarting clears all receipts.

At publication the engine checks the profile, requested page, source registry, verified module, approved origins, settings and active cookies again. A change to the registry, even for an unrelated source, may require a new verification. The checks use bounded reads, including 1 MiB per cookie or settings file. Only a source's website grants authorize a page. An image grant alone cannot authorize one. Browser handoffs are unavailable over the terminal protocol.

If verification reports `source.conflict`, discard the rendered page and cookies. Check that the selected source and account are still correct and start verification again. The old `wasm_source_cache_webview` signature remains available for compatibility but always returns this conflict because it cannot identify the original session. Upgrade the client and engine together. Never resend a failed solution through the legacy route. Keep receipts, rendered pages, cookies and addresses out of logs and persistent preferences.

## Repeat the checks

Use a previously reviewed, offline copy of the external source workspace. Build the two compatibility guests from its checked-in lockfile. Keep the output outside any reader profile. The commands below run from the repository root in PowerShell. Set `$External` and `$Output` to absolute local directories for the isolated source copy and build output.

| Current crate directory under `$External` | Cargo package | Compiled module |
| --- | --- | --- |
| `sources/novels/en/testsource` | `source_en_testsource` | `source_en_testsource.wasm` |
| `sources/novels/en/freewebnovel` | `source_en_freewebnovel` | `source_en_freewebnovel.wasm` |

Keep the original checkout at its pinned layout. Selecting by package name works across both directory layouts. Build a second, release-1 pair from `26bb450` with a separate target directory. Set `$Original` and `$ReleaseOne` to the release directories containing the pinned original and release-1 modules. Use a private package of the matching release for `OMNIRA_TEST_REPO`. Run the same-release guard first, then run the new pair with release 2 selected explicitly. Both retain ABI 1.

```powershell
cargo build --offline --locked --manifest-path "$External/Cargo.toml" --target-dir $Output --target wasm32-unknown-unknown --release -p source_en_testsource -p source_en_freewebnovel
$env:OMNIRA_ORIGINAL_WASM_DIR = (Resolve-Path $Original).Path
$env:OMNIRA_TEST_WASM_DIR = (Resolve-Path $ReleaseOne).Path
Remove-Item Env:OMNIRA_TEST_RELEASE -ErrorAction SilentlyContinue
cargo test --manifest-path engine/Cargo.toml --offline --locked -p omnira_source_host --test external_modules -- --ignored
cargo test --manifest-path engine/Cargo.toml --offline --locked -p omnira_engine --test wasm_api upgrade:: -- --ignored
$env:OMNIRA_TEST_RELEASE = '2'
$env:OMNIRA_TEST_WASM_DIR = (Resolve-Path "$Output/wasm32-unknown-unknown/release").Path
cargo test --manifest-path engine/Cargo.toml --offline --locked -p omnira_source_host --test external_modules -- --ignored
```

Use the migrated pair above. For both comparisons and rollback checks, set `OMNIRA_ORIGINAL_WASM_DIR` to the corresponding absolute release directory built from the pinned originals. Set `OMNIRA_TEST_REPO` to the private staged repository with both indexes, optimized modules and the separate icon. To check a legacy pair alone, filter the external test by `external_`.

```powershell
cargo test --manifest-path engine/Cargo.toml --offline --locked -p omnira_engine --test wasm_api -- --ignored
cargo test --manifest-path engine/Cargo.toml --offline --locked -p omnira_engine --lib packaged_artwork -- --ignored

# Build a separate variant of the existing test fixture directly against the SDK.
cargo build --offline --locked --manifest-path engine/source_examples/fixture_novel/Cargo.toml --target-dir "$Output/direct" --target wasm32-unknown-unknown --features extensions --release
$env:OMNIRA_TEST_EXTENDED_FIXTURE = (Resolve-Path "$Output/direct/wasm32-unknown-unknown/release/fixture_novel.wasm").Path
cargo test --manifest-path engine/Cargo.toml --offline --locked -p omnira_source_host --test wasm_e2e direct_sdk -- --ignored
cargo test --manifest-path engine/Cargo.toml --offline --locked -p omnira_engine --lib data::wasm_sources::approved -- --ignored --test-threads=1
cargo test --manifest-path engine/Cargo.toml --offline --locked -p omnira_cli --test sources offline_inspection_reports -- --ignored
Remove-Item Env:OMNIRA_TEST_RELEASE
```

Build the existing in-tree fixture into the expected output directory before running the standard host, engine and server checks.

```powershell
cargo build --offline --locked --manifest-path engine/source_examples/fixture_novel/Cargo.toml --target-dir engine/source_examples/fixture_novel/target --target wasm32-unknown-unknown --release
cargo test --manifest-path engine/Cargo.toml --offline --locked -p omnira_source_host
cargo test --manifest-path engine/Cargo.toml --offline --locked -p omnira_engine --lib wasm_sources
cargo test --manifest-path engine/Cargo.toml --offline --locked -p omnira_engine --lib source_comparison
cargo test --manifest-path engine/Cargo.toml --offline --locked -p omnira_engine --test source_catalog
cargo test --manifest-path engine/Cargo.toml --offline --locked -p omnira_engine --test source_comparison
cargo test --manifest-path engine/Cargo.toml --offline --locked -p omnira_engine --test source_filters
cargo test --manifest-path engine/Cargo.toml --offline --locked -p omnira_server --test server web_source_filters
cargo test --manifest-path engine/Cargo.toml --offline --locked -p omnira_server --test terminal_sources
cargo test --manifest-path engine/Cargo.toml --offline --locked -p omnira_server --test server webview_receipts
cargo test --manifest-path engine/Cargo.toml --offline --locked -p omnira_cli --test sources
```

See [source installation and approval](../wasm-sources.md) and [terminal workflows](source-cli.md) for the production paths.
