# Reading trackers

Use **Tracking** in Settings or More to connect an account on Android, Windows or the Windows-backed web app. Open **Tracking** on a book to manage that book’s links. Opening either screen reads the library without contacting a tracker. A service can receive a title query, an account verification request or a progress update only through a chosen action or an automatic update you enabled.

The browser sends sign-in details to the Omnira server running the library. Only enter credentials on an Omnira installation you trust. When you use a custom tracker, check its destination too.

## Connect a service

Choose one account per service. Use the field matching the credential you received.

- **AniList** accepts a pasted access token. To get one in your browser, open developer settings from the sheet, register a public client with the displayed PIN redirect address and enter the client ID. Choose **Open AniList**, approve and paste the token. If you already have an authorization code, you can exchange it using the client ID and secret in their separate fields.
- **MyAnimeList** accepts an access token, a refresh token with its client ID, or browser approval. Register the exact redirect `http://127.0.0.1:48652/nextreader/mal`. The browser must run on the same device as the engine for that callback to work. A browser on another device can use the pasted token option. Approval expires after two minutes. Choose **Cancel** or close the sheet to stop waiting.
- **Kitsu** accepts an access token, a refresh token, or an email or username and password. The Rust engine exchanges the latter credentials with Kitsu. The password is never saved.
- **MangaUpdates** accepts a session token. The editor offers standard list statuses and chapter progress. It leaves custom lists and ratings alone.
- **MyNovelList** connects to a compatible v1 server you choose. Enter a public HTTPS origin with the default port and no credentials, path, query or fragment. Read the normalized address before choosing **Trust and connect**. This sends your API token to the approved origin. The integration uses the server’s `/api/v1/novels` collection, search, item lookup and progress endpoints.

The engine verifies the account before saving a token. The app clears submitted secrets from the input fields. A connected Kitsu or MyAnimeList account offers **Refresh OAuth token**. The replacement must verify as the same account, which preserves its links. Refresh is manual.

## Link and update a book

1. Open a book’s tracking page and select a connected service. Edit the prefilled title as needed. Choose **Search** or submit from the keyboard to send just the query to that service. The sheet shows up to 20 results.
2. Select a result and confirm **Link title**. This reads the remote entry and saves a local association. The online list stays unchanged.
3. Reopen the linked service to review the last known entry and locally completed chapters. Choose status, chapter and an optional score from 1 to 10 when supported. **No change** preserves the online rating. Provider scales differ, so displayed scores can be rounded.
4. Choose **Send update** and confirm the destination, account, book and progress. Moving progress backward prompts a separate warning. The first send can create an online entry. If the online entry changed, choose **Refresh entry**, then review the latest values before trying again. After any network or storage failure, check the online entry before retrying.

**Automatic updates** require a linked book and an existing remote entry. Turning them on requires confirmation. When you finish a chapter, the engine can advance that book while the online status is Reading or Rereading. It skips incognito sessions, invalid chapter counts, missing entries, inactive statuses and backward moves. Finishing the current last chapter never marks a book complete automatically. The engine does not send chapter text, source URLs or the entire local library. A missed update stays skipped. Manual refresh and send remain available.

**Manual progress review** lets you select up to 25 linked books on one
account. The preview uses the last known tracker entries. It contacts the
service only after confirmation and sends one eligible chapter advance at
a time. An absent, paused, finished, ambiguous or already current entry
needs no batch write. Use its individual editor to review a different
status or score. If a link or progress changes, review again. Stopping
prevents the next request. If the connection drops during submission,
refresh that book before retrying. Earlier confirmed advances remain.

**Unlink book** removes the local relationship and stops automatic updates. **Disconnect** removes the service’s token and all its local links. Both actions preserve the online reading list and local books. Revoke a token with its issuer to invalidate it.

## Storage, recovery and verification

- The tracking v1 operations live in `engine/src/data/tracking.rs` with typed requests in `engine/src/domain/tracking.rs`. Both app transports use those operations. Flutter renders the requested book’s link, provider capabilities and public account details. It opens browser URLs and polls a pending callback once a second. Tracker networking, browser callback verification, account verification, status and score conversion, error codes, progress rules and persistence belong to Rust.
- Schema 23 stores one encrypted snapshot per account, excluded from portable backups. Each snapshot holds a maximum of 2,000 links and 1,048,576 UTF-16 code units. The library uses the device credential store. A revision check prevents an older sheet from overwriting a newer change. If an update expires, reopen Tracking. Requests for the same provider are serialized across processes without keeping a write transaction open during network calls.
- The main native library can import prior `nextreader_tracking` provider records. Migration removes an original only after a successful import and a check that it has not changed. An unreadable record leaves the original available for repair and retry. Choosing **Disconnect** explicitly discards that local connection and prevents an old import from restoring it. The browser has no endpoint for reading a legacy vault or importing an account record.
- The shared Rust HTTP adapter restricts tracker requests to approved HTTPS destinations, refuses redirects and limits each request to 15 seconds and each response to 512 KiB. Provider diagnostics and response bodies stay out of user-visible errors.
- From `app`, run `flutter test --no-pub test/tracking test/track_route_test.dart test/l10n/workflow_labels_test.dart test/bridge/http_api_test.dart`. The native suite includes `integration_test/tracking_service_cases.dart` for migration, stale changes, reopen, unlink and disconnect. Rust tests use synthetic provider replies. These checks do not require a live account and do not establish current compatibility with production provider endpoints.
