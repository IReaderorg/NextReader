# Catalog cover previews

A catalog card keeps the existing missing-art fallback and privacy control.
Flutter remembers up to 256 approved candidate locations and resolves them
synchronously during layout. Each live library, installation and image shares
one pending view request. Dropping one card preserves any other card that is
still waiting. At most two calls are in flight from the view and 32 requests
wait. Leaving the view discards queued work before dispatch. A permission
change also clears artwork already on screen. Settings and cookie changes
made through the current app refresh the affected cards. An open card in a
different tab can keep its earlier image until it reloads. New requests
recheck the server session.

## Engine contract

`wasm_source_cover_preview` takes the library, installation directory, source
ID, expected module digest and image URL. The server supplies the local paths.
The operation returns an optional still PNG. An unavailable source or invalid
payload yields `cover.unavailable`. Saturation or a revoked request can yield
no bytes. Both outcomes show the same fallback. Earlier clients can still call
the separate fetch and thumbnail operations. A deliberate library save
continues to request the full image and recheck the book revision before
writing.

The read-only session contains approved origins and current cookies. No
module executes and no cookie, settings or response-cache file is written.
The engine bounds installation metadata and module reads at 8 MiB each and
settings and cookies at 1 MiB per file. It checks the module digest before a
download. The source host enforces approved origins for every redirect. A
preview has an eight-second transport budget shared across hops. The platform
resolver can add time outside that budget. A socket already in use may finish
after revocation. No later hop or stale result can publish through the revoked
request.

Two engine workers share at most 32 waiting clients, including duplicate
requests. The wait limit is 12 seconds. The source host accepts at most 4 MiB
per image. The reader checks the bytes of JPEG, PNG, WebP, GIF, BMP, ICO,
TIFF, PNM, QOI and farbfeld covers even when the URL has no extension.
Previews use a single still, including the default image of an animated PNG.
The reader stores other formats as PNG to keep saved covers compatible with
older clients. It does not render SVG, AVIF, HEIC or JPEG XL covers.
The decoder limits each dimension to 4096 pixels and the decoded surface to
16 MiB, then emits at most 360 by 540 pixels. The cache keeps up to
48 thumbnails, 1 MiB each and 4 MiB combined, evicting least recently used
entries. Entries expire after five minutes, checked on lookup. Source
changes invalidate requests in the current process. The key includes the
library, source directory, source ID, installed version, digest, permissions,
file revisions, settings, unexpired cookies and image URL through opaque
digests. A fresh session check protects cache hits, redirects and publication.
Durable library covers never participate in eviction.

## Repeatable measurement

Run `cargo test --locked -p omnira_engine --lib compiled_source_lists_a_cover`
from `engine` after building the repository's existing `fixture_novel` test
module. A test transport serves its listing and a real PNG over loopback HTTP
with separate site and image permissions. The test verifies a 360 by 540
preview, one fetch per resource, a cache hit and no persistent session write.

Run `cargo test --locked -p omnira_engine --lib one_thumbnail_replaces_two_full_image_transfers -- --nocapture`
from `engine`. The test uses a deterministic 900 by 1350 RGB PNG and an
in-memory transport. Eleven isolated debug runs on Windows measured a median
of 213.1 ms for the first preview and 0.42 ms on a hit. The 95th percentiles
were 220.9 ms and 0.95 ms. These timings include local authorization and
engine work and exclude platform rendering, network latency and bridge time.

| First display | Previous path | Preview operation |
| --- | ---: | ---: |
| Bridge requests | 2 | 1 |
| Native image bytes across the bridge | 8,029,913 | 736,527 |
| Base64 image bytes across HTTP | 10,706,556 | 982,036 |

The original PNG is 3,646,693 bytes. The previous path transferred that image
twice and returned the same thumbnail. The table excludes headers and JSON
metadata. A new card can ask the engine for a cached thumbnail. Layout-only
updates to an existing card trigger no additional bridge request.
