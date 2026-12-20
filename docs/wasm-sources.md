# External Rust WebAssembly Sources

NextReader ships with **zero hardcoded sources and zero hardcoded repositories**. Every external source is a Rust crate compiled to `wasm32-unknown-unknown` (`.wasm`) and executed inside the Rust engine via **`wasmi`** (a pure-Rust interpreter with no JIT).

The same guest binary targets the Rust host on each supported platform. Browser handoff and device behavior still need platform-specific verification. See the [source compatibility matrix](engineering/source-compatibility.md) for the tested operations and limits.

---

## Architecture

- **Guest SDK (`engine/source_sdk`):** Defines ABI v1 (`nextreader_abi_version() -> u32 == 1`), the `Source` trait, typed models (`BookPage`, `BookDetails`, `ChapterPage`, `ChapterPageContent`), and a `SimpleHtmlSite` helper.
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

Prerequisites for source authors: **only Rust + `rustup target add wasm32-unknown-unknown`** (no Flutter, Android SDK, JDK, or Visual Studio C++ required).

1. Implement `nextreader_source_sdk::Source` and call `export_source!(MySource);` (see [fixture_novel/src/lib.rs](../engine/source_examples/fixture_novel/src/lib.rs)).
2. Build for WebAssembly:
   ```sh
   cargo build --target wasm32-unknown-unknown --release
   ```
3. Inspect and test your `.wasm` locally with the CLI:
   ```sh
   cargo run --manifest-path engine/source_cli/Cargo.toml -- inspect path/to/my_source.wasm
   cargo run --manifest-path engine/source_cli/Cargo.toml -- popular path/to/my_source.wasm https://novels.example.org 1
   ```
4. For Next.js/Nuxt/SPA sites, parse embedded `__NEXT_DATA__` JSON or call the site's JSON API directly from Rust; for browser-only challenges, call `nextreader_source_sdk::host::webview::get(url)`.
