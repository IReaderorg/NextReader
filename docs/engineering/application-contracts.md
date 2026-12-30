# Application contract verification

Rust owns the public operation signatures in `engine/src/api.rs` and the serializable application types they reference. The reader chooses how to expose each capability. Server routes, the terminal allowlist, and the web adapter are explicit. The checks never generate or authorize an endpoint.

### Subtitle services

`video_caption_tracks` returns local track metadata and service choices for
the current playback ticket. Only `video_discover_captions` sends the approved
identifier and episode coordinates to a selected service. Native and loopback
clients pass a ticket, operation ID, opaque provider ID, exact reviewed origins
and consent. The response uses the existing attachment catalog. Only the
engine retains file URLs. `video_read_caption` returns timed cues and
`video_cancel_caption` cancels pending work. LAN clients cannot use these
operations. The source CLI replays the guest protocol offline. Player tickets
are process-local and have no terminal route.

### Native preferences at launch

`kv_native_initial` returns the default Flutter preferences and the native migration decision in one SQLite read transaction. A null reply means the OS import is pending. An empty list means it already ran and the settings are empty. The native app still acquires the Windows profile first. Subsequent reads use `kv_get_all`. Keep this operation off HTTP and the CLI. Existing native clients can continue using `kv_native_imported`. Ship new clients with their matching native library.

### Local Library and source discovery

`wasm_library_media` pages the active local database with at most 24 works, a stable cursor and a separate resume card. `wasm_saved_media_cache_artwork` copies an already approved and cached image for a matching saved work. Neither operation fetches content. Native and HTTP clients use the selected local profile. Both operations support Library presentation and have no terminal route. The source inspection and registry projections add display types and local health. These fields never authorize a capability or origin. The ABI 1 guest manifest remains unchanged.

### Media history

Native and HTTP clients use `wasm_media_visits` to page saved and unsaved
history in the current profile. `wasm_media_visit_target` rechecks the
installation and resolves a visit against the selected work and exact episode
keys. `wasm_media_visit_remove` requires confirmation. `wasm_illustrated_visit`
records a permitted page checkpoint, while playback uses the existing video
position operation. These operations have no CLI route. Schema 56 retains
earlier anonymous video positions without inventing history entries. Schema 57
keeps the episode key digest when saving a preview or recording a new visit.
History selects a row only when one key in the current catalog matches.
Existing saved positions without a digest still open the episode chooser.

### Media compatibility for 1.0

`video_redirect_origin` exposes only the pending public HTTPS origin for an active playback ticket. `video_redirect_decision` accepts that exact origin and the reader's decision on the same ticket. A new host requires a new review. Both are local operations in the native and loopback HTTP player. Neither is exposed over LAN or through a terminal command. A decision cannot widen persistent source grants. Denial, ticket replacement, expiry and revocation must prevent transfer. Keep signed paths and queries out of messages and logs.

`offline_media_save_caption`, `wasm_attachment_prepare_import`, `wasm_attachment_finish_import` and `wasm_video_resolve` retain the flat application signatures from `afa1ea31`. These four adapters alone use the approved `#[expect(clippy::too_many_arguments)]` for this restoration. They reassemble the reviewed values into `OfflineCaptionSave`, `AttachmentImportRequest` or `VideoResolutionRequest` at the typed engine boundary. The native signature tests pin argument order and types. Keep Clippy strict, including unfulfilled expectations.

HTTP accepts either a flat record or the intermediate nested request and rejects mixed records. Approval, incognito state, selection, consent and receipts stay outside that record. Ship a matching native library and generated client together. Rebuild intermediate native clients from the typed-signature period starting at `70a4da83`. No terminal route, guest ABI, source key, saved selection or permission changes are involved.

Retire each expectation only when a versioned replacement is available to all supported callers, the flat entry point has completed its compatibility window, and the release owner has approved removal after native and HTTP upgrade checks. Remove the adapter and its expectation together.

Windows startup uses the native-only `device_vault_claim_profile(db)` and `device_vault_unlock_profile(db, secret)` calls. The first holds the desktop profile lease or refuses admission. Only two valid protected vaults trigger the second prompt. The second call verifies the browser credential and leaves the native lock in force. Both operations are excluded from HTTP and the CLI. Ship the native engine and client together. An older binary cannot enforce this cross-launcher restriction.

Drive uploads from the current reader use `drive_upload_checked` with the account revision from the confirmation screen. Both clients require a host that can recheck it before accessing credentials. An older server needs an update. The existing `drive_upload` route stays available to prior clients. Never retry a rejected upload through that route. Drive upload is unavailable in the terminal.

The reader font catalog, preview, download, favorite, keep and forget operations are additive native and web calls. Clearing the active face uses `reader_font_deselect` with its reviewed digest on native and HTTP. SQLite leaves a different selection intact. If an older server lacks this operation, stop before file removal. Never retry with an unconditional preference deletion. Ship the matching server and UI together. The terminal has no remote font actions. Earlier clients can read the selected face but cannot protect additional downloads during cleanup. Avoid opening a multi-font profile with an older client.

The optional font download request accepts a per-download cancellation ID.
A stopped transfer returns no font. Older servers can finish a download
without supporting cancellation. The new activity window reads chapters and
book summaries together. The web client can read earlier servers with the two
original calls. Review-bound edits require a matching server. Restore previews
can include four new media notices. These changes remain unverified.

Book Details uses `book_links` for one read of the active book, mapped local
ordinals and previous provider identity. Chapter titles, fetch URLs and text
are excluded. Older servers use `linked_state` and `migration_origin` with
an identity check before display. Full catalogs remain available for explicit
catalog operations. This is a private app read with no terminal route.

The app-only `linked_chapter_window` read takes 1–256 distinct chapter ordinals.
A missing link returns null. A link without requested mappings returns an empty
selection. Native and HTTP preserve sparse ordinals and the mapping revision.
The web adapter uses `linked_state` only if the server lacks this read. Large
explicit selections use a single full snapshot. Keep private fetch URLs out of
terminal output. No SDK, guest permissions or source ABI changes are required.

Book removal uses `review_book_removal` and `remove_reviewed_book` on
the same library. Recheck the visible edition before confirmation. The
transaction rejects a changed book, notes, translations, reading rules,
provider links or jobs and leaves downloads intact. Chapter-only cleanup
uses `review_download_eviction` with the displayed read revision, then
`evict_reviewed_downloads` for exactly those copies. `queue_reviewed_updates`
uses the original Updates rows, including their revisions and bookmarks.

The app sends the displayed Auth URL and settings revision through
`community_login_at` (including registration) and `community_reset_password_at`.
For daily check-in it reviews `check_in` locally and sends the opaque approval to
`community_claim_check_in`. Reading totals, totals with speed and achievements
use separate reviews (`reading_stats`, `reading_stats_speed` and `achievements`).
The app submits the matching approval through `community_sync_reviewed_reading_stats`
or `community_evaluate_reviewed_achievements`. A different account, project or
sharing choice needs a new review. Native and HTTP use the same Rust guard. Older
methods remain available to existing clients. The new UI never falls back to
them if a review expires or a host lacks the method. The CLI does not request
interactive account credentials.

Download queue rows can include `lastChapterBytesPerSecond` from the last
successful fetch for that live job. This measures useful content, excluding
retry pauses and scheduling delays. Omission means unavailable. Reading
statistics can include `journey` with local aggregates. Old snapshots keep
their original views when either optional field is absent.

Community badge, proof, story and art forms use `community_review_submission`
before confirmation. Bind the submitted draft to that account, destination
and operation. The reusable approval checks local identity and leaves draft
contents to the form. Preserve the displayed draft and never auto-retry.
Older strict readers reject the additional approval field. New hosts refuse
missing or stale approvals. These six interactive operations are native and
HTTP only. Ship the app and server together. Never retry a rejected write
through an older method or send the approval to a provider.

For a directly opened local chapter, `review_reader_bookmark` and
`change_reader_bookmark` bind the bookmark to that edition, ordinal,
heading and dates. Reading another chapter or marking it read does not
invalidate the review. The reader refreshes on conflict and waits for
another tap. An older host can still use catalog review if the initial
scoped read is unsupported. Never retry an unsuccessful write through
another method. The terminal opts in with `book flags --chapter-scope`,
one chapter, `--bookmarked` and `--review` or `--revision`. Catalog revisions
and scoped revisions are distinct.

Schema 51 records local Updates dismissals against a chapter and its original
addition time. `dismiss_reviewed_updates` takes 1–5,000 distinct entries from
`library_activity_window` over native, HTTP or the terminal. If any entry has
changed, disappeared or already been dismissed, refresh before retrying.
No chapter, fetch date, History entry or global cutoff changes. A later
addition at that position can appear again. Dismissals stay out of portable
backups. An older server must be upgraded for this action. Keep a backup
from before the schema upgrade for rollback to an older binary.

Schema 52 indexes the latest addition per book for shelf and activity pages.
Building it costs a one-time chapter scan and additional local storage.
Check upgrade time and space on an older device before rollout.

Schema 53 keeps optional IReader genres and original chapter upload dates.
Import accepts up to 32 genre labels of 128 UTF-8 bytes each. A zero or
unknown date stays unset. Imported labels use the existing Book Details
and genre lookup paths. Linked chapters keep provider dates distinct.
[Portable backup v19](../backup.md#what-travels-with-the-library) carries
these fields in the original book and chapter records. Earlier formats
remain readable. The source ABI and cloud upload scope are unchanged.

The reader previews the number of entries affected by clearing History or Updates.
The Rust write compares the approved scope again in the same transaction. An
older server must be updated to clear the whole list from this UI.

Saved translations use `translation_search_page` for metadata and
`translation_review_delete` followed by `translation_delete_reviewed`
for one chapter. The UI offers an explicit read-only listing on earlier
servers. The optional `translation_read_view` returns the matching text and
its revision. `translation_find_text` accepts that revision and a UTF-16
cursor for one chapter. The book and saved-text searches share grapheme
boundaries. Original offsets remain separate. Earlier hosts can read saved
chapters without translated Find. Local CLI search returns only positions
and a continuation revision. It never needs a provider.

The optional `translation_clear_reviewed` operation accepts 1–256 distinct
inactive background tasks from the current queue. Rust compares the displayed
records in the same transaction before clearing them. A stale selection
changes nothing. The saved chapters are independent. Require a matching host
for scoped cleanup. Never retry a rejected batch as a global clear. The
terminal also requires explicit confirmation. Verification is pending.

The web client can request `resultEncoding: "bytes-v1"` on the existing RPC
envelope for covers, thumbnails, illustrated pages, EPUBs, notebooks and
portable backups. The same handlers can return the original JSON result.
A successful direct response uses `application/vnd.omnira.bytes.v1`
and a declared length. Missing covers and errors stay in JSON. The client
never retries with a second encoding. Direct delivery avoids the base64 copy.
The browser still holds the bounded file in memory for the save dialog.

The reading surface uses `chapter_highlights` to fetch up to 250 display anchors
without note bodies. The editor still requests full records. On an exact missing
method response an older server can serve `list_annotations` for the same page.
The CLI retains its privacy-preserving annotation listing.
Prepared chapters may include `highlightOffsets` for unchanged passages after
text cleanup. A mapped start is valid only for the paired original range in
that preparation. The reader still matches the quote against both texts and
writes notes only against the original. Older hosts omit the map. No extra
operation, cloud access or saved annotation format is required.

The notebook uses `find_annotations` for filtered pages and `chapter_page`
for book-specific bookmarks. The terminal uses `annotation_search_page`
to omit private content by default. Older servers can still list unfiltered
notes. They require an upgrade for annotation search.

Book and chapter review editors use `review_change` to compare the entire
previous record in the write transaction, even when timestamps match.
An absent expected record means create. An absent replacement means delete.
Older servers need an upgrade before this editor can save or delete.

Offline playback can read resume times for ready items in one query. Private
sessions omit the lookup. A saved download can also hold one user-selected
subtitle track, timing offset and optional completed translation. Reading and
writing require its active local ticket. Replacing or removing the track needs
the reviewed revision. The original source track stays separate. This local
data is excluded from portable backups and the terminal. Older servers serve
the normal downloads list without resume times or personal captions.

The optional provider caption library uses `offline_media_captions` to
read the saved languages in playback order. With an offline ticket, it
returns that player's snapshot. Add, replace and remove require the
reviewed revision. Add and replace also require an approved online lease.
Earlier servers retain their single provider track. Upgrade the server
and app together before saving additional tracks. The provider tracks,
personal subtitles and playback tickets stay out of terminal exports.

`reading_rule_set_preview` runs the enabled transformations on a supplied
sample at a given revision. An optional edit affects only that preview.
Glossary mode includes display cleanup before the terminology pass. Older
servers offer single-rule preview only. The local terminal previews saved
rules and keeps the text out of its report. The optional `--changes` lists
only line numbers and byte counts. `reading_rule_changes` compares two local
previews of at most 16,384 UTF-16 units each. It returns up to 128 changed
blocks and combines the tail if necessary. Line alignment is approximate
for repeated lines. Servers without this operation keep full-text preview.

Schema 50 keeps optional `contextTokens` and `paragraphs` on each saved
translation model choice. Both are local to the device and provider.
Older servers omit these fields. Zero means automatic. On upgrade, the
active choice can inherit limits from its matching saved server. Other
providers start without recorded values. Existing queue approval hashes
still use the selected server, never the saved list. Old app binaries
cannot open a newer database. Retain a backup before upgrading.

Spoken passage search (`speech_find_text`) receives the exact active text,
including an unsaved translation when selected. The native or web app
engine searches up to 2 MiB of text for a literal query of 1–256 UTF-8 bytes.
It returns 1–100 requested hits per page at most, with UTF-16 offsets,
short excerpts and a continuation offset. It opens no speech service and
stores neither the query nor the text. An older host cannot search this
edition. Never substitute a search of the saved original.

Speech downloads request one range per missing clip from
`speech_cache_download_plan`. Earlier servers plan the whole chapter
and check each clip before synthesis. `tracking_sync_reviewed` compares
the displayed schedule before saving or the visible history before
clearing. Older servers require an upgrade for these writes. Existing
account and CLI actions keep their previous permissions.

`tracking_review_progress` reads stored progress for up to 25 selected
books on one account. `tracking_send_progress` compares one reviewed entry
with the local and online state and returns its own committed revision.
The local review includes an opaque `book.reviewKey` for the current
edition, link revision and progress. Each batch item returns that key.
The editor passes it in `tracking_change` for sends and enabling automatic
updates. A source replacement or progress edit invalidates approval even
when the visible titles match. Keep the key local and out of provider
requests and diagnostics. A missing key on a new reader requires a
matching engine. Legacy direct changes keep their existing account checks.
The next item uses that revision. Errors stop the sequence. These reader
operations use native and authenticated app HTTP transports. There is no
scheduled retry or implicit terminal batch. Older hosts retain single-book
controls and cannot substitute an unconditional write for a reviewed one.

The optional local `wasm_video_catalog` operation returns episodes or a
review for an online playback index. Only an unsupported older server may
fall back to the existing offline operation. `wasm_video_resolve_catalog`
requires the approved token, consent and a cancellable operation ID. It
shares `wasm_video_resolve_cancel` with asset requests. Entries live in
the bounded resolver cache for at most ten minutes. Expiry requires a
fresh decision. A list grants no access to a player or independent
extractor. HTTP denies these operations to LAN clients.

The optional fields on `reading_statistics` add favorite-book genre counts,
reading-time levels and local Reading Buddy rewards. Existing badge IDs,
their wire order, rank and session-based genre labels remain available.
An older server shows the earlier summary. Local XP is derived from current
records, so deleted sessions or quotes can change it. Community totals
exclude personal genre data and reading achievements.

The optional `local_issue_counts` operation accepts only counters and
an opaque revision. Collection starts disabled. Clearing or disabling
rejects pending writes from an older review. Disable also clears the
stored counts. Portable backups, preference exports and sync exclude
the private key. A raw database copy can contain it. The operation has
no LAN or terminal endpoint. An older server cannot record counts.

Only explicit personal recovery requests use `personal_sync_recovery_options`
and `personal_sync_recover_selected`. Selection slots expire with the
reviewed account, settings, remote data or eligible library entries.
Only clients without selection support can offer the older whole-plan
confirmation. A failed selection never retries as full recovery.
There is no new background or terminal sync operation.

Personal chapter sync holds disputed bookmark removals on this device.
The optional `personal_sync_review_bookmarks` reads up to 100 differences
per page. `personal_sync_resolve_bookmarks` requires a fresh account,
revision and preview, and accepts only distinct choices within that page.
It can update flags on either side. An uncertain save requires a new review.
Older servers cannot make these decisions. No LAN or CLI operation is added.

`export_notebook` writes no library data. Native and local server clients
receive UTF-8 bytes for the active filters from one snapshot. The local
CLI can write a new Markdown or text file. Exports stop at 10,000 entries
or 2 MiB and never shorten the result. LAN and older servers cannot export.

Category filing on current clients uses `review_category_rules` and
`apply_category_rules_reviewed`. The app shows enabled rules and the
number of new assignments. The CLI's `category rules review` reports
only counts and a preview ID. Pass it to `category rules apply --preview-id`
to reject changed matches. Existing direct apply commands remain available.
Earlier servers retain the original app confirmation with a fresh rule read.

`speech_cache_reviewed_plan` allows fewer missing clips after earlier
chapters have filled the cache. A new miss, changed text or voice needs
a fresh approval. Older servers support the original unreviewed planning
operation before approval. Removal always requires an exact revision.

`speech_cache_inventory` returns the number of clips, size and an opaque
revision for the current library. `speech_clear_inventory` checks the same
file list and metadata under the cache lock before removal. A changed
inventory requires a fresh review. External filesystem errors can still
interrupt removal. Hosts without inventory support retain the size check
before clearing. The age-limited pair `speech_aged_inventory` and
`speech_clear_aged_inventory` accepts 1–365 full days since file modification.
A review binds the threshold, full inventory and matching clips. An older
host cannot apply an age-limited removal. Nothing expires automatically.
All four operations are shared by native, server and local CLI clients.

`opds_saved` and `opds_change_saved` manage up to 24 public HTTPS shortcuts
on the local profile. No network request or permission follows from a saved
address. Old hosts can still open a catalog manually. These calls are app-only.

`reading_rules_set_enabled` changes 1–512 selected IDs in one kind and book
scope using the current settings revision. Native, server and local CLI
clients share the edit. Older servers support one rule at a time. Never
emulate a batch with successive edits.

`shelf_by_author` matches a saved book’s entire byline in the same archive
scope, omits the original and returns a bounded first page. Native and HTTP
clients can page the ordered IDs with `shelf_page`. Older hosts retain the
broader title and author query. The local CLI exposes `book by-author`.

`community_review_publication` prepares an account and destination preview
from the local vault. The app supplies that approval and the same draft to
`community_publish_book_review` or `community_publish_chapter_review`.
These are interactive native and HTTP operations. Older clients retain
their existing submissions. The updated reader never sends an unreviewed
draft to an older server. Local reviews remain independent.

`community_review_reading_glossary` prepares normalized private rows locally
for the signed-in account. `community_upload_reviewed_glossary` requires the
matching account, destination, settings, review and selected rule IDs.
The legacy whole-glossary call remains separate. These operations are
app-only. An unsupported or stale selection never becomes a full upload.

Large local books and downloaded linked chapters can open one indexed heading
directly. A count mismatch on a linked book returns to the ordinary catalog.
Single bookmarks and offline preloading work from one row. Automatic turns
stay offline. Speech can use the same local catalog window. It retains
the opening page, up to three more pages and active playback neighbours.
A broad drawer search, an older host or infinite reading can still require
all chapter headings.

The drawer can request `chapter_catalog_matches` with its opening read and
bookmark revisions. The result contains original ordinals and matching
headings, up to 512 rows and 256 KiB of titles. A broad result or an older
server uses the full catalog. A stale revision requires a new review. The
terminal already supports paged chapter queries without a drawer.

Local artwork tiles use `shelf_cover` on native and HTTP. The UI supplies
its current thumbnail width limit (128–512 pixels). Rust can return a
smaller PNG for oversized still artwork. The existing 8 MiB limit and
original bytes remain the fallback when the preview cannot reduce the
transfer by at least half. Older servers use `cover`. This is a display
operation only. CLI and export callers retain the original cover.

Book Details and full reads use `open_chapter_catalog`. It includes up
to 512 headings, read and bookmark revisions, and a stamp for each remaining
`chapter_catalog_page`. For larger books the app sends up to four stamps
per `chapter_catalog_batch`. The engine accepts one to eight consecutive
pages in a single snapshot and ends a batch at the next page boundary
after 256 KiB of titles. A server missing this method still receives the
same stamps one at a time. Full-list consumers wait for every requested page.
Book Details reopens the catalog on refresh. Only unchanged page stamps
allow reuse of immutable headings from that screen's last completed result.
The opening always supplies fresh read and bookmark revisions.
A mismatch discards the read. The app can read up to 100,000 imported
chapters, with 8 KiB per title and a 16 MiB total title budget. Source limits
remain unchanged. Older hosts use `chapter_catalog` or the original contents
operation if the newer opening method is missing.

Optional chapter navigation uses `adjacent_chapter` on native, server and
CLI clients. The zero-based anchor is exclusive and lookup stops at the
first eligible heading in the chosen direction. Read, offline and repeated
title filters combine. A repeated title matches the nonempty, normalized
current heading. There is no wrap, background download or position write.
A missing anchor or limit error is distinct from a null result. An older
server cannot filter chapter steps. Direct selection remains available.

Reader actions that need one heading use `chapter_heading_at` on native and
HTTP clients. A missing ordinal returns null. Only an older HTTP host missing
this operation falls back to `contents`. CLI users can request a chapter page.

The optional `imported_book_details` read returns bounded plain text for
stored EPUB or CBZ metadata and unlinked IReader descriptions. Schema 49
adds the local table. Reading a book, loading the shelf or contacting a
provider does not require these fields. Older servers return no metadata.
Use `book info ID --include-metadata` only for intentional local output.

The optional `image_book_layout` and `save_image_book_layout` operations
remember display choices for an illustrated library book on this device.
The app skips them in incognito. The table added in schema 48 follows book
deletion. Reset keeps its revision to invalidate older windows. Previous
server versions keep the global layout. The preference is outside portable
backups and sync.
On a new file import, ComicInfo `YesAndRightToLeft` or an explicit RTL
spine in an image-only EPUB initializes right-to-left paging. This uses
the same resettable per-book layout. Re-import leaves existing preferences
and progress alone. No image order or book identifier changes.

Selected EPUB export uses `preview_selected_epub` and `export_selected_epub`
on current hosts. The CLI has a separate terminal transfer for the same
snapshot. Pass 1–10,000 distinct offline ordinals in book order. Compare
the review’s catalog revision with the displayed selection before saving.
An older server must reject the request. The existing whole-book operation
has no subset semantics. Translations must match their sources and share a
target language. Translated output omits chapter pictures. Omitting a cover
is independent. Preview checks manifests and export reads the actual PNGs.

Custom EPUB typography uses `export_styled_epub` with an explicit scope.
A whole book cannot accept a selection or review ID. Selected chapters still
require both. The writer emits generic CSS families only. A server without
the styled operation cannot silently discard formatting or widen the scope.

`change_chapter_flags` accepts up to 10,000 selected ordinals. Read and
bookmark edits share catalog identity and have separate revisions. Undo
applies to changed rows using the new revision. The terminal gets a
counts-only review. Hosts without revision support retain direct edits.

`downloads_review_controls` binds selected jobs to the displayed queue.
A replacement invalidates `downloads_control_reviewed`. Ordinary progress
alone keeps a job eligible. `downloads_clear_reviewed` requires the entire
queue revision. The WebView approval path remains separate. These are app
controls. Terminal worker permissions stay unchanged.

`recover_portable_options` returns the eligible book slots for an
Omnira backup. `recover_portable_selected` requires a
nonempty selection and its preview ID. Both support local paths and the
corresponding `_upload` operations. The terminal has only the confirmed
selected write. Old servers reject these requests. A rejected request
never falls back to normal restore or all-books recovery.

Use `recover_portable_illustrated_options` and
`recover_portable_illustrated_selected` for missing illustrated chapters.
The corresponding `_upload` methods take the same bounded input as text
recovery. The server advertises `Omnira-Illustrated-Recovery: 1`.
Text and illustrated previews are independent. Neither can authorize the
other. The terminal exposes only the confirmed selected write. Applying a
review saves each complete chapter and its pictures in one transaction
with the other selected chapters.

`reading_hours` groups one civil day's sessions by their recorded local
start hour. The app and `stats --hours` separate reading from listening and
keep a group for unknown times. `review_reading_reset` covers the full
session log, including older entries outside the displayed year.
`apply_reading_reset` returns false on a changed log. A server without
review support retains the original confirmation. The terminal has no
statistics reset operation.

`drive_backup_choices` includes the file, available time and size, and
an opaque account-bound revision. `drive_preview_choice` and
`drive_delete_choice` require that revision. Deletion checks metadata before
the request and cannot exclude a concurrent remote modification during the
request. Restore approval applies to the staged bytes. Older web servers
retain file ID operations only when the initial listing method is absent.
These operations stay in the app, outside the terminal.

The Batch 5 additions require matching native bindings, web client and
server. Older clients do not understand the recovery, category order,
archive or scoped cleanup contracts. WebDAV credentials and native device
model controls stay on their supported platforms. The web client sends
backup bytes through the upload adapter. A missing review token only opens
a preview. No new terminal command authorizes sharing, spending or a reset.

`preload_reader_chapter` prepares display data only. Call `open_preloaded_chapter`
on explicit entry. A missing or changed snapshot falls back to
`open_reader_chapter`. `translation_bilingual_columns` returns UTF-16 ranges
in groups of four. `translation_review_next` and `translation_enqueue_next`
bind one optional successor to an approved foreground result. The HTTP
adapter rejects provider keys. Avatar, cover, artwork and report calls
recheck identity or approval. Personal donor ranking is a signed-in call.
Image model discovery with a key is native only. None of these UI-specific
operations extends the terminal allowlist. Older installations can retain
their existing reader calls. Update the server to use the new capabilities.

## Run the checks

Run `omnira dev contracts verify` anywhere. It compares native calls and in-process server RPC responses on two temporary synthetic libraries. Each case checks an expected success or failure. This command works without Python, a checkout or an account.

To audit the source as well, choose an absolute path to a local Omnira checkout you trust. The commands below use the current directory in a POSIX shell. In PowerShell, pass `(Get-Location).Path` for the project path.

```sh
omnira dev contracts verify --project "$PWD" --json
omnira dev contracts coverage --project "$PWD" --json
omnira dev contracts diff --project "$PWD" --base HEAD --json
```

`verify --project` runs the source audit first and adds its summary under `audit` in the dynamic result. The dynamic cases belong to the installed CLI. Build that CLI from the selected revision when testing a release. `coverage` and `diff` require a project. `--dry-run` validates the request and checkout location without executing Python or creating fixtures.

The CLI runs the selected checkout’s `tool/dev.py` with a cleared environment, fixed arguments, a 30-second ceiling and at most 256 KiB of output. It does not discover a project from the caller’s working directory. Supply only checkouts whose tools you trust. Missing Flutter client or adapter evidence returns `unavailable` with `missingFlutter`. The source audit does not invoke a Flutter SDK.

For a compact static summary or the detailed source findings, run the underlying tools in the checkout.

```sh
python -B tool/dev.py contracts coverage --json
python -B tool/contracts.py verify --require-stamp --json
python -B tool/contracts.py coverage
python -B tool/contracts.py diff --base HEAD --json
python -B -m unittest discover -s tool -p test_contracts.py
```

`diff` compares owned declarations in the working tree, including new files, with a local Git revision. The base defaults to `HEAD`. Use a branch, tag, commit or numeric ancestry selector such as `HEAD~2`. The terminal rejects options, revision ranges, object paths, reflog expressions and missing-base sentinels. Fetch any required history separately. The checker reads plain blobs and never executes code from the comparison tree. The standalone `tool/contracts.py` checker also accepts `--base` on `verify`.

### Capability matrix

`coverage` computes the matrix on each run. Each row names a feature. Each number counts distinct Rust operations with the corresponding evidence. The same operation may appear in several columns. New operation families initially appear under `other`. Extend the feature mapping in `tool/contract_audit/clients.py` when a new family needs its own row.

| Column | Evidence |
| --- | --- |
| Rust | A parsed public operation in the application API |
| Flutter | A call through an imported application API, including its Dart parts |
| HTTP | An explicit route connected to its matching engine operation |
| CLI | A named engine call or an authorized RPC call in a registered production module |
| Tests | An operation reference in a native, HTTP, Flutter or terminal test |

JSON separates `nativeOnly`, `webAdapters`, `nativeTests`, `httpTests`, `flutterTests` and `cliTests`. Native preferences and credential imports are deliberately kept off direct RPC. The server owns its database, source storage and backup destination. Website uploads, vault namespaces and local shell utilities have platform-specific entry points. Counts of server routes and terminal names therefore differ from counts of shared Rust operations.

Treat a zero as an absence of recognized references. Dynamic dispatch, indirect tests and process tests using command labels alone may be absent from these counts. Reviewing callers and exercising success and failure through both transports remain required. For example, a method mentioned in an HTTP refusal test can have test evidence while the direct route remains unavailable.

### Check a change

1. Add the typed application operation and targeted behavior tests. Keep service-specific details and credentials inside their existing owners.
2. Select the applicable clients explicitly. For a web operation, register its route and align the Dart named arguments, nullable types, request keys and result type. If the operation uses a new wire module, list it in the HTTP generator's owned `SOURCES` manifest. Give terminal calls a reviewed allowlist entry and a localized error mapping.
3. Exercise the same success and failure through native and HTTP callers. Include missing optional fields, unexpected values, prior versions, authorization denial and interruption where relevant. Check representative CLI invocations and the corresponding UI controls.
4. Review the diff before enabling a new sender. Keep old operations and required fields available through the supported transition period. Adding an optional field is additive for readers that accept unknown keys. For a non-null field that older servers omit, both a Rust deserialization default and a matching field in the HTTP generator’s `RESPONSE_DEFAULTS` must exist. Removing either fallback is breaking. Exercise omitted fields with real decoder fixtures as well. A strict reader may require omission until upgraded. A new enum value produces a review warning because earlier clients may reject it. Preserve wire names and native variant order. Handle unknown values with the project's safe failure or explicit compatibility policy.
5. Regenerate and verify the release inputs. A removed operation, removed route, changed signature, incompatible field, removed variant or newly strict reader is a breaking change. Retain a compatible entry point or coordinate a versioned migration.

The scanner follows the project's regular public Rust declarations, named fields, unit enums, hand-written Dart HTTP functions and explicit Rust match arms. For checked backup restore it follows the chosen upload mode through preview validation, confirmation and apply on the shared restore operation. A new macro, generic wire shape or dispatch pattern needs its own parser test. The tool checks structural consistency. Compiler checks, request-level tests and the release generation job establish behavior.

## Reader, source and storage operations

The native bridge, web adapter, server and explicit terminal allowlist expose eight additional operations. The Phase 15 audit found 274 Rust operations, 277 server routes, 262 HTTP bindings, 187 referenced models and 70 terminal operations. The 34 additive changes include two optional fields. Earlier readers can continue to use their existing unguarded position and catalog calls.

| Workflow | Operations | Compatibility and evidence |
| --- | --- | --- |
| [Shelf and publication](library-cli.md) | `shelf_page`, `shelf_query`, `shelf_window`, linked details and catalog or page reviews | Optional shelf and publication fields. Request new sorts or the Completed filter only from updated engines. Missing or unknown labels preserve known status. Repeat unconfirmed migration previews after upgrade. Keep completed reading separate from publication. |
| Updates & History activity query | `library_activity_query`, `clear_updates`, `remove_history_entry`, CLI `updates list` / `updates clear` / `history list` / `history remove` / `history clear` | Additive `ActivityScope` (`all`, `uncategorized`, `category`) and optional `ActivityQuery` fields (`search`, `groupByNovel`, `since`, `until`) filter in SQLite before `LIMIT`/`OFFSET`, preserving `library_activity` for unfiltered defaults and older servers. `clear_updates` (CLI `--yes` / `--dry-run`) writes an additive cutoff in `app_kv` (`omnira.updatesAfter.v1`) preserving `chapters.added_at`, offline text, bookmarks, and History. `remove_history_entry` (and CLI `history remove` / `history clear`, terminal-allowlisted) clears only `visited_at` while keeping progress, read state, bookmarks, and offline text. |
| [Missing IReader text](transfer-cli.md#recover-missing-ireader-text) | `recover_legacy_preview`, `recover_legacy_options`, `recover_legacy_checked`, `recover_legacy_selected` | HTTP previews request `withChoices` to avoid resending the archive to older servers. Selected writes use a distinct operation and preview ID. HTTP encodes slots in a fixed 1,250-byte bitmap with the least significant bit first, then standard Base64. Native clients pass slot numbers directly. Reject changed labels, files or matches. No LAN exposure. |
| [Reading progress](library-cli.md) | `reader_position`, `set_position_checked` | `PreparedChapter.position` is optional. Conflicts return the current position without writing. The CLI reports a conflict with exit 5. |
| Chapter opening | `open_reader_chapter` | Native and GUI HTTP return text, rules, artwork, position and matching translation from one read transaction. A damaged translation does not block the original. Older servers fall back to `read_prepared_chapter` with a translation warning. CLI reads and prefetch remain independent of private translations. |
| Reader background | `reader_paper_prepare`, `reader_paper_selection`, `reader_paper_read`, `reader_paper_replace`, `reader_paper_remove` | Native and loopback GUI only. Review a normalized still PNG before saving. Require the current revision for reads, replacement and removal. No terminal or LAN access. |
| [Chapter images](library-cli.md#read-and-update-progress) | `read_prepared_chapter`, `read_chapter_image`, `read_trimmed_chapter_image`, terminal-only `terminal_chapter_images` | `PreparedChapter.images` is optional. The reader receives ordered UTF-16 anchors and alternative text. The CLI lists numeric metadata. A single PNG requires the reviewed revision and exact sequence. A replaced set returns `collection.stale`. The optional trim operation returns a display PNG up to 4 MiB. It uses the original revision, can return the unchanged PNG, and never changes lengths or digests in storage. If an older host lacks the operation the reader can still fetch the original. Other failures remain errors. |
| [Guest filters](source-cli.md) | `wasm_source_filters`, `wasm_source_filtered_books` | Discovery has no network access. A query binds the current guest, approved origins and choices. Filtering is optional and guest-specific. |
| [Source icons](source-compatibility.md#optional-capabilities-and-artwork) | `wasm_fetch_repository_index_for_preview`, `wasm_repository_icon`, `wasm_source_icon` | Native and GUI HTTP only. The server supplies the profile. Repository reviews grant only the reviewed icon. Installed reads are local. CLI inspection never needs artwork. |
| [Linked book preview](universal-sources.md#reader-controlled-webview-actions) | `wasm_book_page_open`, `wasm_book_page_prepare`, `wasm_book_page_apply`, `wasm_book_page_discard`, `wasm_book_page_close` | Android receives inert markup. GUI HTTP requires plain text and resolves both profile paths. Only the reader can approve an update. CLI inspection lists declared actions without opening a page. |
| [Storage](storage-cleanup.md) | `storage_list`, `storage_preview`, `storage_cleanup` | A reviewed scope and current selection are required for writes. The server requires an explicit book ID or null for a library-wide read cleanup. |
| [Repair](storage-cleanup.md#repair-an-offline-chapter) | `downloads_repair` | `ChapterHealthFinding.repairToken` is optional. Only flagged, replaceable text has a token. The terminal takes one confirmed choice and queues it paused. |

The standalone verification runs 19 comparisons, including a cross-profile category conflict, a checked removal, a stale save reply, storage review and cleanup in isolated profiles, and a rejected repair with a missing token. Compiled guests, successful replacement, real HTTP transport and Flutter rendering require their separate workflow checks.

## Generation metadata

Run `./tool/dev.ps1 generate` to regenerate the pinned native bindings and HTTP models together. The script formats them and records the input stamp on success. Use `python -B tool/contracts.py stamp --write` only as the final step of that same process. A read-only `stamp --json` prints the proposed input metadata. The fixed `tool/contract_inputs.json` file records stable SHA-256 digests of the API declarations, reachable model shapes and module names, bridge configuration, Flutter/Rust version pins and HTTP generator source. Body-only edits do not invalidate the stamp. The tool refuses to replace an unrecognized metadata file.

The checker never opens generated Dart or Rust bindings or the generated HTTP model file. The stamp measures generator inputs. It cannot detect a missing or independently edited output. The release gate must regenerate with pinned tools and require a clean Git comparison for the generated paths. A missing stamp is a warning during initial adoption and an error with `--require-stamp`. A changed stamp fails verification.

## Report contract

The Python entry point is `contracts.report(root, operation="verify", base=None, require_stamp=False)`. The version 1 JSON object includes `operation`, `ok`, `status`, `counts`, `matrix`, `freshness`, `issues` and `changes`. Each finding has a stable code, severity, repository-relative path, line and static guidance. Counts cover every finding. The payload retains up to 128 findings and 256 changes. Source scans allow up to 5,000 files, 2 MiB per file and 64 MiB total per snapshot.

The standalone checker exits with 0 for success, 1 for a failed check or incompatible change, and 2 for invalid options or inaccessible inputs. An imported checker reports `notApplicable` for an independent fixture with no application API. Source checks require the application checkout. No input snippets, absolute machine paths, Git diagnostics or profile values appear in reports.

The CLI projects numeric counts, freshness, fixed finding categories, change totals and the coverage matrix. `omitted` counts findings or changes beyond the sample limits. Use `python -B tool/contracts.py` with the same operation for source locations. CLI exit 2 indicates invalid input, 7 an unavailable capability and 9 a failed check or invalid tool response. With `--json`, review the safe summary under `error.details` for a failed audit. A successful source scan still requires separate generated-file checks and behavior tests.
