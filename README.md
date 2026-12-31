<a name="omnira"></a>

# Omnira · Novels, manga, movies and series

Omnira is an open-source reader and video player for **Android and Windows**. Read EPUB novels and CBZ manga offline, listen with text-to-speech or watch movies and series with subtitles. Local reading needs no account.

[![Download Omnira for Android and Windows](docs/media/download.svg)](https://github.com/IReaderorg/Omnira/releases/latest)

<a href="#install">
  <picture>
    <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/omnira-still.webp">
    <img src="docs/media/omnira.svg" width="100%" alt="Install Omnira. The Night Ferry moves from a novel in Night Focus to a manga panel and a filmstrip.">
  </picture>
</a>

[Watch the 18-second trailer with sound](docs/media/omnira-trailer.mp4) · [Reading and playback guide](#read-listen-or-watch)

[Install](#install) · [Import a book](#open-your-first-book) · [Move from IReader or LNReader](#move-from-ireader-or-lnreader) · [Add sources](#install-sources) · [Contribute](#contributing)

## Install

Open the [latest GitHub release](https://github.com/IReaderorg/Omnira/releases/latest) and choose a file under **Assets**.

- **Android APK** — Most phones use the file ending in `android-arm64.apk`. Open the APK to install it. For older 32-bit ARM devices, choose `armeabi-v7a`. For x86-64 devices, choose `x86_64`.
- **Windows x64** — Download the portable `windows-x64.zip` package, extract the entire folder and run `omnira.exe`.
- **Command line** — The separate `omnira-cli-*.zip` packages run the [engine and source tools](docs/engineering/cli-reference.md) on Windows and Linux.

[Verify your download](docs/engineering/signed-releases.md#verify-a-download) using the release signatures, `SHA256SUMS` and GitHub build attestations. You can also [browse all releases](https://github.com/IReaderorg/Omnira/releases) or [build from source](#run-the-app).

## Get started

### Read, listen or watch

- **Web novels and ebooks** — [Open a book](#open-your-first-book), save chapters for offline reading or [listen with text-to-speech](#listen-with-text-to-speech).
- **Manga, manhwa and comics** — Open a CBZ file, choose right-to-left paging for manga or scroll vertically through a webtoon. Double-tap a panel to zoom in.
- **Movies and series** — [Install a compatible source](#install-sources), choose a movie or episode, then select an available quality and [subtitle track](#choose-video-subtitles). Resume playback where you left off.

Bring your own files or add a source you trust. Omnira doesn't include a catalog of books, movies or series.

### Open your first book

1. Finish [setup](docs/onboarding.md) and choose a backup folder or app storage. Cloud and [community services](docs/community.md) are optional.
2. Open **Library → ⋮ → Import a file** and choose a book on your device.
3. Select the book and tap **Start reading**. Tap the middle of the page to show or hide the controls.

### Which files can I read offline?

| Format | How it opens |
| --- | --- |
| EPUB | Adjust the font, margins and line spacing, or listen to the text aloud. |
| CBZ | Read manga and comics page by page, including right to left, or scroll vertically through manhwa and webtoons. |
| TXT and Markdown | Import UTF-8 files or UTF-16 files with a byte order mark. |
| PDF | Import [supported PDFs](docs/pdf.md) up to 32 MiB. Text reflows in the reader, so complex layouts may lose their original spacing and reading order. |

If you're reading from an [optional source](#install-sources), [download the chapters](#keep-chapters-offline) before going offline.

<a name="bring-your-library"></a>

### Move from IReader or LNReader

Omnira is the official successor to [IReader](https://github.com/IReaderorg/IReader). It uses a separate profile and Android package, `dev.omnira.app`. Keep your old app and backup until you've checked the imported books.

- **IReader** — Download the chapters you want to keep, then export a backup with chapter content, metadata and history.
- **LNReader** — Export a ZIP backup with `download.zip` enabled to include downloaded text.

In Omnira, open **More → Backup and restore → Restore backup**. Choose your [IReader or LNReader backup](docs/legacy-import.md) or an [Omnira `.nrb` archive](docs/backup.md). Check the preview for duplicates and chapters missing offline text before you restore.

> [!IMPORTANT]
> Omnira backups are **unencrypted** and can include book text, history, highlights and private notes. Keep them private. [App Lock](docs/privacy.md) limits access through the app. It leaves the database and exported files unencrypted.

## Reading and listening

To try the night theme in the preview, open **Settings → Reader → Reading Presets** inside a chapter and choose **Night Focus**.

<p align="center">
  <a href="docs/media/library.png"><img src="docs/media/library.png" width="23.5%" alt="Omnira library grid with unread and downloaded chapter counts"></a>
  <a href="docs/media/book.png"><img src="docs/media/book.png" width="23.5%" alt="The Night Ferry by Nora Vale with eight chapters available offline"></a>
  <a href="docs/media/appearance.png"><img src="docs/media/appearance.png" width="23.5%" alt="Reader settings showing Lora type and scroll, page and infinite modes"></a>
  <a href="docs/media/night.png"><img src="docs/media/night.png" width="23.5%" alt="Night Focus with chapter, playback and auto-scroll controls"></a>
</p>

[Watch the 17-second reading tour](docs/media/omnira-tour.mp4) or select a screenshot to enlarge it. The previews use sample books.

### Listen with text-to-speech

Open a text chapter, choose **Listen**, tap the paragraph where you want to start and press **Play**. Use **TTS Settings** to change the voice or speed. The [listening player](docs/speech.md) can highlight the current paragraph and pause when the sleep timer expires.

### Customize your reader

- **Bookshelf** — Long-press a book in [Library](docs/library.md) to organize titles into categories. Choose **Display** to switch between covers, a grid and a list.
- **Typography** — Change colors and spacing or import a trusted TTF or OTF font in [reader settings](docs/reader.md). **Infinite** scrolls across chapters already on your device.
- **Highlights and notes** — Turn on **Selectable Mode**, then long-press a passage to annotate it. [Backups include your annotations](docs/backup.md#highlights-and-notes).
- **Language** — Change the [interface language](docs/localization.md) under **More → App Language**. **More → Text & translation** manages [local text rules and translation](docs/translation.md). Translating a chapter sends its text to your chosen service after confirmation.
- **Reading goals** — Open **More → Reading Hub** to see [daily goals, badges and reading or listening time](docs/reading-insights.md) offline.

## Install sources

To browse an external catalog, add a repository and install a source. You can skip this step for local files.

1. Open **Sources → More source options (⋮) → Add repository**.
2. Enter a name such as **Omnira Sources** and paste the [catalog](https://github.com/IReaderorg/Omnira-sources) address.

   ```text
   https://raw.githubusercontent.com/IReaderorg/Omnira-sources/repo/index.min.json
   ```

3. Choose **Save repository → Available → Review repository**. With multiple repositories, use **Refresh repositories** and review each destination.
4. Choose **Install** next to a source and review its requested permissions. For a trusted local package, use **More source options → Add source / .wasm file**.

Publisher-marked 18+ entries are hidden by default. [Security & Privacy](docs/privacy.md) explains **Show NSFW Content** and **Adult Content Lock**. Hiding a source leaves previously saved books on the device.

### Choose video subtitles

Open **Subtitles → Automatic subtitles for new videos** to choose a language or **Off**. English is the initial preference. Omnira checks the video's supplied tracks and embedded text tracks. A manual choice takes priority for the current video.

To search separately with CineStream v11 and a compatible Omnira build, open **Source settings → Playback service 1** or **Playback service 2**. Enter a trusted public HTTPS Stremio manifest ending in `/manifest.json` that advertises subtitles. If it serves files from another site, review that HTTPS origin under **Media and subtitle sites**. Leave credentials and tokens out.

Start the movie or episode, open **Subtitles → Other subtitles**, choose the service and review the search. The service receives the title ID and episode coordinates. With no active track, a matching language loads automatically. You can also choose a returned track or a local subtitle file.

### Keep chapters offline

**Add to library** saves a linked book’s table of contents. Choose **Download all** or select individual chapters to save the text. Check for **Offline** beside a chapter before disconnecting.

- Use **More → Downloads** to pause, retry or cancel jobs. Resume pending downloads after restarting the app or restoring a backup. Removing a downloaded copy preserves bookmarks and reading progress.
- Choose **Update** on a book or **Refresh** in Library or Updates to check for new chapters. Omnira appends new chapters and preserves the order of saved ones.
- For a failing source, long-press its entry and select **Source report & recovery**. Review the report before sharing it. **More → Diagnostics** offers a [read-only library check](docs/web-server.md#diagnostics).

## Run the app

The [Flutter app](app/) handles presentation and interaction. The [Rust engine](engine/) owns imports, SQLite storage, offline downloads and the WebAssembly source sandbox. The [command-line client](docs/engineering/cli-reference.md) can run the engine without Flutter.

### Windows development setup

Use Flutter **3.50.3** with Dart **3.14.3**, Python **3.11+** and rustup with the [pinned Rust toolchain](engine/rust-toolchain.toml). Install Visual Studio with **Desktop development with C++**, the Windows SDK and CMake. Android builds also need the Android SDK, Flutter’s selected NDK and a compatible JDK. The project uses JDK 21 for testing.

Run these commands in PowerShell. The Chrome preview uses an in-memory library that resets on reload.

```powershell
git clone https://github.com/IReaderorg/Omnira.git
cd Omnira
./tool/dev.ps1 doctor
./tool/dev.ps1 preview
```

For persistent storage, stop the preview and choose a target from the repository root.

| Target | Command |
| --- | --- |
| Native Flutter app on Windows | `./tool/dev.ps1 windows` |
| Windows desktop window with WebView2 | `./tool/dev.ps1 app` |
| [Browser with the Rust engine](docs/web-server.md) | `./tool/dev.ps1 serve`, then open <http://127.0.0.1:8787> |
| Android device | Run `flutter devices`, then `./tool/dev.ps1 android -Device <id>` |
| Android ARM64 debug APK | `./tool/dev.ps1 apk` |

Both `serve` and `app` use your regular library by default. For an isolated browser session, use `./tool/dev.ps1 serve -DataDir "$PWD/.local/demo"`. With the server running, start `./tool/dev.ps1 web` in a second terminal for hot reload.

### Test changes

| Task | Command |
| --- | --- |
| Preview checks for changed files | `./tool/dev.ps1 verify -Changed -DryRun` |
| Test a feature and related contracts | `./tool/dev.ps1 verify -Feature downloads` |
| Run the first-book widget test | `./tool/dev.ps1 test -TestPath test/widget_test.dart` |
| Check Rust, formatting, Flutter analysis and widget tests | `./tool/dev.ps1 check` |
| Test the native bridge on Windows | `./tool/dev.ps1 native` |
| Run the full Windows and web suite | `./tool/dev.ps1 verify -Full` |

> [!WARNING]
> For Android integration tests, use **`./tool/dev.ps1 native -Device <id>`** on an authorized test device. It checks and installs the separate `dev.omnira.app.probe` package. Running `flutter test -d <android-id>` directly can uninstall the reader and delete its library during cleanup.

<details>
<summary>Developer tools, build cache and bridge generation</summary>

| Task | Command |
| --- | --- |
| Open the [component playground](docs/engineering/playground.md) | `./tool/dev.ps1 playground -Device chrome -Story reader` |
| Run [CLI diagnostics](docs/engineering/cli-reference.md) | `python -B tool/dev.py cli dev diagnostics --json` |
| Create a [disposable library](docs/engineering/fixtures.md) with the CLI on PATH | `omnira dev fixture create --books 1000` |
| Replay a [synthetic case](docs/engineering/reproductions.md) | `omnira dev reproduce <id> --dry-run` |
| Run [benchmarks](docs/engineering/benchmarking.md) | `./tool/dev.ps1 benchmark` |
| Inspect [test timings](docs/engineering/dev-metrics.md) | `python -B tool/dev.py metrics bottlenecks --json` |
| Check [warm tools](docs/engineering/warm-tools.md) | `python -B tool/dev.py warm status --resource web --resource gradle` |
| Measure [web transfers](docs/engineering/web-transfer.md) | `python -B tool/web_transfer.py --port 8787 --json` |
| Inspect [parallel workspaces](docs/engineering/workspaces.md) | `./tool/dev.ps1 workspace -Status` |
| Preview the [integration queue](docs/engineering/integration-queue.md) | `./tool/dev.ps1 queue -Plan -Manifest .local/tasks.json` |

The server and WebView2 launchers reuse a validated web build. Inspect it with `./tool/dev.ps1 cache -Status -Json`. Use `./tool/dev.ps1 cache -Invalidate` after editing dependencies directly in the SDK or Pub cache. Use `-SkipWebBuild` only with a current validated build. Run builds that share an output directory one at a time.

The development launchers [prune old build caches](docs/engineering/rust-builds.md#development-disk-use) before builds and tests. They keep seven days of intermediates, or one day when the checkout drive has less than 35 GiB free. Direct Cargo and Flutter commands bypass this cleanup.

After changing the typed Rust API, run `./tool/dev.ps1 generate` with `flutter_rust_bridge_codegen` 2.13.0, cargo-expand and libclang installed. See the [application contract audit](docs/engineering/application-contracts.md).

</details>

## Contributing

You can contribute to the Flutter app, Rust engine or community sources.

Start with the [architecture](ARCHITECTURE.md), [design guide](DESIGN.md) and [project instructions](AGENTS.md). Pick a workflow from the [migration plan](MIGRATION.md), reproduce it with sample data and run the [affected checks](docs/engineering/smart-tests.md). When [reporting a problem](https://github.com/IReaderorg/Omnira/issues), include the platform, version and steps to reproduce. Omit private books, backups and credentials.

### Help build and maintain sources

Omnira runs external sources as sandboxed WebAssembly (`.wasm`) modules compiled from Rust. We welcome developers who want to build and maintain sources for novels, manga, comics, movies and series.

- Browse existing sources, open issues, or submit a pull request in **[IReaderorg/Omnira-sources](https://github.com/IReaderorg/Omnira-sources)**.
- Review the [WebAssembly source contract](docs/wasm-sources.md) and the [Rust guest SDK (`engine/source_sdk`)](engine/source_sdk/).
- Test and debug your `.wasm` modules locally and offline with `omnira-source` before opening a PR.

### Developer references

- **App development** · [Feature coverage](PARITY.md) · [Reference inventory](inventory.tsv) · [Roadmap](docs/engineering/productivity-roadmap.md) · [Engineering log](docs/engineering/progress.md)
- **Automation** · [Source and download commands](docs/engineering/source-cli.md) · [Library updates](docs/engineering/update-cli.md) · [Isolated profiles](docs/engineering/fixtures.md)

## Disclaimer

> [!NOTE]
> **Omnira does not provide, host, bundle, or distribute any content of any kind.**

- Omnira is strictly a local reader, media player, and sandboxed WebAssembly source host. The application ships with **no built-in sources, repositories, books, manga, manhwa, comics, movies, series, or streams**.
- The Omnira project and its developers have **no affiliation** with any third-party websites, repositories, or content providers, and do not control or endorse any external sources added by users.
- Users are solely responsible for any local files, third-party repositories, or `.wasm` sources they choose to import or install, and for complying with all applicable laws in their jurisdiction.
- **DMCA & copyright inquiries:** Because Omnira does not host, store, index, or supply any third-party media or content, Omnira cannot take down external content and is not responsible for how users obtain content. Any DMCA or copyright takedown notices regarding third-party media must be directed to the actual hosting provider or website operator.

## License and credits

Omnira is licensed under the [Apache License 2.0](LICENSE). Its interface adapts [IReader](https://github.com/IReaderorg/IReader). See the [third-party notices](NOTICE.md) and [bundled font licenses](app/assets/fonts/).

<p align="center">
  <img src="app/assets/mira/reading_spectacles.webp" width="92" alt="Mira reading a book"><br>
  <a href="#omnira">Back to top</a>
</p>
