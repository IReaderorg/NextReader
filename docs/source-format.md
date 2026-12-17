# External sources

Open **Sources → Add source** to load a UTF-8 JSON file, paste a manifest, or enter the HTTPS URL of a repository index. A repository can contain a single manifest, an array of manifests or an object with a `sources` array. Supply the full declarations inline. A review shows the site hostname, language, version and whether an existing source would be replaced. Nothing is installed until you choose **Install**. Add only repositories you trust.

Open **Discover** to browse an installed source. If several enabled sources support search, **Search all sources** queries them with up to three simultaneous requests. Open a title to see the summary and chapter list. Tap a chapter to read it online. Use **Save book offline** for the entire book or **Select chapters** for a smaller copy. The app submits a copy to the library after every selected chapter succeeds. Cancelling skips all remaining requests and discards the unfinished batch. Saved copies remain after removing a source.

Tap an installed source in **Sources** to browse, check the original repository for updates or remove it. The switch controls visibility in Discover. For a local manifest, import the revised file again. Keep the same ID, site origin and repository URL. Increment the version to make the update visible. The app rejects older versions and requires removal before changing origin. Source installation is independent of app updates.

## NextReader JSON format

This example uses a reserved example host. Replace the host, paths and selectors with ones for a site you have permission to access.

```json
{
  "id": "example.library",
  "name": "Example Library",
  "version": 1,
  "language": "en",
  "baseUrl": "https://novels.example.org/",
  "browse": {
    "url": "/popular/{page}",
    "items": "article",
    "title": "h2",
    "link": "a",
    "author": ".author"
  },
  "search": {
    "url": "/search?q={query}&page={page}",
    "items": ".result",
    "title": "a",
    "link": "a"
  },
  "summary": "#summary",
  "chapters": {
    "items": "li.chapter",
    "title": "a",
    "link": "a",
    "reverse": false
  },
  "content": "#prose"
}
```

- Use a stable ID consisting of letters, digits, dots, underscores or hyphens. Version numbers are positive integers.
- Include at least one of `browse` or `search`. The `{page}` placeholder starts at 1. Search requires `{query}`, which receives URL-encoded text.
- The `items` selector finds rows. `title`, optional `author`, and `link` are relative to each row. Use `self` to select the row itself. Links are read from `href` and resolved relative to the page.
- `summary` is optional. If chapters are on a separate page, use `toc` to select its link on the book page. Otherwise chapters are read directly from the book page. Use `reverse` for newest-first lists.
- `content` selects chapter text. Use basic CSS tags, classes, IDs, attributes, descendant or child selectors. Avoid matching an element and its children simultaneously. Scripts, styles, iframes and templates are excluded.

## Install a supported IReader edition

Choose **Sources → Add source → IReader**. This fills the [IReader repository address](https://raw.githubusercontent.com/IReaderorg/IReader-extensions/repov2/index.min.json). Choose **Review** to fetch the index, select **MyDramaNovel 2.3** or **NovelDeGlace 2.2**, then choose **Install**. Open **Discover** to browse the installed source. Both search their catalog locally.

These two editions use built-in text reading rules matched to the exact published package and version. No APK or JAR is downloaded. A newer version appears as preview only until its behavior is reviewed. The [LNReader preset](https://raw.githubusercontent.com/kazemcodes/lnreader-plugins-unminified/refs/heads/repo/plugins/plugins.min.json) also fills the address without making a request.

The preview list includes other IReader entries, Kotlin/JS bundles and LNReader plugins. Search by name, language, package or ID, then expand a row for details. No scripts are downloaded or run. Closing the review discards the unselected inventory. See [extension compatibility](extension-compatibility.md) for source attribution, limits and verification steps.

## Compatibility and limits

The CSS-only Legado adapter supports `bookSourceName`, `bookSourceUrl`, `searchUrl` with `{{key}}` and optional `{{page}}`, `ruleSearch`, optional `ruleBookInfo`, `ruleToc` and `ruleContent`. It understands `@css:`, `@text`, `@textNodes` and `@href` in basic CSS rules. One Legado ID is derived per hostname. XPath, JavaScript, regex transforms, POST requests, dynamic pages, authenticated sites, native APK/JAR extensions and LNReader plugins require other runtimes and are unsupported in this adapter.

HTTPS GET requests use the standard port. Catalog paths, redirects and result links must remain on the approved origin. This adapter sends no app credentials or arbitrary user-defined headers. Sites and repository hosts can see requested URLs. Avoid putting tokens or private data in repository URLs because source configuration is stored locally. Browser previews are subject to browser network restrictions.

Limits include 500 entries per index, 1 MiB per index and installed declarations, 2 MiB per HTML page, 250 results per catalog page (1,000 for MyDramaNovel’s single index), 32 pages and 10,000 entries per chapter list, three redirects, 18 seconds per request and 12 MiB of chapter text per offline save. This client checks hostnames and origins. It does not verify publisher signatures or pin DNS addresses.

## Verification

From `app`, run `flutter test --no-pub test/sources` for the source workflow and `dart analyze lib/features/sources test/sources` for static checks. Fixtures use synthetic pages and a few public index entries. No live account or site is required.
