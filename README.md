# Omnira

[App repository](https://github.com/IReaderorg/Omnira) · [Sources and plugins](https://github.com/IReaderorg/Omnira-sources)

Omnira is a Flutter and Rust migration of [IReader](https://github.com/IReaderorg/IReader). The Android and Windows apps can import books, install supported sources, read offline, track progress and narrate chapters. Migration is in progress. Check [feature coverage](PARITY.md) before switching libraries.

**Upgrading from NextReader?** Omnira is the new name for the same app. Update your existing installation in place to keep your library, settings and downloads. The rename leaves the Android package `dev.nextreader.app`, profile paths, `.nrb` backup format and `nextreader` commands unchanged.

IReader has its own installation and storage. Keep your original books and IReader backups until you have checked your restored collection in Omnira.

## Install sources

Open **Sources → More source options (⋮) → Add repository**. Enter a name such as **Omnira Sources** and paste the catalog URL below.

```text
https://raw.githubusercontent.com/IReaderorg/Omnira-sources/repo/index.min.json
```

Save the repository, open **Available** and choose **Review repository**. Select **Install** next to a source and review the permissions it requests. For a trusted local package, choose **More source options (⋮) → Add source / .wasm file**.

## Run the app

Use Flutter 3.50.3 with Dart 3.14.3 and a Rust installation managed by rustup. [The engine toolchain](engine/rust-toolchain.toml) pins Rust and its targets (including `wasm32-unknown-unknown` for building external sources). Windows needs Visual Studio with Desktop development with C++, the Windows SDK and CMake (no C++ ATL required—secure storage uses a native Win32 DPAPI vault). Android needs the Android SDK, the NDK selected by Flutter and a compatible Java installation. This project was tested with JDK 21.

Run these commands from the repository root in PowerShell.

| Task | Command |
| --- | --- |
| Check the local SDKs | `./tool/dev.ps1 doctor` |
| Install and use the [headless Rust CLI](docs/engineering/cli-reference.md) | `python -B tool/dev.py cli dev diagnostics --json` |
| Create a disposable [development fixture](docs/engineering/fixtures.md) | `nextreader dev fixture create --books 1000` |
| Measure [engine performance](docs/engineering/benchmarking.md) | `./tool/dev.ps1 benchmark` or `python -B tool/dev.py benchmark` |
| Reserve a [parallel workspace](docs/engineering/workspaces.md) | `./tool/dev.ps1 workspace -Status` |
| Preview an [integration queue](docs/engineering/integration-queue.md) | `./tool/dev.ps1 queue -Plan -Manifest .local/tasks.json` |
| Inspect local [verification timings](docs/engineering/dev-metrics.md) | `python -B tool/dev.py metrics bottlenecks --json` |
| Check [warm tools](docs/engineering/warm-tools.md) | `python -B tool/dev.py warm status --resource web --resource gradle` |
| Open the [component playground](docs/engineering/playground.md) | `./tool/dev.ps1 playground -Device chrome -Story reader` |
| Measure [static web transfers](docs/engineering/web-transfer.md) on your local preview | `python -B tool/web_transfer.py --port 8787 --json` |
| Replay a [synthetic case](docs/engineering/reproductions.md) | `nextreader dev reproduce <id> --dry-run` |
| Explain the checks for local edits | `./tool/dev.ps1 verify -Changed -DryRun` or `python -B tool/dev.py verify --changed --dry-run` |
| Check one feature and related contracts | `./tool/dev.ps1 verify -Feature downloads` |
| Run the full suite including Windows and web | `./tool/dev.ps1 verify -Full` and optionally `-Device <android-id>` |
| Run Omnira as a native Windows app (web UI in a desktop window) | `./tool/dev.ps1 app` |
| Run the web UI against the real Rust engine | `./tool/dev.ps1 serve` then open <http://127.0.0.1:8787> |
| Check whether the web build is reusable | `./tool/dev.ps1 cache -Status -Json` or `python -B tool/dev.py cache status --json` |
| Hot reload web screens against the server | `./tool/dev.ps1 web` (with `serve` running) |
| Iterate on screens with the in-memory preview | `./tool/dev.ps1 preview` |
| Open your Windows library | `./tool/dev.ps1 windows` |
| Start on a specific phone | `./tool/dev.ps1 android -Device <id>` after `flutter devices` |
| Run a single widget test | `./tool/dev.ps1 test -TestPath test/widget_test.dart` |
| Check the engine, formatting, imports, analyzer and widget tests | `./tool/dev.ps1 check` |
| Test the real Dart-to-Rust library on Windows | `./tool/dev.ps1 native` |
| Run the same integration tests on a connected Android device or emulator | `./tool/dev.ps1 native -Device <android-id>` using the ID from `flutter devices` |
| Build a debug Android ARM64 APK | `./tool/dev.ps1 apk` |

For parallel or serial verification see the [resource policy and measurements](docs/engineering/smart-tests.md#parallel-checks).

For Android integration tests always use `./tool/dev.ps1 native -Device <id>`. The launcher verifies the built APK with Android SDK build-tools and installs the separate `dev.nextreader.app.probe` package. A direct `flutter test -d <android-id>` can pick up the reader package from a previous build and uninstall it during cleanup, including its library.

The debug integration probe can light the display to draw synthetic content over the lock screen. It has no launcher or deep links and does not unlock the device. Run it on an authorized test device. The host closes the identified test process after the run. Register integration cases with `testWidgets` so their failures count towards the Android result.

`./tool/dev.ps1 app` runs `nextreader-server` as a native Windows window: it builds the Flutter web UI, hosts it in an embedded WebView2 window, and still talks to the Rust engine over loopback HTTP. In this mode Cloudflare/WAF verification opens a native verification window and retries the source call automatically. `./tool/dev.ps1 serve` starts the same server headlessly and serves the UI and API on one origin for browsers and tests using your normal data directory, so installed WASM sources and your library are visible in the browser. See [Web UI with the local engine server](docs/web-server.md) for options and API details. The in-memory preview discards its books on reload. The app builds the Rust library with a Flutter build hook. Most changes to screens need only hot reload. After changing the typed API, use `flutter_rust_bridge_codegen` 2.13.0, cargo-expand and libclang with `./tool/dev.ps1 generate`.

## Bring your library

- In **Library**, open the overflow menu and choose **Import a file**. Choose EPUB, CBZ, TXT, Markdown or a [supported PDF](docs/pdf.md). TXT and Markdown accept UTF-8 and UTF-16 with a byte order mark.
- In **More → Backup and restore**, choose **Restore backup**. Inspect the preview before applying. You can import a [supported IReader backup](docs/legacy-import.md) or an [Omnira .nrb backup](docs/backup.md). Backups are unencrypted.
- Omnira ships without built-in sources or repositories. See [Install sources](#install-sources) for setup and [External Rust WebAssembly Sources](docs/wasm-sources.md) for the ABI v1 contract, `index.json` schema, security boundaries, and local CLI testing.
- Entries marked 18+ are hidden by default. **More → Settings → Security & Privacy → Show NSFW Content** controls discovery and network access for these sources. Labels come from the publisher. Hiding a source does not erase previously saved books. Enable [Adult Content Lock](docs/privacy.md) to require a separate PIN or password check during each session.

See [affected-test selection](docs/engineering/smart-tests.md) for scopes, JSON reports and comparison against a full run. See the [productivity roadmap](docs/engineering/productivity-roadmap.md) and [engineering log](docs/engineering/progress.md) for current tooling and platform coverage.

The development tooling uses Python 3.11 or later. `serve` and `app` reuse an unchanged release web build after checking the locked package configuration, Flutter and Dart versions, project sources, assets and build outputs. `./tool/dev.ps1 cache -Invalidate` removes only the owned validation record and forces a fresh build on the next launch. Run this after editing dependencies directly in the SDK or Pub cache. Keep shared output builds serialized. Use `-SkipWebBuild` only when an existing validated build is required.

## Privacy and reading preferences

Use [Security & Privacy](docs/privacy.md) to set a PIN, a password, optional device authentication, a timeout or screenshot protection. Use [Typography](docs/reader.md) to import a trusted TTF or OTF file. The [listening player](docs/speech.md) can use a separate layout, jump to a chapter or switch between available text variants.

## Sources, downloads and reading

For terminal use see [installed sources and download jobs](docs/engineering/source-cli.md) and [linked library updates](docs/engineering/update-cli.md). Choose an isolated profile for experiments. The CLI asks for explicit network consent and leaves interactive source challenges to the graphical app.

1. In **Sources**, open a book from an enabled extension. **Add to library** saves the table of contents. Choose **Download all** or select individual chapters to keep offline. Reading a missing linked chapter fetches it from the enabled source and stores it on this device.
2. Open **More → Downloads** to pause, resume, retry or cancel work. The Rust worker can finish while you read or leave the screen, as long as the app or server process remains active. After a restart or a backup restore, resume pending downloads explicitly. Removing an offline copy preserves the bookmark and reading progress.
3. Use **Update** on a book or **Refresh** in Library or Updates to check linked books. The app matches chapters by URL and appends new chapters. Previously saved chapters never move when a source changes its ordering.
4. Use **More → App Language** to choose one of the [language packs](docs/localization.md). Untranslated text falls back to English.
5. Use **More → Text & translation** or the reader menu for [filters, replacements, glossary and opt-in translation](docs/translation.md). Translating a chapter sends its text to your configured service only after confirmation. [Library backups](docs/backup.md#reading-rules) include your rules and notes. Server settings stay on this device.
6. Use **More → Community Hub** for [profiles, community content and sharing](docs/community.md). The library remains usable offline. Check the project and audience before publishing.
7. Open **More → Reading Hub** to see how your [offline profile, badges and daily goals](docs/reading-insights.md) change as you read or listen.
8. Use **More → Diagnostics** to inspect library counts or run a [read-only integrity check](docs/web-server.md#diagnostics). To review an installed package, press and hold its entry in **Sources** and choose **Source report & recovery**. Review the report before sharing it.

## Work on the migration

Use [agent guidance](AGENTS.md), [architecture](ARCHITECTURE.md), [IReader design mapping](DESIGN.md), the [migration plan](MIGRATION.md) and the [reference inventory](inventory.tsv). Keep production data out of fixtures and use the original screens and defaults as acceptance criteria.

## Credits

The user interface ports portions of IReader and its adaptations of Iris UI Kit. See [notices](NOTICE.md), [Apache 2.0](LICENSE) and the bundled font notices.
