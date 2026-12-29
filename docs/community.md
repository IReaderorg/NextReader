# Community accounts and publishing

Local books, notes, reviews and reading statistics work without a Community
account. Open **More → Community Hub** to use an online account. Opening the
hub can fetch the public Discord widget. If it is unavailable the other
features remain usable. A configured project can supply announcements and
public collections. Signing in enables account features.

## Choosing a project

Use the project's URL and public client key in Sync settings. A single
project can serve all roles. Existing installations with per-role endpoints
retain them. A session is bound to the exact normalized Auth project. Other
projects can serve public data anonymously. Account operations there need
the same origin as Auth. Recheck the project and sign in again after
changing servers or importing a session without an origin.

A deployment can supply initial `SUPABASE_URL` and `SUPABASE_ANON_KEY`
build settings or role-specific `SUPABASE_<ROLE>_URL` and
`SUPABASE_<ROLE>_KEY` pairs. Roles are `AUTH`, `READING`, `LIBRARY`,
`BOOK_REVIEWS`, `CHAPTER_REVIEWS`, `BADGES` and `ANALYTICS`. Only public
client keys belong here. The optional Feature Store reads its catalog from
a configured `PLUGIN_REPO_URL` or migrated setting. With no catalog the
store reports that it needs configuration. Browsing the catalog never
executes plugin code.

Local reader runs and builds (`./tool/dev.ps1 preview`, `windows`, `android`,
`serve`, `app`, `apk`) automatically include the ignored
`.local/ireader-community.json` defaults when present (pass
`-NoCommunityDefaults` to omit them). Tests, verification probes, LAN mode and
isolated workspaces always omit local community settings. Signed GitHub
releases build with the same public IReader Supabase and `COMMUNITY_PROXY_URL`
repository secrets via `tool/release.py defines`. The file and release secrets
may contain only the public client variables above and `COMMUNITY_PROXY_URL`
for the IReader Worker. Never include a service key, private webhook, password
or account token. A configured web build cannot be reused for a default run.
Restoring defaults in the app requires an explicit action.

Supabase account calls go directly to the configured project. Use **Test**
to contact its Auth settings endpoint. Translation sharing uses the Worker
and has a separate health check. Discord posts go to the configured Worker
at `/v1/webhooks/discord` or to the Auth project's `discord-webhook` function
when no Worker is set. Neither receives a signed-in user token from the
sharing action. Review the destination and public content before posting.
An interrupted post may already have arrived. Check Discord before retrying.

Public service URLs require HTTPS. Local development with a Supabase
fixture also permits an explicit HTTP loopback project. In server mode
loopback is the machine running Omnira.

**Profile and rankings.** Updating a profile image stores its public HTTPS
address. Loading an avatar or cover is separate. Personal donor standing
uses the existing `get_user_donation_rank` and `get_user_donation_badges`
functions. Without an explicit rank, the reader looks for the account among
the first 1,000 donors. Missing rank data stays unknown. Automatic refresh
updates public lists only.

**Artwork.** The Discord relay can submit images but cannot read the channel.
The gallery shows submission details from the current session. Open the
community collection separately to view approved Supabase artwork. A
book-specific search sends the title after confirmation. The native Google
model picker sends the supplied key to list available models. The prompt,
book and character stay local until the user requests generation.

**Spirit Stones.** Owned titles use the existing IReader `user_titles`
records. The original debit function can charge for duplicate ownership.
The optional [guarded title purchase migration](../supabase/omnira_title_purchase.sql)
adds a signed-in purchase check and enforces one active title per account.
It requires operator review and deployment on the Auth project. It does
not change purchases made by other clients using the old function. The
Omnira shop displays prices without enabling purchases if the guarded
function is absent. No live purchase or deployment is recorded here.

**Personal sync.** Sign in to the selected personal project or explicitly
link an existing account. Only selected fields participate. A book match
uses the source and key or a local digest. Legacy anonymous, URL-derived
accounts are excluded. Explicit recovery can read an authenticated
`synced_books` fallback when the selected account has no manifest.
Choose the missing books to recover and review the selection before
adding them. A changed plan requires a fresh review.
Supported favorites with no chapter metadata stay pending. Drive and
WebDAV use `sync_manifest.json`. Drive visibility depends on the OAuth
app folder. WebDAV credentials are confined to native clients.

## What leaves this library

- Signing in submits the entered email and password to Auth. The visible
  profile contains account information. Session tokens stay in the engine
  after login. Use **Sign out** to remove the local session even if remote
  revocation fails. Sign-out preserves local books and edits.
- Opening a local review keeps its book title private. **Find community reviews**
  sends the title to search the project. Before you publish, the app shows
  the account, destination and public review. Changing the account, project
  or draft requires fresh approval. A local spoiler flag does not hide the
  published text. On older servers, local reviews remain available and
  publishing requires an update.
- Reading statistics are sent only after approval. The engine calculates
  aggregate activity locally. Profile changes, reviews, stories and other
  submissions are separate actions. Treat published material as visible to
  the audience of that project. Moderation privileges require a fresh
  server check.
- **Sync glossaries** lets you review the account, destination, book titles,
  terms and notes locally. Choose the entries to upload, including any
  disabled entries you want to share. Search only changes the view. Older
  hosts support whole-glossary approval only. Selected entries are private
  on the approved project. A sync writes up to 50 entries
  per request. Keys combine account, book and source term. Duplicate keys
  and outdated edits are rejected. A partial failure can leave accepted
  batches on the server. Review changes, then retry to update the same
  entries. This action never deletes remote entries or changes local rules.
- Gallery images are requested by approved record ID. The engine verifies
  the record before fetching a bounded image. The gallery cannot be used
  as a general network proxy.

## Native and web contracts

Flutter calls `EngineCommunityRepository` through the application scope.
Native bindings and the server's `community_*` methods use the same Rust
operations. The browser sends operation arguments. The server chooses its
own library, project and credential store. The previous raw cloud session
replacement and project-connection RPCs have been retired. Rebuild the web
client and server together. Explicit sync settings exports can contain
public project keys. Keep them private.

The engine limits provider JSON replies to 4 MiB, requests to 2 MiB and
paged reads to 200 rows per request. Profile reuse is limited to 60 seconds
and is checked against the session and settings revision. A late refresh
cannot revive a signed-out session. Errors use stable codes and localized
messages. The UI never needs the provider's raw error body.

The local HTTP fixtures cover session handling, publishing and provider
failures. A production Supabase project's table permissions, email delivery,
moderator roles and payment reconciliation still require operator testing.
