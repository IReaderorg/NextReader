# Omnira source SDK

Build a Rust catalog or extractor as one ABI 1 WebAssembly module. The reader
runs it in a sandbox and owns networking, storage and playback. For a theme,
timer, speech preset or translation provider, use [a JSON plugin](#json-plugins).

## Use this checkout

In a guest crate in the [source workspace](https://github.com/IReaderorg/Omnira-sources/blob/main/Cargo.toml), add these entries
to `Cargo.toml`. The SDK is the only required guest dependency.

```toml
[lib]
crate-type = ["cdylib"]

[dependencies]
omnira_source_sdk.workspace = true
```

For an independent crate, install the [published SDK](https://crates.io/crates/omnira_source_sdk)
with the same version as the source workspace.

```sh
cargo add omnira_source_sdk@=0.1.2
```

Keep the SDK version and Cargo lock together. With the [pinned toolchain](https://github.com/IReaderorg/Omnira-sources/blob/main/rust-toolchain.toml), WASM target
and locked dependencies available, run this from the guest crate.

```sh
cargo build --locked --release --target wasm32-unknown-unknown
```

No Flutter checkout or native host build is needed. Start from the
[direct template](https://github.com/IReaderorg/Omnira-sources/blob/main/tools/templates/direct.rs.in) or the
[HTML factory template](https://github.com/IReaderorg/Omnira-sources/blob/main/tools/templates/simple_html.rs.in).

## Choose one export

Import the traits and macros from `omnira_source_sdk`. Each macro exports
the same ABI. For an in-memory example, call the matching dispatcher with
the JSON request bytes.

| Guest | Export at the crate root | Dispatcher |
| --- | --- | --- |
| [`Source`](src/lib.rs) with `Default`, a manifest, listings, filters, search, details, chapters and content | `export_source!(Site)` | `dispatch::<Site>` |
| `Source` plus [`ExtendedSource`](src/extensions.rs) for negotiated operations | `export_extended_source!(Site)` | `dispatch_extended::<Site>` |
| [`templates::Variants`](src/templates_variants.rs) with `Variant::source::<Site>()` or `Variant::extended::<Site>()` for each identity | `export_source!(Package, dispatch_variants)` | `dispatch_variants::<Package>` |

For a single source, either export macro accepts `ireader_ids = […]` after
the type. Supply only known legacy integer IDs as migration hints. Put the
same IDs in the same order in `source.toml` as decimal strings, for example
`ireader_ids = ["38", "1838324541872303334"]`. The corresponding Rust export
uses integers, for example
`export_extended_source!(Guest, ireader_ids = [38, 1838324541872303334]);`.
The host accepts one to eight distinct positive signed 64-bit values. These
hints neither grant access nor identify a site on their own. Changing them
requires review. The PR compatibility step compares the compiled guest's
`ireaderIds` with its manifest when a trusted CLI is available. Keep the
source ID and work, chapter, edition and track keys stable across upgrades.
For a package, give each `[[variants]]` entry in `source.toml` its own ID,
language and actual `supported_types`. Settings and grants stay separate.
See the [bilingual catalog and extractor example](tests/portable_extension.rs).

## Implement just the operations you need

Use [protocol types](src/protocol.rs) and [host calls](src/host.rs) directly,
pick individual [helpers](src/templates.rs), or override one stage of the
[HTML factory](https://github.com/IReaderorg/Omnira-sources/blob/main/templates/simple_html/src/factory.rs). [Test Source](https://github.com/IReaderorg/Omnira-sources/blob/main/sources/novels/en/testsource/src/lib.rs)
replaces most defaults. [FreeWebNovel](https://github.com/IReaderorg/Omnira-sources/blob/main/sources/novels/en/freewebnovel/src/lib.rs)
combines factory parsing with custom requests. Both keep the same ABI.

- For illustrated chapters, movies, series and audio, declare `CONTENT` and
  implement `content` with [stable, ordered parts and tracks](src/content.rs).
  Add `RESOLVE` for selected lookups. See [ordered chapter pages](tests/illustrated_chapter.rs)
  and [playback callbacks](src/templates_playback_tests.rs) for deferred access.
- For a dedicated extractor, use `extractor_catalog!()` inside `impl Source`
  with `supports_latest: false`. Return [`templates::extractor::required()`](src/templates_extractor.rs)
  from `capabilities` and handle the opaque key in `content`. For an approved
  online lookup, add `RESOLVE` and implement `resolve`. A mixed catalog
  offering extraction omits `EXTRACTOR_ONLY`.
- Declare `PREFERENCES` for an offline `preferences` schema. For versioned
  dependencies, declare `DEPENDENCIES.required()` and return the requirements
  from `dependencies`. The reader reviews each dependency separately.
- Use `media_advertisement` with `media` for the media v1 interface, or
  `page_actions` with `page_details` or `page_chapters` for reader-supplied
  documents. Omit unused advertisements.

## Negotiate support and request access

Return [named features](src/capabilities.rs) from `ExtendedSource::capabilities`.
Use `.optional()` when you have a fallback and `.required()` when the guest
cannot work without that version. A probe such as `PLAYBACK_LINKS.supported()`
asks the host about the exact feature and version without contacting a site.
If unsupported, use the fallback. Unknown required versions block activation.

The reader approves HTTPS origins separately, including additional image
and media hosts. [HTTP v2](src/host/request.rs) requires `HTTP_V2`. Writes,
cookies, bearer access, event streams and WebSockets each need their own
declaration and approval. Keep credentials in the host. Stop on denial or
a verification challenge. Allow downloads, casting and seeking only where
permitted. A source declaration or successful capability probe grants no access.

## Optional playback contracts

These version 1 extensions use the existing ABI 1 imports. The helper names below
refer to this checkout. Guests pinned to SDK 0.1.1 can use `Feature::new` and
the existing wire types. Do not require an app checkout or repin to a local path.

### Independent subtitles in SDK 0.1.3

The [subtitle helpers](src/content/subtitles.rs) add an optional
`source.subtitle_providers` v1 capability to ABI 1. Declare
`content::subtitles::FEATURE.optional()` alongside `source.playback_services`.
Keep sending embedded and inline captions as before. Older hosts skip the
optional capability. The published dependency example above stays on 0.1.2
until 0.1.3 is published and the guest locks are updated.

1. In the playback index, check `FEATURE.supported()` and the service slots
   supplied by the host. Call `advertise(&mut part, slot, "series.tt123.1.4")?`
   on the matching episode. Movie and mapped anime IDs use the same suffix
   as their ordinary service handles. The descriptor grants no network access.
2. After approval, `request.playback_links()?` returns a handle such as
   `svc.1.subtitles.series.tt123.1.4`. Read the selected manifest and its
   advertised subtitle resource. The host limits requests to that service and
   the exact title and episode. The subtitle role cannot request streams.
3. Use `respond(request, tracks)` for up to 64 direct HTTPS subtitle tracks
   with stable keys, languages, labels and timed-text formats. Keep any expiry.
   A failed search leaves the chosen video available. The reader downloads
   just the chosen track from a reviewed origin.

For offline `omnira-source test` cases, an index request can include
`"services":[[1,"https://subs.example.test"]]`. Use a separate resolve v1
request with `"role":"subtitle_provider"`, `"slot":1`,
`"manifest":"https://subs.example.test/manifest.json"` and the full
`work_key` beginning with `links.v1.svc.1.subtitles.`. Put the service origin
first in the fixture's `grants`, followed by any caption file origins.
Supply synthetic responses for the manifest and subtitle list.

### Other playback capabilities

- With `host.extractor_routing`, use [by_host](src/templates_extractor.rs)
  for an exact public HTTPS origin and an opaque key. A declared dependency
  constrains the candidate set. Primary origin wins, then dedicated extractor.
  Without a negotiated menu, equally ranked entries cannot be auto-selected.
  A selected built-in uses
  [playback::handoff](src/templates_playback.rs) with its movie, series or
  anime edition. A dedicated extractor can call `extractor::delegate` for
  another step, or `respond` for terminal links. Each online hop has
  its own review. The four-step limit, cancellation and the narrowest rights
  along the chain apply. Keep existing explicit ID references for older hosts.
- For multiple eligible players on the same episode, negotiate
  `host.extractor_choices` with `host.extractor_routing`. Pass stable groups
  to `templates::extractor::discovered` with `Routing::negotiated()` and
  current host time. Include `host.playback_editions` for separate editions.
  Each selection has its own rights, expiry and installation. Keep direct
  renditions and captions with their original group. Older clients can use
  a single unambiguous handoff or an available direct track. Never silently
  substitute an expired or different choice.
- Use `templates::identity::Target` to match an exact public identifier,
  part and edition. Cross-catalog translation requires an explicit mapping.
  Parse a bounded public JSON object or array using `templates::embedded`
  functions `document`, `assigned` and `at`. These helpers execute no script.
- With `host.playback_context`, attach a [PlaybackContext](src/content/playback.rs)
  to a built-in provider at index time. A type preference, language tag,
  same-origin referrer after a successful lookup and a temporary approved
  cookie jar are optional. Never send a foreign referrer or a guest cookie.
  The host recomputes headers for each playlist, segment and subtitle URL.
- With `host.playback_exchange`, attach a `PlaybackExchange` for one approved
  public bootstrap GET and one same-origin JSON POST. Require HTTP v2 and
  separate write approval. The guest receives an acknowledgement and never
  handles the bearer. This flow excludes cookies, redirects and account secrets.
  Omit the affected server when support or authorization is missing.
- For a dense anonymous JSON catalog, declare `JSON_PROJECTION.optional()`
  and call `host::http::get_json_fields(url, &["rows.id", "rows.images.*.src"])`.
  Arrays retain their indices. The next direct GET consumes the selection.
  Ordinary request limits and original cache contents remain intact. Older
  hosts receive the same anonymous GET and return the full body.

## JSON plugins

Use an ABI 1 file in [`plugins/`](https://github.com/IReaderorg/Omnira-sources/blob/main/plugins/) with a stable ID and kind
`theme`, `timer`, `tts` or `translation`. These configure existing reader
features and use no WASM export. Readers with plugin support can install the
JSON separately from a file or repository. Network providers still require
consent. Omnira cannot import APK, JAR or Cloudstream extension binaries
or run arbitrary native plugin code.

## Development status

[Port a provider in stages](https://github.com/IReaderorg/Omnira-sources/blob/main/AUTHORING.md#port-a-provider-in-stages) and
consult the [migration reference](https://github.com/IReaderorg/Omnira-sources/blob/main/MIGRATIONS.md) for upstream entry points
and access limits. The established novel ABI remains frozen. New templates,
typed extensions, variants and HTTP v2 await compatibility verification.
Keep provisional ports out of publication. There is no verified standalone CLI release or
pinned distribution digest. Use a trusted compatible host for execution.

## SDK releases

After the first crates.io upload, register a GitHub trusted publisher for
`IReaderorg/Omnira`, workflow `publish-sdk.yml`, environment `crates-io`.
For each subsequent release, update the SDK version and affected locks on main.
Run [Publish Omnira SDK](https://github.com/IReaderorg/Omnira/actions/workflows/publish-sdk.yml)
on main with the exact version. Leave Publish unchecked for a dry run.
Enable Publish only for an unused version. The publish job uses a short-lived
credential. Update the source repository dependency and locks separately.
