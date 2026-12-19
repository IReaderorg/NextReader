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

The engine contacts configured services directly. A legacy proxy setting
can survive a settings transfer. It does not forward account credentials
to that proxy. Public service URLs require HTTPS. Local development with a
Supabase fixture also permits an explicit HTTP loopback project. In server
mode loopback is the machine running NextReader.

## What leaves this library

- Signing in submits the entered email and password to Auth. The visible
  profile contains account information. Session tokens stay in the engine
  after login. Use **Sign out** to remove the local session even if remote
  revocation fails. Sign-out preserves local books and edits.
- Opening a local review keeps its book title private. **Find community reviews**
  sends the title to search the project. Publishing shares the selected
  review details. A local spoiler flag does not hide the published text.
- Reading statistics are sent only after approval. The engine calculates
  aggregate activity locally. Profile changes, reviews, stories and other
  submissions are separate actions. Treat published material as visible to
  the audience of that project. Moderation privileges require a fresh
  server check.
- **Sync glossaries** asks before sending all glossary terms, including
  disabled terms, notes and applicable book titles. They are saved as
  private entries on the approved project. A sync writes up to 50 entries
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
