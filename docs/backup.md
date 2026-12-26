# Omnira library backups

Keep a private copy of your `.nrb` file. A backup includes the book text, reading history, highlights and private notes in the library. It is compressed and **unencrypted**. Only import backups you trust. Use [IReader backup import](legacy-import.md) for files exported by IReader.

## Choosing a folder

After you choose a backup folder, **Create Backup** writes a new file there.
Rust streams the snapshot to a temporary file, syncs it and publishes it
without overwriting an existing archive. If a folder moves or its permission
changes, choose it again. A failed export keeps the previous selection.

- On the desktop, the selected directory must still match its original
  canonical path. This catches a redirected directory. A new ordinary
  directory at exactly the same path cannot be distinguished by that grant.
- On Android, Rust stages the file in the app cache. The system document
  provider receives a copy through the selected folder grant. The app removes
  the private staging file after the handoff, including when access is revoked.
- In the browser or WebView2, the configured folder is the server's
  `backups` directory. Only the new filename travels over the network.

**Save backup as…** still opens the ordinary save flow and transfers the
archive to the client. The configured folder stays selected.

Under **Sync & Cloud Backup → Local backups**, **Include book covers** controls
stored images in manual archives, including Save As, folder saves and
[`nextreader backup create`](engineering/transfer-cli.md). The default is on.
Turning it off leaves source links in the archive and keeps the original
images in your library. Google Drive backups still include stored covers.

## Scheduling local backups on Android

On Android 10 or later, open **Sync & Cloud Backup → Local backups** and turn
on **Scheduled local backups**. Review the destination, interval, copy limit
and cover choice before selecting **Start backups**. Old settings and folder
permissions cannot start a schedule. The first file can be created as soon
as you approve it. Android may defer subsequent runs, including when space
is low. The default interval is 24 hours and the default limit is five files.

Scheduled files go only to **Download/NextReader Backups** on the device's
primary shared storage. This is separate from the manual backup folder.
These **unencrypted** files include books you add later, offline chapters,
reading history and private notes. Anyone or any app with access to that
folder may be able to read or sync them. Choose the cover option separately
for this schedule. Changing the manual switch leaves an active schedule alone.

Use **Refresh** to see the schedule status. By default the schedule stops
after the approved number of successful saves, even if you later move the
files. To change the interval, limit or image choice, stop and start again.

Android 11 and later also have an optional rolling schedule in development.
It can send older copies from that schedule to Android's trash according to
the count, age and size you approve. Omnira publishes and checks the newest
copy first and always keeps it. Moved or changed copies can interrupt
rotation. Check the files before approving another schedule. This behavior
still needs device verification.

App lock prevents scheduling, even during an unlocked session. Enabling the
lock, approving a local or Drive restore, changing the active library or
updating the app invalidates the grant. An interrupted or uncertain write
can also stop the schedule. Review the folder, save a manual backup and
stop the old schedule before approving a new one. Check the files yourself
after a crash. A completed file can remain even if the app did not confirm
the final count. Android handles expiration of unidentified pending files.

On other platforms use manual backups or the CLI. This feature does not
grant a desktop server or the browser access to Android storage.

## What travels with the library

- Book titles, authors, optional cover images, chapter order and offline text
- Saved chapter translations, language pairs, original-text fingerprints and update times
- Global and book-specific [reading rules](translation.md), including replacements, filters, glossary terms, notes and enabled states
- Local book and chapter reviews, including ratings, review text, spoiler flags and update times
- Saved quote cards with their attribution, style and edit times, including cards from removed books
- Chapter availability, read flags, bookmarks, addition and visit timestamps, favorites and reading positions
- Highlight colors, quotes, notes, original text positions, passage context, edit revisions and timestamps
- [Timed reading and listening sessions](statistics.md) and the daily, weekly and monthly goals you saved
- Collections, including empty collections, book memberships and category rules
- Linked source IDs, book and chapter URLs, synopsis and any downloaded chapters
- Pending chapter selections for linked books, restored in the paused state
- Your explicitly chosen strategy for resolving sync conflicts
- IReader source IDs, book and chapter keys, descriptions, saved URL references, original category names, chapter metadata and pending books without chapter records

The exporter reads one committed SQLite snapshot. Reading or editing the library later leaves the backup unchanged. It omits account credentials, extension code, source installations, app settings and the database file. Stored URLs stay inert during import. A chapter missing its offline text remains unavailable. Cleared history stays cleared, even when a book has a saved resume position. Libraries upgraded from v1 or v2 keep the known visit for each book. Older chapters without an addition date stay out of recent additions.

For new local books, the optional `details_v1` book field carries an
imported description, subjects, publisher, language and series. It does
not change matching. A restored duplicate keeps its existing details.
Older readers may discard this optional field when restoring or exporting.
The database migration to schema 49 and cross-version restores still need
verification.

Version 15 carries a known publication status or last catalog update for a
book, including pending IReader books. If both values are unknown throughout
the library, export keeps the earlier format. A pending book keeps each known
value when a later import supplies its chapters without that information.
Earlier readers need an upgrade to open version 15 archives.
Version 16 also preserves pinned and archived books. Manual category order
and hidden empty categories are included when categories are selected.
Existing category layouts take precedence during a merge. A custom export
may omit selected sections. Keep a separate full copy before removing books.

Version 17 carries reviewed links between editions. Version 18 also carries
saved media titles, their public catalog addresses, illustrated reading
positions and illustrated chapter bookmarks. These formats are in development.
Use a matching reader to restore them. A library without these records keeps
the earlier format.

Version 19 preserves original IReader genres and chapter upload dates when
present. Genres remain separate from library categories. Date Uploaded can
differ from Date Fetched. An active chapter mapping uses its provider's
upload date, while the original date remains available for rollback. Older
clients require an upgrade for these archives. Keep a pre-upgrade backup
until the schema 53 migration and version 19 recovery have been tested.

Restore matches illustrated pages to the original work and provider. It keeps
local positions and bookmarks and adds missing ones. Video files, player
sessions, playback positions and source permissions stay on the original device.
Opening a restored title may require installing its provider and approving access.

**Clear all books** requires saving a full backup including covers, selecting
that same file and confirming the current counts. The engine rejects changed
or incomplete snapshots and protected work. It also checks that the archive
can reconstruct the portable data before committing the change. Clearing
the library also removes per-book update policies and image layouts. The
backup cannot restore those two device preferences. If either changes
during review, the app requires a new confirmation. Categories, general
app settings, account credentials and unrelated statistics remain. This
action does not permanently erase a database or delete cloud data.

## Reviewing and merging

Preview verifies the entire file and reads the destination without writing to it. It reports new shelf books, duplicate entries and the number of newly imported chapters without offline content. Collections and pending IReader metadata are reported separately. Preview works before the first launch of a library.

Applying verifies the file again and checks for duplicates under a SQLite write lock. If the file or destination changed after preview, the counts can change. All imported records and links commit together. Any failed insert rolls back the merge. You can retry without clearing the library.

Matching uses the same digest as normal import. Two books with the same title and different chapter text can coexist. Local books use title, author, chapter headings and text. IReader books use source ID and book key. Linked books use a separate identity based on the exact source ID and canonical book URL. A [reconnected IReader book](legacy-import.md#reconnecting-a-restored-book) matches either its original IReader identity or its active linked identity. Existing matches keep their content, reading positions, bookmarks, notes, favorites and memberships. Annotations are imported only for books that are being added. A repeated entry in the file is skipped after its first occurrence. Collections with identical names are reused. An IReader record with no chapters stays off the shelf until an import supplies its chapters.

## Recovering missing text

In **Recover missing text**, choose a local Omnira or NextReader `.nrb`
archive. Select the books to repair and review the number of chapters.
This separate operation fills empty, unavailable chapters from text already
in that backup. On Android approval stops scheduled backups.

Only original IReader keys or matching linked book and chapter URLs qualify.
The reader skips missing identities, changed providers, active or paused
download jobs, illustrated chapters and chapters that already have a copy.
It keeps progress, bookmarks, notes, existing text and grants. If the file
or the eligible entries change, review the selection again. Ordinary
**Restore** continues to skip matching books.

For a completely missing illustrated chapter, use **Recover illustrated
chapters** with a local `.nrb` file. Select the books and confirm the number
of chapters. Only original, unambiguous linked books qualify. The reader
restores each chapter’s pictures and accompanying text together. It skips
existing text, stored pictures, changed providers and books with pending
downloads. You cannot use this to replace a damaged page in a chapter
that still opens. Previous approval for text recovery does not apply.
On Android, accepting the review stops scheduled backups.

This workflow is in development and requires matching app and server
versions. [IReader ZIP and Protobuf recovery](legacy-import.md) remains
available separately using the same picker.

## Linked books

A linked book can be on the shelf before any text has been downloaded. Restoring it keeps the original table of contents, including chapters without offline data. You can read stored chapters offline. Refreshing a book or downloading additional chapters requires the matching approved source. Restoring a backup never installs a source or contacts its website.

Refreshing updates the metadata and chapter names. Existing chapter URLs keep their positions, downloads, bookmarks and read state. New URLs are appended in source order. A chapter omitted by the source remains in the library. Evicting one downloaded chapter clears only its offline text.

The engine accepts HTTPS URLs on the default port. Chapter URLs must share the book origin. Fragments, user credentials, IP addresses, single-label hosts and reserved local suffixes are rejected. The engine validates these keys without resolving DNS. Query strings are part of the identity and may contain sensitive data, so keep backups private. IReader imports retain their original keys separately. A numeric source ID or a matching title alone cannot establish a safe match to an installed source.

After changing sources, a book can have both linked and unlinked chapters. Each linked chapter retains its own local position, even when the source lists chapters in a different order. Restoring preserves the active chapter links, original IReader keys and detached chapter data. The previous link set used for one-step undo stays on the original device.

Remote covers use the same stored image field as imported books. New remote covers must be static JPEG or PNG images from the active source's approved HTTPS origin. The engine checks the source revision after decoding. A failed replacement keeps the previous cover. Archives include the image bytes and restore them offline.

## Highlights and notes

A highlight stores the selected quote, up to 32 Unicode characters on either side and a checksum of the original chapter. Removing a downloaded chapter keeps this small amount of text along with the note. Deleting a book deletes its annotations. Backups created before deletion still contain the saved passages.

Text selections use the original chapter's UTF-16 offsets. The start is inclusive and the end is exclusive. Both ends must be whole grapheme boundaries, so a combined emoji or accented character stays intact. The reader verifies the quote before highlighting. After a chapter changes, it looks for exactly one match for the passage with its saved context. If the text is unavailable, missing or ambiguous, the note retains the quote and explains why the reader cannot highlight it. Downloading the chapter again lets the reader check it again.

Restoring assigns fresh local book and annotation IDs. Edit revisions prevent an older editor from overwriting or deleting a newer note. Reviewing a backup reports the number of annotations that would be added.

## Category rules

Restore finds categories by name, even if they have different internal IDs on another device. A rule retains its identity, enabled state and last edit time. A newer edit of the same rule in the same category wins. A tie or an ID collision with a different category leaves the local rule unchanged.

The preview reports the number of rules in the file. Restoring rules does not run them. Use **Apply** in **Categories** to add matching books to their categories. Applying a rule again keeps existing memberships and adds only new matches.

## Sync settings

Version 12 adds one optional record for your conflict preference. Preview reports the incoming preference only if this library has no explicit choice. Restore keeps any existing choice. Older backups leave it unchanged.

Accounts, tokens, pending sign-ins, trusted devices, sync queues, conflicts and remote activity stay on their original device. Restoring never contacts a provider or resumes pending work. See [Drive backup and restore](drive.md) for private file handling and approval.

Schema 54 remembers fingerprints of agreed or disputed bookmarks on this device only. Personal sync keeps new bookmarks and asks you to resolve disputed removals when it knows a bookmark was previously present. Existing synced libraries also hold differences on the first sync after upgrade. Other devices can still change their copy. Review again after an interrupted save. Keep a separate copy of the pre-upgrade library for rollback because older builds cannot open the upgraded database.

## Pending downloads

Version 11 adds pending chapter selections in queue order. Earlier versions leave the local queue unchanged. Preview reports the number of jobs in the archive. Restoring a job matches the linked book by source ID and book URL, then resolves each chapter by URL. Chapters already available, already queued or absent from the matching book are skipped.

New or extended jobs stay paused until you resume them. Restoring a duplicate selection leaves an existing job running. Attempt counters, failures, worker IDs, verification requests, cookies and credentials stay off the archive. No source executes during restore.

## Reading rules

Version 10 stores rules in their saved order. You can back up global rules even with an empty bookshelf. A book-specific rule refers to the book’s one-based position in the archive. Restore maps it to the added or matched book, even when local book IDs differ.

Preview counts the rules in the file, including duplicates of local entries. An existing rule wins when scope, kind, source text, case mode and regular-expression mode match, even if the local rule is disabled. Restore appends new rules in archive order and assigns fresh IDs on unrelated ID collisions. Restoring the same file again keeps a single copy. The merge stops if the combined list exceeds 512 rules or the enabled expressions exceed the [matching limits](translation.md#limits-and-recovery).

The archive includes rule notes and disabled filters. It omits the device’s translation server, language defaults, model, custom instructions, credentials, edit revision and legacy recovery data. Language pairs attached to saved translations remain portable. Versions 1–9 contain no reading rules and leave local rules unchanged.

## Saved quotes

Quote cards have their own identities. You can back them up or restore them with an empty bookshelf. Restoring the same card twice keeps the more recent edit. A tie leaves your existing card unchanged. Preview and restore both check the combined limit of 500 unique cards. If a merge would exceed it, the whole merge stops before dropping any cards.

The preview counts saved quotes, reviews and translations in the file. These counts include records you may already have.

## Local reviews

The backup contains one review per book and one per reviewed chapter. Restore maps them to the destination library, including chapters that have moved within a linked book. Existing reviews win when the timestamps are equal. A newer review replaces an older one. Chapters without a matching identity are skipped. Restoring a local review never publishes it.

## Saved translations

The export includes saved translations even if you have not opened **Saved translations** since upgrading. Restore assigns each translation to the corresponding chapter in the destination library. When a book is already present, matching chapters keep the newer translation. A changed original can prevent a translation from being reused. API keys and active translation-job identities stay out of the archive. Restoring a saved translation never authorizes publication or another translation request.

## Reading sessions and goals

Preview reports the number of new or longer sessions that would merge, even when no books need to be added. Repeated sessions keep the greatest recorded duration. A conflicting identity stops the merge. Existing goal settings win, including a deliberate choice to disable every goal. An unset library takes the saved goals from the file.

Removing a book leaves its dated statistics in the log. A backup may therefore contain only activity or goals. If a linked book on this device has fewer chapters than the copy in the backup, its local chapter list stays intact and the additional session time remains in the statistics. Restoring an old backup can bring back previously reset activity.

For duplicate books, the reader looks for the original IReader source,
book and chapter keys first, then an exact active source and chapter URL.
Two identical chapter titles do not select a match. If the order has changed,
the session follows the matching chapter. A conflicting session identifier
stops the merge. A change to the matching links after review requires a new
preview. Text, bookmarks, notes and positions on duplicate books stay local.

## Format and limits

The header contains the ASCII bytes `NextReader`, byte `0x1a` and a version byte. The exporter selects the lowest version that preserves the library. Older readers can reject unsupported versions before importing anything.

| Version | Adds |
| --- | --- |
| 1 | Local books, categories, memberships and legacy metadata |
| 2 | Linked books and chapters |
| 3 | Annotations |
| 4 | Migrated book identities and chapters without active links |
| 5 | Reading goals and sessions |
| 6 | Saved chapter translations |
| 7 | Local book and chapter reviews |
| 8 | Standalone saved quote cards |
| 9 | Category rules |
| 10 | Ordered reading rules, including book-specific rules |
| 11 | Pending chapter selections for linked books |
| 12 | Explicit sync conflict preference |
| 13 | Pending reading sessions |
| 14 | Chapter images |
| 15 | Publication status and last catalog update |
| 16 | Shelf organization and category display |
| 17 | Reviewed links between editions |
| 18 | Saved media and illustrated reading state |
| 19 | IReader genres and original chapter upload dates |

A single gzip stream contains a count header, collections, pending source records and the books. Each book is followed by its chapters, annotations, saved translations and reviews. The book review precedes chapter reviews in chapter order. Goals are in the header. After the books come sessions, standalone quote cards, category rules, reading rules, pending downloads and the optional conflict preference, in that order. Each record holds a four-byte little-endian length and a protobuf message. See the definitions in `engine/src/data/backup.rs` and `engine/src/data/backup/`.

The decoder checks record sizes before decoding, verifies the gzip trailer, recomputes book identities and rejects trailing data. The integrity checks detect corruption. They do not authenticate who created the file. The importer never opens a backup as SQLite or runs SQL supplied by a file.

| Limit | Maximum |
| --- | ---: |
| File size | 128 MiB |
| Expanded record stream | 160 MiB |
| Books including pending metadata | 10,000 |
| Chapters across all books | 100,000 |
| Categories and memberships | 10,000 categories and 250,000 book memberships |
| Category rules | 10,000 rules, 4 KiB per encoded record |
| Reading rules | 512 rules, 8 KiB per encoded record |
| Pending downloads | 1,024 jobs, 10,000 chapters per book, 100,000 pending chapters total |
| Saved translations | One per chapter, up to 2 MiB of UTF-8 text each |
| Review title and body | 8 KiB and 512 KiB of UTF-8 text |
| Chapter reviews per book | 16,384 reviews and 16 MiB of text |
| Saved quote cards | 500 per library, 8 KiB per encoded record |
| Quote card text and attribution | 1,000 UTF-16 units for the text and 200 per attribution field |
| Annotations | 1,000 per chapter, 100,000 per archive |
| Quote and note | 8 KiB and 16 KiB of UTF-8 text |
| Encoded annotation record | 25 KiB |
| Reading sessions | 250,000 per archive, 256 bytes per record |
| Reading time | 25 hours per local calendar day |
| Collections and memberships | 10,000 and 250,000 |
| Encoded book record including cover | 12 MiB |
| Imported cover | 8 MiB |
| New remote cover | 4 MiB encoded, 4,096 pixels per side and 16 MiB decoded |
| Combined linked covers when saving a remote image | 128 MiB |
| Encoded chapter record | 33 MiB |
| Encoded pending IReader record | 2 MiB |
| Linked chapter text | 8 MiB per chapter |
| Linked chapter count | 10,000 per book |
| Book and chapter URLs | 4,096 UTF-8 bytes per URL |

Oversized libraries fail as a whole. Keep the original library until you have checked the restored one.

From `engine/`, run `cargo test --locked --offline --test annotations --test backup --test linked --test migration --test reading_rule_backup --test restore --test statistics --jobs 2` after dependency setup. The tests use temporary databases and synthetic records.
