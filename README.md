<h1 align="center">
  <a href="#install">
    <picture>
      <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/omnira-still.webp">
      <img src="docs/media/omnira.svg" width="100%" alt="Omnira — Open The Night Ferry from your library, read offline and switch to Night Focus. Jump to installation.">
    </picture>
  </a>
</h1>

<p align="center">
  <strong>Official offline reader &amp; player for novels, ebooks, manga, manhwa, comics, movies and series.</strong><br>
  Bring your own library, listen to chapters, watch episodes and pick up where you left off.
</p>

<p align="center">
  <a href="https://github.com/IReaderorg/Omnira/releases/latest">
    <img src="https://img.shields.io/github/v/release/IReaderorg/Omnira?include_prereleases&style=for-the-badge&label=Download%20Latest&color=071839" alt="Download latest release on GitHub">
  </a>
</p>

<p align="center">
  <img src="docs/media/platforms.svg" width="218" height="28" alt="Android and Windows">
</p>

<p align="center">
  <a href="#install"><strong>Install</strong></a> ·
  <a href="https://github.com/IReaderorg/Omnira/releases/latest">GitHub Releases</a> ·
  <a href="#get-started">Get started</a> ·
  <a href="#install-sources">Sources</a> ·
  <a href="#contributing">Contribute</a> ·
  <a href="#disclaimer">Disclaimer</a> ·
  <a href="docs/engineering/cli-reference.md">CLI guide</a>
</p>

<p align="center">
  <a href="docs/media/library.png"><img src="docs/media/library.png" width="23.5%" alt="Library grid with four illustrated sample books and unread and downloaded chapter counts"></a>
  <a href="docs/media/book.png"><img src="docs/media/book.png" width="23.5%" alt="The Night Ferry by Nora Vale with eight chapters available offline"></a>
  <a href="docs/media/appearance.png"><img src="docs/media/appearance.png" width="23.5%" alt="Reading preferences with a Lora font preview and scroll, page and infinite modes"></a>
  <a href="docs/media/night.png"><img src="docs/media/night.png" width="23.5%" alt="The Last Crossing in Night Focus with chapter, playback and auto-scroll controls"></a>
</p>

<p align="center">
  <a href="docs/media/omnira-tour.mp4"><strong>From the library to Night Focus</strong> (17-second MP4)</a><br>
  Flutter previews with sample books. Select a screenshot to enlarge it.
</p>

## Install

Omnira is now **official** and ready for daily use on Android and Windows. It supports **novels, ebooks, manga, manhwa, comics, movies and series** — with local library management, offline downloads, TTS listening, video & subtitle playback, highlights and notes, backups, IReader migration, and sandboxed WebAssembly sources all working end-to-end.

**[Download the latest release on GitHub →](https://github.com/IReaderorg/Omnira/releases/latest)** · [Browse all releases](https://github.com/IReaderorg/Omnira/releases)

| Platform | Package on GitHub Releases | How to install |
| --- | --- | --- |
| **Android** | `Omnira-*-android-arm64.apk` *(also `armeabi-v7a` and `x86_64`)* | Download the APK from [GitHub Releases](https://github.com/IReaderorg/Omnira/releases/latest) and install it on your device. Most modern phones use `arm64`. |
| **Windows** | `Omnira-*-windows-x64.zip` | Download the portable ZIP from [GitHub Releases](https://github.com/IReaderorg/Omnira/releases/latest), extract it, and run `omnira.exe`. |
| **CLI** | `omnira-cli-*.zip` | Standalone engine and source CLI packages for Windows and Linux on [GitHub Releases](https://github.com/IReaderorg/Omnira/releases/latest). |

Every official release includes Ed25519 signatures (`.sig`), `SHA256SUMS`, and GitHub build attestations — see [Verify a download](docs/engineering/signed-releases.md#verify-a-download). You can also [run the app from source](#run-the-app).

## Get started

Omnira is the official Flutter and Rust successor to [IReader](https://github.com/IReaderorg/IReader). Your library lives on your device — reading local books requires no account, source repository, or internet connection.

### Open your first book

1. Complete [setup](docs/onboarding.md). Choose a backup folder or use app storage. Cloud and [community services](docs/community.md) are optional.
2. Open **Library → ⋮ → Import a file**. Choose an EPUB, CBZ, TXT, Markdown or [supported PDF](docs/pdf.md). For TXT and Markdown, use UTF-8 or UTF-16 with a byte order mark.
3. Open the book and choose **Start reading**. Tap the middle of the page to show or hide the controls.
4. To try the look shown above, open **Settings → Reader** in the chapter, swipe through **Reading Presets** and choose **Night Focus**.

### Bring your library

Omnira uses its own profile and Android package, `dev.omnira.app`. If you are moving from IReader, download the chapters you want offline before exporting. Include chapter content, metadata and history. A metadata-only backup cannot restore missing text.

Open **More → Backup and restore → Restore backup**, select a [supported IReader backup](docs/legacy-import.md) or an [Omnira `.nrb` file](docs/backup.md) and review the preview before applying it.

> [!IMPORTANT]
> Omnira backups are **unencrypted** and can include book text, history, highlights and private notes. Keep them private. [App Lock](docs/privacy.md) limits access through the app. It leaves the database and exported files unencrypted.

## Reading and listening

| To do this | Start here |
| --- | --- |
| Organize a collection | Long-press a book in [Library](docs/library.md) to select several titles, change categories or mark chapters as read. Switch between a grid, covers and a list under **Display**. |
| Adjust the page | In [reader settings](docs/reader.md), change spacing, margins and colors, or import a trusted TTF or OTF font. **Infinite** scrolls across chapters already on the device. |
| Annotate a passage | Enable **Selectable Mode**, then long-press text to highlight it or add a note. [Highlights and notes](docs/backup.md#highlights-and-notes) travel with your backup. |
| Listen from a paragraph | Tap the headphones in the reader, select a paragraph and press **Play**. The [listening player](docs/speech.md) offers voice controls, a sleep timer and its own layout. |
| Change the language | Use **More → App Language** for the [interface](docs/localization.md). **More → Text & translation** manages [local text rules and translation](docs/translation.md). Translating a chapter sends its text to your chosen service after confirmation. |
| Track reading time | Open **More → Reading Hub** for [daily goals, badges and reading or listening time](docs/reading-insights.md). The profile works offline. |

## Install sources

Omnira ships without built-in sources or repositories. Skip this section if you only read local files.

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

Contributions are very welcome — both on the core app and on community sources!

Start with the [architecture](ARCHITECTURE.md), [design guide](DESIGN.md) and [project instructions](AGENTS.md). Pick a workflow from the [migration plan](MIGRATION.md), reproduce it with sample data and run the [affected checks](docs/engineering/smart-tests.md). When [reporting a problem](https://github.com/IReaderorg/Omnira/issues), include the platform, version and steps to reproduce. Omit private books, backups and credentials.

### Help build and maintain sources

Omnira runs external sources as sandboxed Rust-compiled WebAssembly (`.wasm`) modules, and **we are actively looking for developers to help build, fix, and maintain sources** for novels, manga, manhwa, comics, movies, and series.

- Browse existing sources, open issues, or submit a pull request in **[IReaderorg/Omnira-sources](https://github.com/IReaderorg/Omnira-sources)**.
- Review the [WebAssembly source contract](docs/wasm-sources.md) and the [Rust guest SDK (`engine/source_sdk`)](engine/source_sdk/).
- Test and debug your `.wasm` modules locally and offline with `omnira-source` before opening a PR.

- **App development** · [Feature coverage](PARITY.md) · [Reference inventory](inventory.tsv) · [Roadmap](docs/engineering/productivity-roadmap.md) · [Engineering log](docs/engineering/progress.md)
- **Extensions** · [WebAssembly source contract](docs/wasm-sources.md) · [Rust SDK](engine/source_sdk/) · [Sources and plugins](https://github.com/IReaderorg/Omnira-sources)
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
