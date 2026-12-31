# Web UI with the local engine server

`omnira-server` (crate `engine/server`) runs the real Rust engine on your
computer, serves the compiled Flutter web build, and answers JSON RPC calls on
`POST /rpc`. The UI then uses the same library database and installed WASM
sources as the native app. It runs either as a native Windows desktop window
(the web UI inside an embedded WebView2 window) or as a headless server you
open in any browser.

## Run it as a native Windows app

From the repository root:

```powershell
./tool/dev.ps1 app
```

This builds `app/build/web`, starts the server on a loopback port and opens a
native **Omnira** window hosting the web UI in WebView2. The window title,
size, taskbar entry and WebView2 profile are owned by the app. The UI reaches
the engine over loopback. Features such as translation and glossary sync can
also contact the services you select. Pass `-Release` to run the optimized
build, which also hides the console window (`windows_subsystem = "windows"`).

Flags and environment variables for the binary:

| Flag / variable | Effect |
| --- | --- |
| `--window` / `--headless` | Force the desktop window or the headless server (default: window on Windows, headless elsewhere) |
| `OMNIRA_HEADLESS=1` | Same as `--headless` |
| `--bind 127.0.0.1:8787` | Listen address (also `OMNIRA_BIND`); in window mode a busy default port falls back to an ephemeral loopback port |
| `--data-dir <dir>` | Data directory (also `OMNIRA_DATA_DIR`) |
| `--web-root <dir>` | Serve a different web build (also `OMNIRA_WEB_ROOT`) |

For a standalone bundle, place the trusted web build in `web` beside the executable. Adjacent `app/build/web` and `build/web` layouts also work. A normal workspace Cargo build recognizes the corresponding app checkout. Other layouts need an explicit web root. Invalid explicit roots stop startup. The launcher no longer searches the current directory or arbitrary parents.

On Windows, close the native reader before starting the server on the same library. Use the client where you set the lock to manage it. If both clients already have locks, use the native reader and enter the browser credential followed by the Windows credential. The terminal cannot unlock either vault. If a lock record is unreadable or ambiguous, preserve both vaults and the library for recovery.

WebView2 keeps its profile under `<data-dir>/webview/main` (main UI) and
`<data-dir>/webview/challenge` (verification window).

### Browser verification in the desktop window

When a WASM source asks for a Cloudflare/WAF-challenged or JS-rendered page,
the RPC call blocks while the window mode opens a second native window titled
**Verify &lt;host&gt;**. Solve the challenge there; the app then captures the
verified page HTML and cookies, stores them in the engine's WebView cache,
closes the verification window and retries the original RPC call. The web UI
receives the successful result without needing any native plugin. Closing the
verification window cancels the call with a clear error. Pages that are JSON or
plain text (for example chapter-list AJAX endpoints) are submitted as raw text
instead of the browser's viewer HTML, so source JSON parsing keeps working.

## Run it headless (browser UI)

```powershell
./tool/dev.ps1 serve
```

Then open <http://127.0.0.1:8787>. The task builds `app/build/web`, starts the
server with `--headless` and your normal data directory
(`%APPDATA%\dev.omnira\Omnira` on Windows), and serves both the UI and
the API on one origin.

Options:

| Flag / variable | Effect |
| --- | --- |
| `-Bind 127.0.0.1:9000` | Listen address (also `OMNIRA_BIND`) |
| `-Lan` | Use HTTPS and require a client certificate on every connection. See the setup below. |
| `-DataDir <dir>` | Use another data directory (also `OMNIRA_DATA_DIR`) |
| `-SkipWebBuild` | Require an already validated `app/build/web` build and fail on stale or missing assets |
| `-Watch` | Auto-rebuild and restart `omnira_server` via `watchexec` on `.rs`/`.toml` saves under `engine/` (skips `flutter pub get` and `app/build/web`) |
| `-AllowOrigin <origin>` | Pass `--allow-origin` to local `serve` without `-Lan` (same as `OMNIRA_ALLOWED_ORIGIN`) |
| `OMNIRA_WEB_ROOT` | Serve a different web build directory |
| `OMNIRA_ALLOWED_ORIGIN` or server flag `--allow-origin` | Allow one exact local development origin, including its port and without a trailing slash |
| `--dart-define=OMNIRA_SERVER=http://127.0.0.1:8787` | Point a separately served UI (for example `./tool/dev.ps1 web`) at the server |

For the normal app, open the URL printed by `serve`. The built UI and the API share an origin. Browser requests from other origins are blocked by default.

For hot restart with a separate development server, set `$env:OMNIRA_ALLOWED_ORIGIN = 'http://localhost:8080'` in the terminal launching `./tool/dev.ps1 serve`. Run `./tool/dev.ps1 web` in a second terminal and open that exact origin. If you browse with `127.0.0.1`, set the matching origin instead. Only grant this access to a trusted local development server. Clear the variable after testing.

### Auto-rebuilding the Rust server during development

Rust compiles ahead of time to native binaries rather than running on a JIT VM, so it does not offer general in-memory stateful hot reload like Flutter. Instead, use **incremental auto-restart** with a file watcher paired with Flutter's hot reload. Because `omnira-server` persists library, preference, and queue state in SQLite under `--data-dir`, restarting the server keeps your data intact.

Install [`watchexec`](https://github.com/watchexec/watchexec) (the maintained successor to `cargo-watch`):

```powershell
winget install watchexec.watchexec
```

Then run the Rust server and Flutter UI in two terminals from the repository root:

1. **Terminal 1 — Auto-rebuilding Rust server (skips rebuilding `app/build/web`):**

   ```powershell
   ./tool/dev.ps1 serve -Watch -AllowOrigin http://localhost:8080
   ```

   Pass `-DataDir "$PWD/.local/demo"` if you want an isolated library. Under the hood this runs:

   ```powershell
   watchexec -r -w engine -e rs,toml -- cargo run --locked --manifest-path engine/Cargo.toml -p omnira_server -- --headless --bind 127.0.0.1:8787 --allow-origin http://localhost:8080
   ```

   On every `.rs` or `.toml` save under `engine/`, `watchexec -r` stops the previous process, runs an incremental Cargo build reusing `engine/target/debug`, and restarts the server.

2. **Terminal 2 — Flutter web UI with live hot reload:**

   ```powershell
   ./tool/dev.ps1 web
   ```

   Open `http://localhost:8080` (matching `--allow-origin`). UI edits hot-reload in Flutter while Rust edits automatically rebuild and restart the backend in seconds.

**Keeping rebuilds incremental (without rebuilding from scratch):**

- Keep the profile, feature flags, and environment variables (such as `CARGO_PROFILE_DEV_DEBUG`) unchanged between runs. The workspace already defaults to `debug = 0` with incremental compilation enabled (see [Rust build measurements](engineering/rust-builds.md#measured-baseline)).
- Running `cargo run` directly via `watchexec` avoids triggering the `app/build/web` check/build performed by `./tool/dev.ps1 serve`.
- Edits confined to `engine/server` recompile only `omnira_server` instead of the full `omnira_engine` crate. If you do not change signatures or wire types in `engine/src/api.rs`, you do not need to rerun `./tool/dev.ps1 generate`.
- If `sccache` is installed globally, prefer leaving it off during tight single-crate edit loops: `sccache` speeds up cold and cross-worktree builds, but it can disable Cargo's per-crate incremental compilation.
- Only pass `--allow-origin` for a trusted local development UI, and never combine it with `--lan`.

## WiFi access on a trusted network

The default server only accepts loopback connections. WiFi access is a
separate headless mode. The switch under **Settings → WiFi Sync** enables
copying a command for the saved port. The server runs only after you start
that command on your computer. Each authorized device can read and change the
entire shared library and use its connected services. Only authorize devices
you control.

1. Prepare a server certificate for the computer's private IP address. Its
   subject alternative name must contain that IP. Use a certificate authority
   trusted by your devices. Keep the unencrypted server key readable only by
   the account running the server, outside the web build and the repository.
2. Use a dedicated private certificate authority for client access. Give
   each device its own client certificate and key in its browser or operating
   system certificate store. The client certificate needs client authentication
   usage. Keep the signing key offline. Every certificate issued for client
   authentication by a configured authority grants access.
3. Set the three paths below to existing PEM files in your terminal. Clear any
   development origin override. Start the server on the computer's private IP.

```powershell
Remove-Item Env:OMNIRA_ALLOWED_ORIGIN -ErrorAction SilentlyContinue
$env:OMNIRA_LAN_CERT = 'C:\private\server-chain.pem'
$env:OMNIRA_LAN_KEY = 'C:\private\server-key.pem'
$env:OMNIRA_LAN_CLIENT_CA = 'C:\private\trusted-client-ca.pem'
./tool/dev.ps1 serve -Lan -Bind 192.168.1.20:18787
```

4. Open `https://192.168.1.20:18787` on your device, substituting the actual
   IP and port. Select its client certificate. Stop if the browser reports a
   certificate error. The copied command uses `0.0.0.0` to listen across local
   IPv4 interfaces. Always browse to the actual private IP. Both endpoints
   must use loopback, private IPv4 or unique-local IPv6 addresses. Avoid port
   forwarding. Keep firewall access limited to your trusted network.
5. Stop the process to end sharing. Changing the switch or port in the app
   only affects the next copied command. If a device is lost, stop the server
   and replace the trusted client authority and remaining device certificates
   before restarting. There is no per-device certificate revocation list.

The CLI equivalent is `--headless --lan`. A missing identity, a development
origin override or a mismatched private key fails startup. Plain HTTP is never
used as a fallback. Run `python -B tool/test_lan.py engine/target/debug/omnira-server.exe`
after a debug server build on Windows to exercise the protocol on loopback.
The test uses temporary OpenSSL certificates and a disposable library.

## API

`POST /rpc` accepts `{"method": "<name>", "params": {...}}` and returns
`{"ok": true, "result": ...}` or `{"ok": false, "error": "..."}`. Method names
are the snake_case names of `omnira_engine::api`; the server injects the
database path and WASM sources directory, and encodes `Vec<u8>` values as
base64. Browser uploads send the selected name and bytes. A file name
never authorizes a path on the server.

After a successful JSON response with `Omnira-Document: 1`, the browser
can send files larger than 256 KiB to the same endpoint using
`application/vnd.omnira.document.v1`. A four-byte big-endian length
precedes up to 16 KiB of UTF-8 JSON with `method` and `params` (without
`data`), then the original bytes. This covers book imports, reviewed backup
and recovery operations, and the backup required to clear books. The server
streams into a temporary file before invoking the same reader operations.
The browser still holds the selected bytes and a request buffer. Smaller
files, older servers and legacy restore calls keep JSON. A failed transfer
never triggers an automatic second write.

Server-backed platform methods (`vault_read`, `vault_replace`,
`storage_backup_dir`, `storage_write_backup`, `font_save`, `font_read`,
`font_collect`, `prefs_get_all`, `prefs_set`, `prefs_remove`, `prefs_clear`,
`translation_save`, `translation_get`, `translation_list`, `translation_delete`)
persist app preferences in the library's `app_kv` table (onboarding,
theme, language, shelf view, repositories),
saved chapter translations (the library's `saved_translations` table),
Security & Privacy (Argon2id app lock and adult lock in DPAPI-encrypted `vault.json` on Windows), Tracking
credentials, Backup & Restore, EPUB export, backup folder writes, and custom
TTF/OTF reader fonts on the Windows server so state is shared identically across
WebView2 (`./tool/dev.ps1 app`), Chrome (`./tool/dev.ps1 serve`), and test
browsers.

### Configured backups

`storage_backup_dir` returns the opaque grant `server-backups` and the
folder label. Older grants still work. `backup_library_to_folder` accepts
the generated `name` and returns null after a successful export. The server
chooses the library and destination, validates the filename and writes a new
archive under its data directory. Duplicate names return `backup.exists`.
Invalid names return `backup.name`. The client sends no database path,
folder path or archive data. The previous `storage_write_backup` operation
remains available to older clients and shares the same file publisher.

At the 128 MiB archive limit, eliminating a base64 download followed by a
base64 upload removes about 341 MiB of encoded payload. This is a calculation
for an archive at the limit, excluding protocol overhead and compression.
See [choosing a folder](backup.md#choosing-a-folder) for the other platforms.

### Diagnostics

`runtime_diagnostics` takes no parameters. It reports database and WAL sizes, saved download and translation counts, and bounded cache metadata. A partial cache scan sets `sourceCacheTruncated`. A saved running job may be awaiting recovery. This call starts no workers.

With [local tracing](engineering/diagnostics.md) enabled, the RPC envelope can include an opaque `operationId`. Browsers cannot choose it. Only a verified CLI request for the registered profile can continue an existing terminal trace. The browser has no endpoint for configuring or retrieving the recording.

`library_diagnostics` takes `checkIntegrity`. The server opens its library
read-only, without creating, migrating or repairing it. With `false`, a
completed snapshot has status `counted`. The totals include local and linked
books, offline and unread chapters, categories, and all download queue entries
including paused and failed jobs. With `true`, the engine also runs SQLite
`quick_check(1)`, foreign key checks and book position and chapter checks.
Only a completed check can return `healthy`. These checks do not read every
book for content errors or validate backup archives.

The engine limits checks to two concurrent workers with a three-second
budget. A busy, timed out or unavailable database can be retried. Missing,
older, newer, damaged and inconsistent databases have separate outcomes.
An incomplete check omits counts. Keep the original data when investigating
an error. Never overwrite a damaged library with a new empty database.

`source_diagnostics` accepts `sourceId` and reads the installed registry.
Its report can identify which source you use. It contains the module ID,
version, language code, enabled state, recorded hash and permitted HTTPS
origins. It omits URL paths, queries, credentials, settings and book titles.
It does not execute or rehash the installed module. The app checks for
changes before copying and shares nothing automatically.

### Reading profiles and cover previews

`reading_statistics` takes a local civil day number since 1970-01-01. The
optional `insights` field includes [level, badges, activity mix, averages and
reading prompts](reading-insights.md). Clients can continue showing the
underlying activity when an older server omits it.

`wasm_source_cover_preview` takes `sourceId`, `expectedSha256` and `url`.
It returns a base64 PNG or null for a dropped request. The client shows the
existing fallback on null or `cover.unavailable`. See [catalog cover previews](cover-preview.md)
for cache limits, session changes and the difference between displaying and
explicitly saving a cover.

### Sync and Drive

Schema 19 moves the old `storage.cloudSync.v1` collection into SQLite. Use `cloud_load` to get local state and its revision. Edits include the revision they started from. After a stale result, reload before editing again. `cloud_enqueue_snapshot` captures the current positions locally. `cloud_sync_queue` and `cloud_sync_library` are explicit network operations. The latter batches up to 100 books per request and sends the optional manifest only when requested.

Schema 22 imports `syncConfig.v1` into device-local project and backup settings. Use `sync_config_load` for the settings view. It shows which keys are present and omits the keys themselves. Save a project with `sync_config_project`, change local settings with `sync_config_update`, and pass the current settings revision on each edit. A blank key can retain the saved key for the same project. A different project requires its own key. Explicit export includes public project keys. Keep the export private. Invalid legacy settings require review before connecting.

Use public HTTPS for projects. A local development project may use HTTP on literal `localhost` or `127.0.0.1` after saving it in the server's settings. Loopback always refers to the computer hosting the library. Sync rechecks the approved destination and key before every transfer. An authenticated request also requires a matching account origin.

Schema 23 imports [reading tracker](tracking.md) records into protected per-provider storage. The server migrates its own vault on the first tracker operation. Generic vault access to the retired tracking namespace is disabled. Read `tracking_accounts` with an optional book ID, pass the current account revision to search and change operations, and reload after a stale response.

Credentials belong to the configured project. A session saved without a project needs a fresh sign-in. Legacy queue summaries remain local. Capture a new snapshot to sync current positions. Local device registration does not grant remote access or revoke a provider session.

The [Drive workflow](drive.md) uses the engine for authorization and file transfers. `drive_preview` returns the restore report and a short-lived approval token. Use it exactly once with `drive_apply` or release it with `drive_discard`. Transfer IDs support cancellation and progress. Drive access and refresh tokens cannot be read through generic vault RPCs. Changing the account invalidates pending transfers and approvals.

### Translation jobs and source comparisons

Schema 20 stores background [translation work](translation-engine.md) on the
device. `translation_start` accepts a request with the approved settings
revision, book ID, chapter indices, glossary choice and an optional transient
API key. Background jobs read local chapters in Rust. Only foreground requests
include text. Poll `translation_state` for progress, use `translation_control`
for queue actions and retrieve a foreground response with `translation_result`.
`translation_bilingual` pairs paragraphs. Job state excludes API keys and
provider responses. The configured URL is contacted by the machine running the
engine, so a loopback URL on a WiFi client points to the host computer.

For a [source comparison](source-comparison.md), `wasm_compare_start` takes
a query, an optional current source ID and the selected installation IDs
with their SHA-256 digests. Pass the resulting token to `wasm_compare_poll`.
The server keeps WebView markers, pages and cookies private. An affirmative
reply for the current challenge requests native verification. The server
decides whether the page was verified. Unavailable sources do not abort the
rest of a search. Release the token with `wasm_compare_cancel` on completion,
replacement or navigation away.

### Download queue

Schema 18 migrates `downloads.v1` into ordered SQLite jobs and pending chapter selections. Opening the library never starts a transfer. A legacy record must match the linked book ID, title and chapter bounds. The engine keeps unrecognized rows in local recovery storage. A changed title may require selecting the chapters again.

- `downloads_load` returns a snapshot. `downloads_poll` takes the last revision and returns null if nothing changed. Neither call sends chapter bodies or source URLs.
- `downloads_add_books` accepts `bookIds` (1–128 distinct positive IDs, in selection order) and `unreadOnly`. Rust selects missing linked chapters, returning one redacted `queue`, a `selected` chapter count including existing eligible requests, and a `failed` count of whole books rejected because of limits, stale metadata or a conflicting stopped selection. Books without eligible chapters do not count as failures. Schedule `downloads_work` after a nonempty selection. Each page is an independent transaction. See [bulk downloads](library.md#bulk-downloads).
- A request to `downloads_add` that would resume additional stopped chapters fails with `downloads.paused`. The client can offer to resume or cancel the previous job. This also applies to work recovered from another process.
- `downloads_add` and `downloads_exclude` take a book ID and ordinals. `downloads_control` pauses, resumes, retries or cancels work. After an explicit start or resume, `downloads_work` schedules the Rust worker for the server library. It uses the server’s approved source directory.
- A chapter and its checkpoint commit atomically. The worker retries transient network failures twice with backoff. Cancelling, replacing the source or changing the selection invalidates the in-flight result. Incomplete transfers require explicit resume after a process restart.
- `downloads_verify` accepts the outstanding job token after the user requests verification. The server checks it before opening WebView2 and again after return. The browser never chooses the verification URL. A cancelled or unavailable WebView leaves the job retryable.

### Reader media

`reader_font_save` accepts base64 `data` and an optional expected `digest`.
It returns the validated digest, name and byte size. `reader_font_read`
requires the digest, optionally checks the saved name and size, and returns
base64 bytes or null for a missing copy. `reader_font_collect` takes a `keep`
list of digests and protects the active library selection. The older
`font_save`, `font_read` and `font_collect` calls use the same engine store.
Clients cannot choose a server filesystem path.

`validate_wave` takes the total audio byte `size` and a base64 `header`
containing the first 65,544 bytes, or the complete file if shorter.
It checks PCM framing and duration without persisting audio.

The server imports its legacy `preferences.json` file separately from the native
OS preferences import. Both fill missing keys and keep existing SQLite values.
Each import commits its completion record in the same transaction as its values.
Clearing preferences leaves that record intact. A failed import preserves the
old store for retry. Each source is limited to 16,384 entries and 16 MiB in total,
with at most 512 KiB of encoded JSON per value.

`chapter_health` takes a book `id` and a zero-based `start` index. Start at
zero, then use the returned `nextIndex` until it is null. The server inspects
up to 64 downloaded chapters per page. `totalChapters` and `missingOffline`
describe the whole book, while `scannedChapters` and `issues` cover this
page. Closing the sheet stops further requests. Chapter bodies stay in Rust.
Each finding includes a `reason` of `empty`, `unreadable`, `tooShort`,
`errorPage`, `html` or `replacements`. Short chapters carry `wordCount` and
`characterCount` (non-whitespace UTF-16 units). Encoding issues include
`replacementCount`. Flutter formats those values in the selected language
for both the sheet and copied reports.

Native and web use the same translation store. `translation_save` accepts the
original text with the entry so Rust can reject a result for an outdated
chapter. `translation_get` with `matching: true` checks the fingerprint against
the offline chapter. The management list reads indexed metadata and UTF-16
lengths. Older clients can still send a precomputed fingerprint.
The engine checks the old `translations/<book-id>/<index>.json` files on
upgrade, including when the first action is a backup.

`category_overview` reads the category names, member counts, smart category
counts and saved rules together. Pass `bookId` to check memberships for one
book. `category_rule_save` assigns the ID and revision for a new rule.
Pass the latest `updatedAtMs` to edit a rule or call `category_rule_delete`.
`apply_category_rules` runs the enabled rules in one write transaction and
returns the number of new memberships and the number of rules evaluated.
Both restore methods send typed `warnings` with a `kind` and `count` so the
client can display backup notices in the reader's language.

`shelf_query` takes a `query` with the active category, enabled filters,
sort order, tab display flags, optional search text and a limit from 1 to 128.
It reads one SQLite snapshot and returns filtered tab counts, ordered IDs
for the complete selection, the first page of summaries and an optional
resume book. Omit search or send null for a category view. Even an empty
search string opens global search. Built-in tabs use nonpositive IDs and
localized labels on the client.

Use `shelf_page` with a slice of those IDs to load further summaries in
order. `shelf_selection_categories` takes all selected IDs and counts how
many of those books belong to each category. If either returns `shelf.stale`,
refresh the query before retrying. `shelf_random` returns one book from the
whole library, or null for an empty library. None of these methods returns
chapter text or cover bytes.

Local reviews live in `book_reviews` and `chapter_reviews`. Use `review_get`,
`review_save` and `review_delete` with a book ID and an optional zero-based
chapter index. An omitted index selects the book review. The book page uses
`chapter_review_count` to avoid loading text before the reader opens the
`chapter_reviews` list. The engine migrates the old `reviews.v1` setting
transactionally and stores unreadable originals locally for recovery.
The replacement rows travel in version 7 library backups.

Saved quotes live in `saved_quotes`. Use `quote_count` for the Reading Hub
and `quote_list` with an optional literal search query for the gallery.
`quote_save` assigns an ID and timestamps to new quotes. An edit includes the
last known `updatedAtMs`, as do `quote_delete` and `quote_exports`. Refresh the
gallery after a conflict. Pass the theme's background, foreground and accent
colors as unsigned ARGB values to export a card. The response contains plain
text, Markdown and SVG rendered from the same revision. Version 8 backups
carry the cards separately so deleting a book keeps its quotes.

Drive tokens and Supabase sessions use DPAPI-encrypted rows in the Windows
library. The server and native app share these rows. A refresh can only replace
the session that initiated it. Signing out prevents older copies being imported
again. Ordinary preferences and library backups exclude these credentials.
`community_*` RPCs use the [configured project and protected session](community.md).
The UI reads typed profiles. The browser has no cloud token read, write or
refresh RPC. Use `cloud_sync_configured_queue` or `cloud_sync_configured_library`
with `revision`, `configRevision` and `approvedUrl`. The latter also requires
`includeManifest`. Upgrade the server and web build together.
`GET /health` reports the active data directory and web root.

The Flutter web build reaches this API through `app/lib/bridge/http/http_api.dart`.
Its model classes are generated from the FRB bindings with
`python tool/gen_http_models.py`; rerun it after changing Rust wire types.

### Reading rules and translation settings

SQLite schema 17 imports `translation.settings.v1` into `reading_rules`,
`reading_preferences` and `reading_server`. The web UI and native app use the
same Rust validation and matching code. A server preference belongs to this
library on this machine. [Version 10 backups](backup.md#reading-rules) carry
ordered rules and notes and omit the provider configuration.

| RPC method | Parameters | Result or action |
| --- | --- | --- |
| `read_prepared_chapter` | `id`, zero-based `index` | Reads the original chapter and its rules from one snapshot. Returns `title`, `original` and nullable `display`. Use the original if display is null. |
| `prepare_text` | `bookId`, `text`, `glossary` | Applies filters and replacements, then optional glossary substitutions. Returns text or a rule error. |
| `reading_preferences` | None | Returns ordered `rules`, optional `server` and the shared `revision`. |
| `reading_rules_revision` | None | Reads only the current revision, even when damaged rule or server rows cannot be decoded. |
| `reading_rule_put` | `entry`, `revision` | Creates a rule when `entry.id` is an empty string. A nonempty ID edits an existing rule. |
| `reading_rule_remove` | `id`, `revision` | Deletes one rule. |
| `reading_rule_move` | `id`, `direction`, `revision` | Moves one position within the same scope and kind. Use `-1` for up or `1` for down. |
| `reading_server_set` | `server`, `revision` | Saves provider metadata or clears it with null. Keep API keys out of this request. |
| `reading_reset` | `revision` | Clears all reading rules and provider settings after explicit confirmation in the UI. |

Every successful write returns the updated settings snapshot. Send the
revision that the user edited. On `rules.stale`, reload the list and let the
user review the changes before trying again. For a confirmed reset after a
failed load, `reading_rules_revision` supplies the revision if none is
available. Reset still checks the revision inside the write transaction.

The engine releases the chapter snapshot before running user patterns.
An unchanged chapter or a preparation failure yields a null `display` for
offline reading. Translation uses `prepare_text` and stops on a preparation
error. See [pattern compatibility and limits](translation.md#compatibility-and-recovery).

## Limitations

- On Windows, both `--window` (`./tool/dev.ps1 app`) and `--headless`
  (`./tool/dev.ps1 serve`) run the native WebView2 verification window on demand
  when a WASM source needs Cloudflare/WAF verification or JS rendering. Pass
  `--no-webview` (or `OMNIRA_NO_WEBVIEW=1`) on headless CI machines without
  a desktop display. On non-Windows hosts, WebView verification is currently
  unavailable in headless mode.
- The Listening Player uses the browser's native Web Speech API
  (`window.speechSynthesis`) for voice selection, rate/pitch, paragraph
  stepping, sleep timer, and chapter queue progression in Chrome, Edge, and the
  WebView2 desktop window. You can also select a [custom speech server](speech.md).
  After approval, Rust sends one short passage at a time and validates the PCM
  audio before the browser plays it. A saved profile never grants approval.
- The default server accepts loopback connections only. Host and origin checks protect browser requests. Other programs running locally can still call the default API. LAN mode also requires a trusted device certificate. Run the server only on a trusted device.

