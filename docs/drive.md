# Google Drive backups

Drive is optional. Reading, local backups and local restores work without a Google account. A [NextReader backup](backup.md) can include offline chapters, highlights, reading history and private notes. **The archive is compressed and unencrypted.** Approve an upload only if you want Google to store that content.

## Connect

1. On Windows or in the local server browser, save a Google **Desktop app** OAuth client ID for a project with the Drive API enabled. Use the same Google project to access its existing [private app data folder](https://developers.google.com/workspace/drive/api/guides/appdata).
2. Choose **Sign in with Google**. Open the link in the system browser on the computer running NextReader. Only the `drive.appdata` scope is requested. Keep the sign-in link private.
3. Return to NextReader and choose **Finish connecting**. Provide the client secret if the client requires one. If needed, paste the full callback URL or the authorization code from this attempt. Start again after five minutes, cancellation, a host restart or a failed code exchange.

The [desktop authorization flow](https://developers.google.com/identity/protocols/oauth2/native-app) uses PKCE and a temporary listener on a random local port. The engine checks the exact callback address and a one-use state value. A manual code still requires the matching in-memory PKCE verifier. A callback alone cannot establish a session. Android uses **Use an access token** for this workflow. It does not use a desktop loopback redirect.

Tokens go to the host’s credential store. They are excluded from backups. Refresh requires a refresh token and client ID. A transient failure keeps the existing session for retry. An expired or revoked refresh grant clears that session. Disconnect removes the local credentials and pending approvals. It leaves the remote files and Google account permissions in place.

## Transfer and restore

- **Upload .nrb backup** exports a committed library snapshot. The engine streams small files as multipart uploads. Above 5 MB it opens a [Drive upload session](https://developers.google.com/workspace/drive/api/guides/manage-uploads) and streams one request to the validated provider endpoint. After an interruption, list backups before retrying. A request may have reached Google even if its reply never arrived. A retry starts a new upload.
- **List Drive backups** lists private `.nrb` files. The engine checks the file’s name and storage space again before downloading or deleting. Deleting a Drive backup permanently removes that remote copy.
- A restore downloads at most 128 MiB into a temporary file on the host. Check the preview before approving. Approval uses that same open file exactly once. Cancelling, disconnecting or waiting ten minutes invalidates the preview. A new preview is necessary if the engine restarts or the account changes.

The engine allows one active transfer per library. Up to four pending previews can share 256 MiB per host process. Archive bytes and credential responses stay outside the Flutter presentation layer.
