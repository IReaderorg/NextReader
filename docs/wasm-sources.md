# External Rust WebAssembly Sources

Omnira ships with **zero hardcoded sources and zero hardcoded repositories**. Every external source is a Rust crate compiled to `wasm32-unknown-unknown` (`.wasm`) and executed inside the Rust engine via **`wasmi`** (a pure-Rust interpreter with no JIT).

The same guest binary targets the Rust host on each supported platform. Browser handoff and device behavior still need platform-specific verification. See the [source compatibility matrix](engineering/source-compatibility.md) for the tested operations and limits.

---

## Architecture

- **Guest SDK** in `nextreader-sources/sdk` defines ABI v1 (`nextreader_abi_version() -> u32 == 1`), the `Source` trait and typed models (`BookPage`, `BookDetails`, `ChapterPage`, `ChapterPageContent`). The app's `engine/source_sdk` mirror serves existing host consumers during migration.
- **Host Runtime (`engine/source_host`):** Runs `.wasm` modules inside `wasmi` with:
  - Linear memory cap (default **32 MiB**) enforced by `wasmi::ResourceLimiter`
  - Deterministic **fuel metering** (default **50M instructions**) to stop infinite loops
  - Wall-clock deadline and cooperative cancellation
  - Compiled `wasmi::Module` cache keyed by SHA-256 so batch chapter downloads and global search reuse compiled modules
  - **Host-owned capabilities** exposed via integer handles so `.wasm` files stay small (~100–150 KB before `wasm-opt -Oz`):
    - `http_request` — the app's `reqwest`/`rustls` transport and the host's `ureq` transport with hop-by-hop SSRF-checked redirects, bounded `gzip`/`brotli` decompression, charset decoding, and per-source isolated cookie jars
    - `html_*` — host-owned `scraper` CSS selector engine
    - `webview_fetch` — optional platform WebView port for JS-rendered (CSR/SPA) pages and Cloudflare challenges with a bounded retry for the current source, grants and browser session
    - `setting_get` / `setting_set` — source-scoped key-value preferences

---

## Repository `index.json` Schema (v1)

Users add external HTTPS repository URLs themselves (or install a local `.wasm` file).

```json
{
  "repo_version": 1,
  "name": "Example Community Sources",
  "sources": [
    {
      "id": "org.example.novels",
      "name": "Example Novels",
      "lang": "en",
      "version": 1,
      "abi": 1,
      "nsfw": false,
      "origins": ["https://novels.example.org"],
      "cover_origins": ["https://cdn.example.org"],
      "wasm_url": "https://sources.example.org/wasm/example_novels.wasm",
      "sha256": "<64-char lowercase hex sha256>",
      "icon_url": "https://sources.example.org/icons/example_novels.png",
      "description": "Reads novels from Example Novels."
    }
  ]
}
```

### Security & Install Rules
1. `abi` must equal the host ABI (`1`).
2. `sha256` is verified against the downloaded `.wasm` bytes before staging.
3. The manifest is inspected in a `wasmi` sandbox with networking disabled. Before writing any files, repository installs check the selected ID, version, language, content rating and ABI against the module. A mismatch preserves the installed source and its settings.
4. Network requests are only allowed to user-approved canonical HTTPS origins (plus optional `cover_origins` for images). Every redirect hop is re-checked against both approved origins and public IP DNS answers (SSRF defense).
5. Installing, upgrading, or removing a source never deletes saved offline chapters or reading progress.

Use `wasm_install_from_url_for_source` on native and server clients. Supply the selected `entry` with its approved website and cover origins, and the optional `repositoryUrl`. The installer rejects an ID mismatch with `source.id_mismatch` and other manifest mismatches with `source.metadata_mismatch`. The older `wasm_install_from_url` accepts a digest without a selected identity. Update the server before installing from a newer client. A failed request never falls back to the older operation.

Press and hold a source and open **Source report & recovery** to preview a [redacted report](web-server.md#diagnostics). For a repository install, recovery locates only that ID and shows the proposed permissions and digest for approval. The app checks the installation, refreshed registry and report before showing success. A locally installed file has no repository to query.

---

## Authoring & Testing a Source Locally

Work in a standalone `nextreader-sources` checkout. Follow its `AUTHORING.md` for the pinned Rust toolchain, the `wasm32-unknown-unknown` target and locked dependencies. The examples below assume the dependencies are already available offline.

The regular layout is `sources/<category>/<language>/<slug>/`. Test Source and FreeWebNovel live in `sources/novels/en/testsource/` and `sources/novels/en/freewebnovel/`. Illustrated chapters use `sources/manga/` and films use `sources/video/movies/`. Keep the SDK shared through the workspace. A direct guest implements `nextreader_source_sdk::Source` and calls `export_source!(MySource);`. The HTML factory remains optional.

Build the existing pair from the source repository root.

```sh
cargo build --offline --locked --target wasm32-unknown-unknown --release -p source_en_testsource -p source_en_freewebnovel
```

With a trusted compatible `nextreader-source` executable and the default Cargo target directory, inspect the module and replay synthetic cases locally.

```sh
nextreader-source inspect target/wasm32-unknown-unknown/release/source_en_testsource.wasm
nextreader-source test target/wasm32-unknown-unknown/release/source_en_testsource.wasm --cases tools/cases/testsource.json
nextreader-source test target/wasm32-unknown-unknown/release/source_en_freewebnovel.wasm --cases tools/cases/freewebnovel.json
```

Use the configured target directory if it differs. Keep remote access and reader approval separate from offline replay. See the [source CLI guide](engineering/source-cli.md#standalone-source-authoring) for selectors and tool availability.
