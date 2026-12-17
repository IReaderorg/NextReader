# NextReader

NextReader is a Flutter and Rust migration of [IReader](https://github.com/IReaderorg/IReader). The Android and Windows apps can import books, install supported sources, read offline, track progress and narrate chapters. Migration is in progress. Check [feature coverage](PARITY.md) before switching libraries.

The reference app and NextReader have independent installations and storage. NextReader uses Android package `dev.nextreader.app`. Keep your original books and IReader backups until you have checked your restored collection.

## Run the app

Use Flutter 3.50.3 with Dart 3.14.3 and a Rust installation managed by rustup. [The engine toolchain](engine/rust-toolchain.toml) pins Rust and its targets. Windows needs Visual Studio with Desktop development with C++, the Windows SDK and CMake. Android needs the Android SDK, the NDK selected by Flutter, CMake and a compatible Java installation. This project was tested with JDK 21.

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
- In **Sources → Extensions**, choose **Add source** to review supported indexes, files or pasted JSON. The [source format](docs/source-format.md) and [compatibility matrix](docs/extension-compatibility.md) describe supported formats and exact versions. A listing alone does not make a legacy plugin executable.

## Work on the migration

Use [agent guidance](AGENTS.md), [architecture](ARCHITECTURE.md), [IReader design mapping](DESIGN.md), the [migration plan](MIGRATION.md) and the [reference inventory](inventory.tsv). Keep production data out of fixtures and use the original screens and defaults as acceptance criteria.

## Credits

The user interface ports portions of IReader and its adaptations of Iris UI Kit. See [notices](NOTICE.md), [Apache 2.0](LICENSE) and the bundled font notices.
