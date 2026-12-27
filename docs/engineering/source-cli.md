# Sources and downloads in the terminal

Use the unified `nextreader` binary for installed modules and library jobs. Choose the intended profile or data directory explicitly. Use an isolated development profile for examples and testing. Add `--json` for one versioned report and `--verbose` for progress on stderr.

## Review a module

These shell examples use variables for a local file, the selected public origin and the digest from inspection. Supply values you reviewed.

```sh
nextreader source inspect "$MODULE"
nextreader source install "$MODULE" --approve-origin "$ORIGIN" --expect-sha256 "$DIGEST" --dry-run
nextreader source install "$MODULE" --approve-origin "$ORIGIN" --expect-sha256 "$DIGEST" --yes --consent
nextreader source list
nextreader source diagnose "$ID"
nextreader source disable "$ID" --yes
nextreader source enable "$ID" --yes --consent
```

Inspection runs the manifest in the existing network-disabled sandbox. The file limit is 8 MiB. Installation requires at least one explicitly named HTTPS origin from the manifest. Repeat `--approve-origin` for additional approvals. The terminal does not grant cover hosts. The optional digest check protects the interval between inspection and installation. A dry run reads and validates the module without installing it or creating a library.

An approved installation may initialize a missing library. A damaged or locked library requires recovery or unlocking first. Disabling a module preserves linked books and downloaded chapters. Version 1 omits adult sources. It has no visibility override. Use the app for interactive account setup, source sessions and verification challenges.

## Manage optional plugins

Use an existing profile or data directory. Read `revision` from `plugin list --json` before each change. Copy the exact lowercase SHA-256 from the reviewed local file or catalog entry. A changed digest or stale revision requires another review.

```sh
nextreader plugin list --json
nextreader plugin inspect "$FILE" --json
nextreader plugin import "$FILE" --expect-sha256 "$DIGEST" --revision "$REV" --yes --consent
nextreader plugin catalog "$INDEX" --consent --json
nextreader plugin install "$INDEX" "$ID" --expect-sha256 "$DIGEST" --revision "$REV" --yes --consent
nextreader plugin disable "$ID" --revision "$REV" --yes
nextreader plugin enable "$ID" --revision "$REV" --yes --consent
nextreader plugin rollback "$ID" --revision "$REV" --yes --consent
nextreader plugin remove "$ID" --revision "$REV" --yes
```

Choose either a local JSON file up to 32 KiB or a public HTTPS repository index without credentials, queries or fragments. Repeat the same installation command with a higher version from the same channel to update. Updates preserve disabled state. Rollback restores the preceding version once. Remove deletes both copies.

Only `catalog` and `install` contact the repository. Their `--dry-run` checks arguments offline. Local import previews also inspect the package and compare its digest. Installation alone sends no text to speech or translation providers. Use `--offset` and `--page-size` for installed and catalog pages.

## Browse approved sources

```sh
nextreader source search "$ID" "$TITLE" --consent
nextreader source popular "$ID" --page 1 --page-size 20 --consent
nextreader source filters "$ID"
nextreader source popular "$ID" --filter "$FIELD=$OPTION" --consent
nextreader source search "$ID" "$TITLE" --filter "$FIELD=$OPTION" --consent
nextreader source details "$ID" "$BOOK_KEY" --consent
nextreader source chapters "$ID" "$BOOK_KEY" --page 1 --consent
nextreader source compare "$TITLE" --source "$ID" --source "$OTHER_ID" --consent
```

Use `source filters` to read the installed module's public Select choices offline. Choose a returned field ID and its exact option text. Repeat `--filter` for different fields. The module decides which choices affect browsing and search, and may ignore a choice. Omit the flag for the original unfiltered operation. The dry run checks the command and input shape without invoking a guest. An actual request also checks the current module, approved origins and offered options. Filter inputs are for public choices only. Never pass account details or secrets through your shell.

Choose `--consent` only when willing to send the requested query, key or choices to the approved service. Comparison uses the engine's existing ranked search and chapter counts. Omitting `--source` selects all enabled visible sources with grants, up to 128. A comparison reports unavailable sources by count and stops on a required verification. Complete the challenge in the app before retrying.

Module pages start at 1. Within each provider page, pass the returned `nextOffset` as `--offset` before advancing to `nextPage`. Each command requests its provider page again, so results can change. List and comparison results also accept `--offset`. Public keys that cannot be safely printed, including signed query URLs and unapproved origins, appear as null. Use the app for those books. The unified command omits cookies, settings, challenge tokens, raw errors, chapter text and long descriptions. Treat your shell history and returned titles as private.

## Run and recover queue jobs

```sh
nextreader download add --book 42 --unread --enqueue-only
nextreader download list
nextreader download resume --book 42 --consent --wait
nextreader download status
nextreader download pause --book 42
nextreader download retry --consent
nextreader download cancel --book 42 --yes
```

Omit `--unread` to select all missing linked chapters. The selection count includes matching chapters already pending. With `--enqueue-only` the selection is saved paused and no request starts. A normal add, resume or retry requires `--consent`. Pause and resume accept an optional book ID. Retry targets failed jobs. Cancel requires `--yes` and removes pending work, leaving completed chapters intact. Without `--book`, cancel affects the whole queue. A restricted source can block a bulk action. Restore permissions or target a visible book explicitly.

| Execution | Lifetime |
| --- | --- |
| Local | A normal add, resume or retry waits for the Rust worker. Ctrl+C or timeout pauses attempts owned by that terminal session. A later process sees unfinished work as paused and needs an explicit resume. |
| Connected server | The active server owns the worker. Commands return after delegation unless `--wait` is requested. Interrupting a wait stops monitoring. Use pause or cancel to change the server job. |
| List and status | Return a snapshot without starting a worker. Queue results contain IDs, counts and failure categories. |

Use `--mode server` to require an existing registered server. Auto mode can delegate to it. Local commands require exclusive profile ownership. A separate nonblocking worker lease prevents another native or server process from taking over an active queue. Status polling does not take this worker lease. One worker handles each active library and the process budget remains two workers. Retried requests use the same bounded backoff and transactionally saved chapter checkpoints as the app.

`delegated` and `waited` distinguish acceptance from a completed wait. A wait follows the selected active jobs, and a visible failure produces a nonzero exit. The terminal monitors queue state. Another client can also remove a pending job, so disappearance alone cannot prove that a chapter was saved. Inspect the library for an independent availability check. A verification failure exits 4, a conflicting owner exits 5, a deadline exits 124 and interruption exits 130.

## Standalone source authoring

**Implementation draft, unverified.** Source authors use `AUTHORING.md` at the root of `nextreader-sources`. That checkout owns the direct SDK, the optional factory, templates, synthetic cases and `tools/source.py`. The app checkout owns the sandbox, validation, installer and the standalone executable. Existing `nextreader source` commands still operate on an app profile.

Run the following commands in the source checkout with the locked dependencies available offline. The two example crates live in `sources/novels/en/testsource/` and `sources/novels/en/freewebnovel/`. Both keep their original Cargo package names and ABI 1 identities.

```sh
python tools/source.py list
python tools/source.py build novels/en/testsource --wasm-only
python tools/source.py build novels/en/freewebnovel --wasm-only
```

The helper also accepts a unique `language/slug` or slug, the Cargo package name or an exact source ID. Use the exact ID for a bundled variant. Illustrated guests use `manga/<language>/<slug>` and films use `video/movies/<language>/<slug>`. A directory groups source code. The package supplies its display types and the reader approves access separately.

With an authenticated compatible standalone CLI, the same selectors choose the guest for offline replay. Keep the existing case files under `tools/cases/` for these two packages.

```sh
python tools/source.py test novels/en/testsource --cases tools/cases/testsource.json
python tools/source.py test novels/en/freewebnovel --cases tools/cases/freewebnovel.json
```

The new `nextreader-source` author protocol uses `--version --json` with tool name, version, protocol 1, ABI 1 and command names. The additive `hostContracts` list comes from the embedded sandbox. It describes recognized feature versions only. It grants no permissions and provides no evidence of app or replay coverage. `new` and `build` run from the source checkout. `run` and `test` are offline, with explicit case selection, tracing and watch mode. `selector` handles local synthetic HTML. `inspect`, `docs`, `validate` and `package` accept existing local artifacts. Use `nextreader-source compare PREVIOUS.wasm PROPOSED.wasm` to review both offline manifests, origins, capabilities, versions and setting changes. Add `--source ID` for one variant and `--previous-source OLD_ID` for a renamed identity. Add `--cases FILE` to run the same synthetic responses on both modules, optionally with `--case NAME`. Use the proposed ID in the fixture. The command returns a failure for changed behavior or an unmet expectation. A comparison cannot certify an upgrade, preservation of saved data or rollback. A valid digest alone says nothing about a particular site's behavior. Only an independently supplied trusted key and signature can authorize the signature result. The app profile additionally enforces previously accepted index sequences.

For a source with versioned dependencies, supply the matching release index and primary URL to `validate` or `package`. The tool compares the offline declaration with the indexed requirements. Only the reader can inspect a profile, resolve held releases, obtain consent for new grants and commit or restore a set. `compare` reports incompatible changes between a catalog and a dedicated extractor.

Use `inspect MODULE.wasm --target-host legacy` for the ABI 1 baseline, or supply a saved UTF-8 `--version --json` report in place of `legacy`. The `target` field projects only declared features, their prerequisites, ABI and variant support. It does not execute the other host. Missing requirements produce a nonzero exit. Optional fallbacks need coverage on the target.

Replay accepts isolated synthetic per-origin decisions, non-secret preference edits and request assertions. The optional `webview` queue matches synthetic pages by URL and selector. It supplies no credentials and never opens a browser. The [compatibility contract](source-compatibility.md#extension-lifecycle) still requires real upgrade and rollback evidence. The source checkout’s `AUTHORING.md` lists the case fields.

Offline cases can use `reader_catalog`, `reader_filters` and `reader_chapter` for the reader’s own pagination, publication, filter and chapter projections. Page references are checked without downloading images. `build PACKAGE --watch` follows the selected package, its local dependencies, workspace inputs and any selected cases in the source checkout. Data read by a custom build script outside these trees requires an explicit rebuild.

### Replay a selected server

For a guest declaring `source.content`, `source.resolve` and
`source.playback_links` v1, copy the chosen track's synthetic `deferred_key`
into `work_key`. Use the complete `links.v1.<stable-key>` handle. Omit `role`,
`part_key` and `asset_key`. For a later page add the previous response's
`next_cursor` as `cursor` on the same request.

This `cases.json` matches the [offline CLI fixture](../../engine/source_cli/tests/playback_links.rs).
Use your module's source ID, declared origins and synthetic expectations.

```json
{
  "version": 1,
  "source": "test.fixture.links",
  "cases": [
    {
      "name": "server",
      "request": {"op": "resolve", "version": 1, "work_key": "links.v1.episode.private-example"},
      "grants": ["https://media.example.test"],
      "expect": {"kind": "content", "work": {"key": "links.v1.episode.private-example"}}
    },
    {
      "name": "noGrant",
      "request": {"op": "resolve", "version": 1, "work_key": "links.v1.episode.private-example"},
      "expectError": "source.permission"
    }
  ]
}
```

Run `nextreader-source test <module.wasm> --cases cases.json --trace`.
Add `--case server` to isolate the selection. The report gives counts and
result digests. Put expected fields in the fixture to check private results.
An HTTP lookup needs matching ordered synthetic `responses`. Only response
origins and explicit `grants` from the selected manifest apply to that case.
Omit `access`, `preferences` and `webview` for anonymous resolution.

For an episode catalog in a mixed-role guest, use
`{"op":"resolve","version":1,"role":"playback_index","work_key":"series-1"}`
with an optional cursor and no part or asset selector. The host consumes this
role before dispatch. Replay alone cannot establish app consent, cancellation,
multi-page limits or actual playback.

### Maintainer distribution gate

No standalone release or reviewed artifact digests exist yet. On a clean worker for each supported OS and architecture, run `python -B tool/cli_package.py --source` from the app checkout. It builds the locked release tool, checks the executable for private build paths and verifies the version, protocol, ABI and command list. It reports the byte count and SHA-256 without creating an archive. The default output is `engine/target/release/nextreader-source` (`.exe` on Windows). An explicit `CARGO_TARGET_DIR` replaces `engine/target`.

Use a neutral checkout path. A custom target configuration can override Cargo's build flags. If the privacy check fails, preserve the required compiler options in `CARGO_ENCODED_RUSTFLAGS` and rebuild with the same command. Record the exact revision and digest of the executable that authors will run. Keep it out of the reader and the separate terminal ZIP.

Before pinning an artifact, run the matching tool against a clean source checkout containing no app, Flutter SDK, local host build or sibling path. Exercise both existing guests with the independent SDK build, generated package bytes, offline cases, selector, watch, redacted errors, variants and bad inputs. Record missing coverage and run the [compatibility gates](source-compatibility.md#extension-lifecycle). Pin the reviewed tool version and per-platform digest in the source checkout's `tools/cli.toml` only after those checks pass. No automatic download, silent source build, release or publication is authorized by this guide.

## Compatibility and fixtures

The app stops requesting pages from each installed guest when that guest reports its last page. This also applies to a nonempty last page and to an unfiltered global search. In Chrome through the Windows server, the compiled fixture returned two cached pages each for Popular, Latest, global search and a filtered listing. Before the fix the unfiltered paths continued to a third request and showed a spurious error. The fixture accepts a Select option without changing the books it returns. Test provider-specific filtering separately.

The separate `nextreader-source` developer utility retains its raw `inspect`, `popular`, `search`, `details`, `chapters` and `chapter` commands. It continues to operate directly on an explicit file and origin, independently of the installed registry. Its HTTP test exception is restricted to the exact loopback hosts used by controlled fixtures. Raw output may include module payloads. Keep it out of diagnostics.

Run the focused tests from `engine/`. The `playback_links` test supplies its own
import-free WASM replies and needs no server. The legacy `wasm` test uses a
loopback server and the compiled novel fixture. Build that fixture first using
the Rust verification plan in [smart tests](smart-tests.md). The library
tests use synthetic cached pages in temporary libraries.

```sh
cargo test --locked -p nextreader_source_cli --test wasm
cargo test --locked -p nextreader_source_cli --test playback_links
cargo test --locked -p nextreader_engine --lib data::downloads
cargo test --locked -p nextreader_cli --test sources --test downloads
```
