# Running existing IReader extensions

## What works today

Use **Sources → Add source → Review** to inspect an index from HTTPS, a JSON file or pasted text. You can filter by name, package, language, source ID or runtime. Expand a row to check its identity and filenames or plugin host. Only the [declarative sources](source-format.md) can be installed. A legacy index review never downloads icons, APKs, JARs or scripts. Closing it discards the inventory.

The decoder lives in `app/lib/features/sources/data/extension_index.dart`. Its `ExtensionListing` stays separate from the installable `Source` type. The registry and preference store only accept declarative rules. These checks establish which entries can be identified. A source still needs a working runtime and an accessible site before it can supply books.

## Evidence and reproducible samples

Paths below are relative to three independent repositories. The first two revisions are local reference checkouts. Snapshot counts can change as the catalogs evolve.

| Reference | Revision | Use |
| --- | --- | --- |
| IReader | `1773288d520e6e45fbd0f71abe347c12f1f5a4a8` | Consumer models, loaders, source API and tests |
| IReader-extensions | `758284b5800ddfc1e03d328786596d6c969a7171` | Packaging, generated classes and fixtures |
| [IReader published catalog](https://github.com/IReaderorg/IReader-extensions/tree/13c305b18d6061dd185095f1d468b28d2ab76f1e) | Local `origin/repov2` at `13c305b18d6061dd185095f1d468b28d2ab76f1e` | 165 unique native IDs and packages. Each had both an APK and a JAR at the expected path. 83 had the corresponding PNG. The separate JS index had one entry. |
| [LNReader index used by IReader](https://github.com/kazemcodes/lnreader-plugins-unminified/blob/repo/plugins/plugins.min.json) | Git blob `0ff6e70fdaa6cd8b5e0f6036dd2ac84dafa86f4b` | 394 unique plugin IDs |

The actual presets are in IReader `feature/settings/src/commonMain/kotlin/ireader/presentation/ui/settings/repository/AddingRepositryScreen.kt`. Use its [native index](https://raw.githubusercontent.com/IReaderorg/IReader-extensions/repov2/index.min.json) and [LNReader index](https://raw.githubusercontent.com/kazemcodes/lnreader-plugins-unminified/refs/heads/repo/plugins/plugins.min.json) for a manual review. IReader's `JSPluginRepository.default()` points to another address. Prioritize the address exposed to users.

### On-disk contracts

Each published example is a JSON array. `app/test/sources/extension_fixtures.dart` contains one exact public metadata entry per format. The original parser and URL rules are in IReader `data/src/commonMain/kotlin/ireader/data/catalog/CatalogGithubApi.kt`. The native publisher is IReader-extensions `buildSrc/src/main/kotlin/RepoTask.kt`.

| Format | Fields | File resolution |
| --- | --- | --- |
| IReader native | `pkg, apk, name, lang, version, description` strings, `id` signed 64-bit integer, `code` integer, `nsfw` boolean. Publisher metadata can include `sourceDir`. | Resolve `apk/{apk}`, `jar/{stem}.jar` and optional `icon/{stem}.png` relative to the index. Preserve spaces in filenames through URL encoding. |
| LNReader | `id, name, version, url` strings. Optional `lang, description, iconUrl`. Preset includes `site`. | `url` is the JS file. Use the supplied absolute HTTPS URL. The review displays only its host. |
| IReader Kotlin/JS | Same base metadata as native. `file` and `initFunction` replace `apk`. The sample includes `iconUrl`. | Resolve `sources-bundle.js` alongside `js/js-index.min.json`. The sample declares `initFreeWebNovel`. This contract differs from LNReader's module export. |

Preserve decimal IDs before a browser JSON decoder can round long integers. For example, NovelDex `7550046916586684998` must return byte-for-byte. IReader uses `1_000_000_000_000 + abs(plugin.id.hashCode().toLong())` to map LNReader plugins. Reproduce Java's signed 32-bit UTF-16 hash, widen before taking the absolute value, then use decimal text. `anf.net` maps to `1000861571064`. Keep the original key as well. `Aa` and `BB` collide. A future persisted binding should include repository identity, format and package alongside the legacy ID and original book and chapter keys. The native and Kotlin/JS FreeWebNovel entries intentionally share an ID.

IReader compares native `code` and derives an LNReader version code by removing dots from `version` and parsing an integer, defaulting to 1. Keep the original version text for migration. Different versions can have the same derived code. Require explicit resolution for collisions or publisher changes.

## Runtime requirements

### Native APK and JAR extensions

In IReader-extensions, `extensions/AndroidManifest.xml` declares the `ireader` and `ireader.extension` features and the `source.class` entry `tachiyomix.extension.Extension`. Other metadata includes `source.id`, `source.name`, `source.lang`, `source.description`, `source.nsfw`, `source.icon`, `source.dir` and `source.assets`. `compiler/src/main/kotlin/ExtensionProcessor.kt` generates the class with a `Dependencies` constructor. Even an extension authored with declarative annotations can contain custom executable Kotlin.

The dependency contract is essential. `buildSrc/src/main/kotlin/extension-setup.gradle.kts` declares the source API, Kotlin standard library, coroutines, Ksoup, Ktor and other libraries as `compileOnly`. The publisher checkout's `gradle/libs.versions.toml` pins `io.github.ireaderorg:source-api` 1.5.3, Kotlin 2.5.0, Ktor 3.6.2 and Ksoup 0.2.6. Distinguish those build versions from the accepted extension package major version 2. Confirm linkage against built artifacts before selecting a compatibility set.

| Platform | Behavior in IReader | Proposed isolation boundary |
| --- | --- | --- |
| Android | `data/src/androidMain/kotlin/ireader/data/catalog/impl/AndroidCatalogLoader.kt` validates package, `ireader` feature and version major. It resolves relative class names and uses `DexClassLoader` for local APKs or `PathClassLoader` for installed packages. | Prototype an isolated service with a sealed, read-only input descriptor, a bounded IPC protocol and an explicit network broker. Test class loading on supported API levels. Keep unsupported OS or distribution configurations disabled. |
| Windows | `data/src/desktopMain/kotlin/ireader/data/catalog/impl/DesktopCatalogInstaller.kt` downloads the APK and attempts its JAR. `DesktopCatalogLoader.kt` reads the APK manifest and loads the JAR through `URLClassLoader`. It can fall back to `Dex2JarConverter.kt`. | Bundle an optional, restricted JVM helper with a pinned classpath. Use the published APK/JAR pair first. Fail closed on missing, stale or mismatched pairs. Keep conversion out of the first milestone. |

Both hosts must instantiate `ireader.core.source.Dependencies(httpClients, preferences)` and pass it to the extension constructor. The parent loader must own shared types so the returned object satisfies the same `Source` interface. Preserve runtime class and constructor names during shrinking. Verify the instance ID against the reviewed entry. A separate class loader alone provides no permission boundary. A helper using the main app's credentials or unrestricted filesystem access cannot safely host untrusted packages.

Use IReader `source-api/src/commonMain/kotlin/ireader/core/` as the API map.

- `source/Dependencies.kt` and `http/HttpClients.kt` define the HTTP clients, browser, configuration, cookie synchronization and preference contracts. Build a namespaced store and broker only permitted operations. Reject sources that need unavailable browser, account or challenge handling.
- `source/CatalogSource.kt` and `source/Source.kt` define listings, filters, commands, both `getMangaList` variants, `getMangaDetails`, chapter lists, pagination and `getPageList`. Host Kotlin suspend functions in the helper. Pass typed results and cancellation across IPC.
- `source/model/Page.kt` includes `Text`, `PageUrl`, `ImageUrl`, `ImageBase64`, `MovieUrl` and `Subtitle`. Preserve order. Report unsupported content when the reader cannot represent a page. Flattening everything into text loses data.

### LNReader JavaScript

IReader's consumer path is `domain-plugins/src/commonMain/kotlin/ireader/domain/js/`, especially `loader/JSPluginLoader.kt`, `bridge/JSPluginBridge.kt`, `bridge/JSPluginSource.kt` and `library/JSLibraryProvider.kt`. The Android and desktop `JSEngineFactory.kt` files choose J2V8 and GraalVM plugins, respectively, or a stub when unavailable.

Start with a single interruptible JS engine behind a Rust adapter on Android and Windows. Evaluate a QuickJS-based worker with bounded heap, stack, wall time and pending jobs. Keep it outside the UI process for untrusted packages. Build a fresh module scope, capture `exports.default`, support only reviewed imports, pump promises and timers, and broker `fetch`. Verify URL, text encoding, headers, response bodies, plugin-scoped storage and HTML parsing with offline fixtures. Some bundles include their own libraries. Add Cheerio and htmlparser2 compatibility only for plugins requiring those modules.

The [AllNovelFull bundle](https://github.com/kazemcodes/lnreader-plugins-unminified/blob/repo/plugins/english/AllNovelFull%5Breadnovelfull%5D.js) at blob `f5be2747df78105fe058202ec397fed533e8c11f` was inspected as text. It assigns `exports.default`, has its own compatibility code, calls `fetch` and exceeds one MiB of source text. Keep the existing 1 MiB index limit and define a separate bounded script budget after measuring the corpus. Avoid passing user input through concatenated script strings. Pass arguments through engine values.

| Call | First acceptance check |
| --- | --- |
| `popularNovels(page, options)` | Page 1 and 2 produce novel names, paths and optional covers. Preserve filter selections. |
| `searchNovels(term, page)` | Unicode, quotes and spaces round-trip without changing the script. Empty and failed results are distinct. |
| `parseNovel(path)` | Preserve opaque path keys, details, chapter order and pagination when supported. |
| `parseChapter(path)` | Sanitize returned content before rendering. Keep paragraph breaks, expose unsupported media, reject challenge pages. |

### IReader Kotlin/JS

Use a separate adapter for the single bundle entry. IReader-extensions `js-sources/src/jsMain/kotlin/IReaderSources.kt` exposes `SourceBridge` methods including `search`, `getPopular`, `getLatest`, `getBookDetails`, `getChapters` and `getContent`. IReader `data/src/commonMain/kotlin/ireader/data/catalog/js/JsRuntimeHost.kt` handles registration, promises and dispatch. Check the named initializer and registered source ID before routing a request. The 1,404,342-byte published bundle contains the names `initFreeWebNovel` and `SourceBridge`. That observation alone does not prove successful execution.

## Delivery sequence and release checks

1. **Inventory and identity.** Keep metadata inspection available offline. Run `flutter test --no-pub test/sources` and `dart analyze lib/features/sources test/sources` from `app`. The extension tests cover large signed IDs, escaped keys, duplicate entries, hash collisions, invalid URLs, path traversal, a mixed manifest and a narrow RTL review with enlarged text. Verify the full catalogs separately when changing the decoder. For the snapshots above, the Dart VM and the same decoder compiled to JavaScript under Node each accepted 165 native, 394 LNReader and one Kotlin/JS entry, with zero installable declarations.
2. **Introduce an engine contract.** Give each adapter a descriptor and explicit capabilities. Replace the assumption that every source carries CSS selectors and every book key is a URL. Preserve the existing CSS adapter behind a common catalog port. Store source bindings independently of offline text. Use a versioned request envelope containing request ID, runtime, package, source ID, operation, deadline and typed payload. Return ordered data, pagination and structured errors. Run the same fake adapter through search, details, a chapter and offline save before enabling executable hosts.
3. **Prove JavaScript compatibility offline.** Test a bundled local module with the four calls above, frozen HTTP responses, promise rejection, timeout, memory limits, worker termination and cancellation. Repeat with a reviewed, pinned plugin and a second plugin from another family. Compare results with IReader for the same fixture. Bring up Kotlin/JS separately after confirming its browser APIs and initialization work in the chosen engine.
4. **Prove native compatibility offline.** Build one reviewed artifact pair from IReader-extensions. Use `tools/ireader.py info` and `tools/ireader.py test` with the registered module name. Compare against `tools/android-check/src/main/kotlin/org/ireader/tools/sourcecheck/Smoke.kt` and `sources/en/noveldex/src/test/kotlin/ireader/noveldex/NovelDexTest.kt`. Feed the same `Command.Content.Fetch(html=...)` to the JAR and APK. Expect “First line.” and “Second.” in order, with no unrelated chapter text. Also check paid and challenge fixtures, missing classes, unsupported majors, stale pairs, wrong IDs and a second source using a different parser family. Verify Windows and Android release builds independently.
5. **Gate installation and updates.** The sampled indexes have no authenticated artifact digests. Define publisher trust and signed, versioned metadata for each binary and script. Bind APK/JAR pairs to one release and verify APK signer continuity. Stage files with strict byte and archive limits, verify offline, then commit the active version in a transaction. Keep the prior version available after cancellation, disk failure or a failed startup. Backups restore inert identities only. Never execute imported code during restore.
6. **Check confinement before external releases.** Deny direct filesystem, process, native library and credential access. Route network access through a broker with origin grants, DNS and redirect checks, request limits and per-source cookies. Test blocked origins, private addresses, cross-plugin data access, unbounded loops, oversized results, worker crashes and uninstall during an active request. Verify platform distribution requirements for the selected packaging model before enabling downloaded code.

Treat unsupported capabilities as visible per-source failures. Keep offline books readable after revocation, plugin removal or a failed update. Publish compatibility by tested package, version, platform and workflow. Index counts alone say nothing about site availability.
