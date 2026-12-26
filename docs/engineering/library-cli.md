# Library commands

Run `nextreader dev profile create demo --preset small` to try these commands in an isolated library. Every example selects that profile explicitly. Use `--json` for one versioned result on stdout and inspect the exit status before consuming it. Omit `--json` for terminal output.

## Find a book

```sh
nextreader --profile demo --json --page-size 5 library list --sort title
nextreader --profile demo --json --page-size 5 library list --sort title --offset 5
nextreader --profile demo library search lantern --include unread
nextreader --profile demo library list --category 1 --exclude finished --sort last-read --descending
nextreader --profile demo library stats
nextreader --profile demo book info 2
nextreader --profile demo --mode local --json book info 2 --include-metadata
nextreader --profile demo --mode local --json book by-author 2
```

`book info` omits private imported details by default. In local mode,
`--include-metadata` adds `result.importedDetails` to the version 1 JSON
response. It contains the saved synopsis, genres, publisher, language and
series from EPUB or ComicInfo metadata, or a description from an IReader
backup. Linked books and books without imported details return `null`
for this field. Treat the output as private.

`book by-author ID` lists other book IDs in the same archive scope with
the same whole author label, ignoring case and surrounding whitespace.
It keeps multi-author labels together. Pinned books come first, followed
by the remaining books in title order. Use `--offset` with `nextOffset`
for another page. The command runs locally and omits names and titles.

Select a book by its stable `id`. Search matches literal text in titles and authors across the library. Filtering and Unicode comparisons use the same Rust shelf query as the reader. Sort by `title`, `author`, `date-added`, `last-read`, `unread`, `total`, `progress`, `source`, `date-fetched` or `last-updated`. Ties use ascending book ID. Filters are `unread`, `finished`, `downloaded`, `in-progress`, `favorites`, `started` and `completed`. Repeat `--include` or `--exclude` to combine distinct filters.

`completed` selects a catalog marked Completed. `finished` measures reading progress. `date-fetched` uses the latest chapter addition and `last-updated` uses the last successful catalog check. Unknown dates sort as zero. Numeric IReader source IDs sort numerically before named sources.

`--category` accepts a saved category ID, 0 for all books, or a built-in ID. The built-ins are -1 for in progress, -2 for unread, -3 for downloaded, -4 for finished, -5 for favorites and -6 for uncategorized.

Lists return `items`, the zero-based `offset` and a nullable `nextOffset`. Pass `nextOffset` as the next `--offset` with the same options. The global `--page-size` accepts 1 through 128 rows. Shelf and chapter pages also report `total`. Other full pages can be followed by one empty page. Each request uses a fresh snapshot, so restart paging if the records change.

Use `nextreader --profile demo library export --output demo.nrb` for a new [portable snapshot](transfer-cli.md). This uses the same writer and overwrite protections as `backup create`.

## Read and update progress

```sh
nextreader --profile demo book chapters 2 --search chapter --sort title
nextreader --profile demo book chapters 2 --include downloaded --exclude read
nextreader --profile demo --json book adjacent 2 --chapter 1 --unread --offline --skip-repeat
nextreader --profile demo --json book read 2 --chapter 1 --limit 4096
nextreader --profile demo book progress 2
nextreader --profile demo book progress 2 --chapter 2 --progress 0.5 --dry-run
nextreader --profile demo book progress 2 --chapter 2 --progress 0.5
nextreader --profile demo book flags 2 --chapter 1,2 --bookmarked true
nextreader --profile demo history list
nextreader --profile demo stats
nextreader --profile demo --json stats --day 20000 --hours
```

Chapter numbers start at 1. JSON also preserves the engine's zero-based `index`. Sorting or filtering never renumbers chapters. Sort by `source`, `title`, `bookmarked` or `read` with optional `--descending`. Chapter filters support `read`, `unread`, `downloaded`, `bookmarked`, `locked` and `duplicate`. Duplicate headings are detected across the entire book before other filters and search.

`book adjacent ID --chapter N` accepts a one-based anchor up to 100,000.
It finds the next chapter in book order without
opening it or changing history. Use `--previous` to search backwards.
Combine `--unread` and `--offline` to narrow the search. `--skip-repeat`
skips headings matching the starting chapter's nonempty heading after
trimming whitespace and lowercasing. The search never wraps. The JSON
result gives only `chapter`, `index`, `wasRead`, `available` and `bookmarked`,
or `null` if no chapter qualifies.

`book read` returns the stored text without fetching missing content or updating the saved position. Its `--offset`, `nextOffset` and `totalBytes` count UTF-8 bytes. The byte limit defaults to 16,384 and accepts 4 through 65,536. A page may end early to keep a complete Unicode character. Continue from `nextOffset`, since adding the requested limit can split a character. Treat this output as private. Listing headings is limited to 8 KiB per title, with a combined 16 MiB budget for a book-wide title search, sort or filter.

For an illustrated chapter, add `--images` to list sequence numbers, UTF-16 text offsets, dimensions and byte counts. Pages use an item offset and `--page-size`. Save one picture with `book read ID --chapter N --image-sequence SEQUENCE --if-images REVISION -o page.png` using the exact sequence and revision from the listing. Sequences can start at zero and skip numbers. Use a new destination. Exit 5 means the image set changed or the destination already exists. Neither command changes progress.

Add `--trim-borders` to that single-image command to save a losslessly
trimmed preview. It removes only plain outer whitespace when safe and leaves
the stored page untouched. If no suitable crop exists, the output uses the
original bytes. The reported `sizeBytes` describes the output PNG. Older
servers do not support this option.

Saving `--progress` accepts a fraction from 0 to 1 within the selected chapter and updates visit history. Completing a chapter marks it read. Use `stats --day N` to specify a date as days since 1970-01-01. The default is today's UTC date. `library stats` shows inventory counts and `stats` shows reading activity and goals.

Add `--hours` to include an `hours` array for the selected day. Each session counts in full toward its recorded local start hour. Rows report `sessions`, visual reading time in `readingMs` and listening time in `listeningMs`, both in raw milliseconds. Only populated hours appear, in ascending order from 0 through 23. Older sessions without a recorded hour appear together in a final row with `localHour` set to `null`.

### Review a chapter edit

```sh
nextreader --profile demo book flags 2 --chapter 1,3 --read true --review
nextreader --profile demo book flags 2 --chapter 1,3 --read true --revision "$REVISION"
```

Choose one flag, `--read` or `--bookmarked`. Review returns the selected
and pending counts and a revision for that flag. Use the same arguments
and the returned revision when applying. To undo, invert the value for
only the one-based chapter numbers returned by the write, using its new
revision. Removing bookmarks also requires `--yes`. A stale revision
requires a new review.

### Protect another reader's progress

`nextreader --profile demo --json book progress 2` returns the saved chapter, fraction, visit time and an opaque `result.revision`. When another reader can edit this book, pass the revision you reviewed to both the preview and the save. Without `--if-position`, the existing command saves unconditionally.

```powershell
$saved = nextreader --profile demo --json book progress 2 | ConvertFrom-Json
if ($LASTEXITCODE -ne 0) { throw $saved.error.code }
$revision = $saved.result.revision
nextreader --profile demo book progress 2 --chapter 2 --progress 0.5 --if-position $revision --dry-run
if ($LASTEXITCODE -eq 0) {
    nextreader --profile demo book progress 2 --chapter 2 --progress 0.5 --if-position $revision
}
```

The preview leaves the position and history untouched. The save checks the revision again inside the write transaction and returns the new revision. If another reader moved, a source mapping changed or the visit was cleared, a stale revision returns `conflict` with exit code 5. Read the updated position and decide which one to keep before retrying. An invalid revision returns `invalid_input` with exit code 2.

## Organize and review

```sh
nextreader --profile demo category list --book 2
nextreader --profile demo category create Coastal
nextreader --profile demo category assign 1 --book 2,3 --dry-run
nextreader --profile demo category assign 1 --book 2,3 --filing-revision "$revision"
nextreader --profile demo category rules list
nextreader --profile demo category rules apply --dry-run
nextreader --profile demo library mark-read --book 2,3 --dry-run
nextreader --profile demo bookmarks list --book 2
nextreader --profile demo annotations list --book 2 --chapter 1
nextreader --profile demo annotations list --book 2 --search lighthouse --notes-only --color 2
nextreader --profile demo bookmarks list --book 2 --search coast
nextreader --profile demo quotes list
nextreader --profile demo book remove 2 --dry-run
```

Annotation search matches highlighted passages and notes before paging. Use `--notes-only` for written notes and `--color` for a highlight index from 0 to 5. Text stays private unless you request `--include-text`. Bookmark search matches chapter titles. Search arguments can appear in shell history.

Select up to 128 distinct IDs with repeated or comma-separated `--book` or `--chapter` options. Chapter flags and shelf changes each run in a single transaction. Whole-book read flags leave the saved position intact. Removing a book, clearing memberships and favorites with `library unfile`, removing membership with `category assign --remove`, and clearing bookmarks require `--yes`. Review the selection with `--dry-run` first.

For `category assign` and `library unfile`, set `revision` to the preview's `filingRevision`. It checks the reviewed books, memberships and labels in this profile. Unfile also checks favorites. A changed selection or purpose returns `conflict` (exit 5) before any writes. Review again before retrying. This optional comparison does not authorize an edit or replace `--yes`. Older commands without it still act on the specified IDs.

Rule previews count new memberships in a read-only transaction. Existing memberships and multiple matches for the same pair count once. Applying rechecks the current library and ignores existing pairs. Preview uses the rules already stored in the database, without migrating older preferences. Complete pending preference imports before comparing counts. A category creation preview checks name length and the optional book. A duplicate name is rejected on insertion.

Annotations and saved quotes return metadata by default. Use `--include-text` only when private passages, notes or quote attribution are wanted. `quotes list --search` matches quote text, title or author without requiring that output option. Search terms may appear in shell history. Highlight summaries omit positions that would require loading chapter text and relocating the selection.
