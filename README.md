# NextReader

NextReader is a Flutter and Rust migration of [IReader](https://github.com/IReaderorg/IReader). The Android and Windows apps can import books, install supported sources, read offline, track progress and narrate chapters. Migration is in progress. Check [feature coverage](PARITY.md) before switching libraries.

The reference app and NextReader have independent installations and storage. NextReader uses Android package `dev.nextreader.app`. Keep your original books and IReader backups until you have checked your restored collection.

## Run the app

Use Flutter 3.50.3 with Dart 3.14.3 and a Rust installation managed by rustup. [The engine toolchain](engine/rust-toolchain.toml) pins Rust and its targets. Windows needs Visual Studio with Desktop development with C++, the Windows SDK, CMake and C++ ATL for the latest x64/x86 build tools (secure storage). Android needs the Android SDK, the NDK selected by Flutter, CMake and a compatible Java installation. The isolated source worker also needs Android NDK 29.0.13846066 for libclang. This project was tested with JDK 21.

Run these commands from the repository root in PowerShell.

| Task | Command |
| --- | --- |
| Check the local SDKs | `./tool/dev.ps1 doctor` |
| Iterate on screens and hot reload in Chrome | `./tool/dev.ps1 preview` |
| Open your Windows library | `./tool/dev.ps1 windows` |
| Start on a specific phone | `./tool/dev.ps1 android -Device <id>` after `flutter devices` |
| Run a single widget test | `./tool/dev.ps1 test -TestPath test/widget_test.dart` |
| Check the engine, formatting, imports, analyzer and widget tests | `./tool/dev.ps1 check` |
| Test the real Dart-to-Rust library on Windows | `./tool/dev.ps1 native` |
| Build a debug Android ARM64 APK | `./tool/dev.ps1 apk` |

The browser preview uses an in-memory shelf for development. Browser reloads discard its books. Use Windows or Android for the native database, file import, backups and speech. The app builds the Rust library with a Flutter build hook. Most changes to screens need only hot reload. After changing the typed API, use `flutter_rust_bridge_codegen` 2.13.0, cargo-expand and libclang with `./tool/dev.ps1 generate`.

## Bring your library

- In **Library**, open the overflow menu and choose **Import a file**. Choose EPUB, UTF-8 TXT or Markdown, or a [PDF with selectable text](docs/pdf.md).
- In **More → Backup and restore**, choose **Restore backup**. Inspect the preview before applying. You can import a [supported IReader backup](docs/legacy-import.md) or a [NextReader .nrb backup](docs/backup.md). Backups are unencrypted.
- In **Sources → Extensions**, choose **Add source** to review supported indexes, files or pasted JSON. The [source format](docs/source-format.md) and [compatibility matrix](docs/extension-compatibility.md) describe supported formats and exact versions. The app uses the exact [reviewed edition](docs/source-ports.md) for an eligible APK or JAR listing. It does not execute the binary. Other editions may appear for reference.
- For a supported LNReader or IReader JavaScript entry, expand it, choose **Review extension** and download the file for review. Check the publisher, fingerprint and website list. Only approve websites you trust. Removing an extension revokes its access and leaves downloaded chapters available.
- Open **Sources → Extensions → User Sources** for the IReader editor. Start with **Create with Wizard**, open the same fields directly with **Advanced**, or import one IReader JSON file or source link. The editor supports basic information, search, book details, chapters, chapter text and exploration. Confirm an entry before saving. **Share** can copy JSON or an IReader link. Use **Add source** to review several sources together.
- Entries marked 18+ are hidden by default. **More → Settings → Security & Privacy → Show NSFW Content** controls discovery and network access for these sources. Labels come from the publisher. Hiding a source does not erase previously saved books. Enable [Adult Content Lock](docs/privacy.md) to require a separate PIN or password check during each session.

## Privacy and reading preferences

Use [Security & Privacy](docs/privacy.md) to set a PIN, a password, optional device authentication, a timeout or screenshot protection. Use [Typography](docs/reader.md) to import a trusted TTF or OTF file. The [listening player](docs/speech.md) can use a separate layout, jump to a chapter or switch between available text variants.

## Sources, downloads and reading

1. In **Sources**, open a book from an enabled extension. **Add to library** saves the table of contents. Choose **Download all** or select individual chapters to keep offline. Reading a missing linked chapter fetches it from the enabled source and stores it on this device.
2. Open **More → Downloads** to pause, resume, retry or cancel pending work. On restart, queued jobs wait for you to resume them. Currently the worker runs while the app is active. Removing an offline copy preserves the bookmark and reading progress.
3. Use **Update** on a book or **Refresh** in Library or Updates to check linked books. The app matches chapters by URL and appends new chapters. Previously saved chapters never move when a source changes its ordering.
4. Use **More → App Language** to choose one of the [language packs](docs/localization.md). Untranslated text falls back to English.
5. Use **More → Text & translation** or the reader menu for [replacements, glossary and opt-in translation](docs/translation.md). Translating a chapter sends its text to your configured service only after confirmation.

## Work on the migration

Use [agent guidance](AGENTS.md), [architecture](ARCHITECTURE.md), [IReader design mapping](DESIGN.md), the [migration plan](MIGRATION.md) and the [reference inventory](inventory.tsv). Keep production data out of fixtures and use the original screens and defaults as acceptance criteria.

## Credits

The user interface ports portions of IReader and its adaptations of Iris UI Kit. See [notices](NOTICE.md), [Apache 2.0](LICENSE) and the bundled font notices.
