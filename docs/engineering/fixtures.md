# Isolated developer profiles and fixtures

Use one profile for each worker. Keep the profile name short and free of private information, as the CLI returns it in JSON. These commands exercise the Rust application engine and run without Flutter, a source catalog, external services or reader credentials.

```sh
nextreader dev profile create agent-1
nextreader dev profile create agent-2 --preset downloads
nextreader dev profile list
nextreader dev profile inspect agent-2
nextreader --profile agent-2 --json database verify
nextreader dev profile reset agent-1 --preset rtl --seed 42 --dry-run
nextreader dev profile reset agent-1 --preset rtl --seed 42 --yes
```

Creating a profile defaults to an empty current-schema library. Names contain 1–48 ASCII letters, digits, hyphens or underscores, must start with a letter or digit and must avoid Windows device names. Keep the original case when reusing a profile. Creation refuses existing names, including unmarked directories.

## Generate a corpus

```sh
nextreader --json dev fixture create --preset small
nextreader --json dev fixture create --preset large --keep
nextreader --profile bulk-1 dev fixture create --books 10000 --chapters 100000 --categories 200 --seed 42
```

A fixture defaults to `small` and is deleted when the command exits. Use `--keep` for a generated profile name or `--profile NAME` for a new named profile. Both forms return the retained name as `result.profile` in JSON. Reusing an existing profile requires the explicit reset command. Developer commands neither use `--data-dir` nor connect to a running application server.

Choose one preset or supply custom dimensions. A custom library accepts 1–10,000 books, 0–10,000 categories and up to 100,000 chapters total, with 1–10,000 chapters per book. Defaults are 100 books, 10 chapters per book and zero categories. If only a smaller chapter total is supplied, use one book per chapter. The first book IDs receive the remainder when the chapter count is uneven.

Fixture version 1 uses a 32-bit unsigned seed. The default is zero. For custom and large workloads, IDs 1, 11, 21 and so on are linked titles containing `Lantern`, each with one missing unread final chapter. Other books are completely available. The selector and dates stay stable when the seed varies the synthetic chapter bodies. Book order, keys, chapter text and state are reproducible. File names, SQLite page layout, internal migration metadata and lock identifiers may vary. Compare the version, recipe and application results. Benchmarks start with cold engine handles and leave OS file caches untouched.

| Preset | State to exercise |
| --- | --- |
| `empty` | Onboarding with a fresh current-schema library |
| `small` | 12 books, 120 chapters and three categories |
| `large` | 10,000 books, 100,000 chapters, 1,000 linked books and 99,000 offline chapters |
| `rtl` | Persian language preference with Persian and Arabic titles and paragraphs |
| `offline` | All chapters available and a pending progress change after a network failure |
| `migration` | Original v5 schema, source link, position, bookmark and history awaiting upgrade |
| `corrupted` | A new deliberately malformed file that read-only diagnostics classify as damaged |
| `downloads` | One interrupted job with an existing checkpoint and one network failure awaiting retry |
| `conflicts` | A reviewable local and remote reading-position conflict on the same book |
| `accessibility` | Long labels and a large reader font preference |
| `reader` | Very short, mixed-script and long chapters |
| `translation` | A source-matched saved Persian translation and a glossary replacement |
| `speech` | Validated, selected anonymous voice profile and text for passage transitions |

The migration and corrupted presets pass fixture verification only for the expected historical or damaged status. Inspect them before opening with an ordinary client, which may upgrade a legacy library. Reset deliberately rebuilds the selected recipe in a private directory. No live SQLite database or WAL is copied or modified to create a preset.

## Ownership and cleanup

Set `NEXTREADER_DEV_HOME` to an absolute, dedicated, initially empty directory to override the per-user default. The defaults are `%LOCALAPPDATA%/NextReaderDev` on Windows, `~/Library/Caches/NextReaderDev` on macOS, and `$XDG_CACHE_HOME/NextReaderDev` or `~/.cache/NextReaderDev` on other Unix systems. Use separate storage from the ordinary reader profile. A nonempty home needs the tool-created `.nextreader-dev-home-v1` directory. Linked directories and Windows reparse points are refused.

Each profile has a permanent `.lease` file and a bounded, versioned `.owner.json` manifest pointing to one `run-<opaque id>` directory. Its SQLite database owns preferences, jobs and synthetic sync state. The source directory, device vault namespace, temporary directory and logs belong to that same generation. Credentials start empty. Synthetic cloud selections are unbound to any real account. Placeholder identities use reserved invalid hosts. No executable source or network permission is installed. `serverPort: 0` means request an OS-assigned ephemeral port if starting a test server. Profile creation starts no listener.

Reset requires `--yes` and both the profile lease and engine runtime lease. An active reader, CLI or server can cause `busy`. Close it and retry. A dry run checks ownership and existing locks without creating an engine lock. Profile-specific CLI preferences and the stopped server's discovery files are disposable along with the database. Unrecognized files, unknown marker versions and links block reset. Inspect unexpected files manually and move work you want to keep outside the disposable profile.

Reset first stages the new generation, closes its database handles and verifies the result. A single atomic manifest replacement activates it. Cancellation before that point leaves the previous generation active. Cleanup removes only recognized paths recorded under the old generation. If something prevents cleanup, `cleanupPending` is true and the new generation remains usable. A hard process termination may also leave an inactive generation. Preserve it until its ownership and inactivity are verified. No background task collects arbitrary directories.

## Developer verification

```sh
nextreader dev diagnostics
nextreader dev contracts verify
nextreader dev migration test
nextreader dev scenario list
nextreader dev scenario run download-and-read
nextreader dev scenario run backup-restore
nextreader dev scenario run sync-conflict
nextreader --json dev scenario run --all
```

Contract verification compares typed native operations with the in-process server RPC envelope using independently seeded databases. The CLI process test in `engine/cli/tests/dev_server.rs` exercises real loopback HTTP separately. Migration verification builds schemas 1, 3 and 5 from their original SQL, checks rollback on an intentionally interrupted upgrade and verifies content and reading state on two fresh opens.

The eight headless scenarios cover EPUB import and filing, shelf selection and undo, download checkpoint recovery, backup preview and restore, reviewed source replacement and undo, annotations across reopen, stale translations, and sync conflict resolution. Each scenario uses a fresh bounded fixture. `download-and-read` applies a synthetic chapter through the real guarded checkpoint operation. These checks cover saved state. Source execution, provider networking, platform audio, end-to-end rendering and device lifecycle still need their own integration tests.
