# LNReader runtime

## Status and boundaries

`engine/js_runtime` is a standalone Rust library for the bundled LNReader interface. The Flutter UI still treats LNReader plugins as preview-only. Do not enable third-party execution until an isolated host, enforceable publisher trust, a network policy, cancellation and end-to-end device tests are in place.

The [AllNovelFull entry in the repository used by IReader](https://github.com/kazemcodes/lnreader-plugins-unminified/blob/repo/plugins/english/AllNovelFull%5Breadnovelfull%5D.js) was inspected as text at Git blob `f5be2747df78105fe058202ec397fed533e8c11f`. It supplied the ABI reference. All executable tests use local synthetic modules, including an `exports.default` bundle which later assigns `module.exports = this`. No downloaded script or website content was executed.

### Host contract

Call `execute(&plugin, operation, &limits, &cancellation, &mut broker)` on a supervised worker. Each call creates and drops its own QuickJS runtime and context. The host passes the original plugin ID, UTF-8 source text and its exact user-approved HTTPS origins. Do not accept grants from plugin metadata. Store grants against the approved plugin identity and reviewed content hash. Authentication of the script is a host responsibility. Checking the exported ID only prevents accidental binding to another plugin.

| Rust operation | JavaScript call | Typed result |
| --- | --- | --- |
| `Popular { page, latest }` | `popularNovels(page, { filters: plugin.filters, showLatestNovels: latest })` | Books |
| `Search { term, page }` | `searchNovels(term, page)` | Books |
| `Novel { path }` | `parseNovel(path)` | Name, path, cover, summary, author and ordered chapters |
| `Chapter { path }` | `parseChapter(path)` | Untrusted HTML string |

Pages start at 1. Arguments are passed as values and paths are opaque. Treat all returned data as untrusted. Sanitize chapter HTML, strip scripts, block external subresources and validate cover URLs before any fetch. Do not pass returned markup into a privileged WebView.

The shim includes promise-driven UTF-8 `fetch`, a small `Headers` interface, URL resolution and common `URLSearchParams` methods. It assumes the plugin bundles its own parsers. Browser DOM, Node, native loaders, external modules, persistent storage, binary responses, authentication, general timers, challenges and custom filter editing are outside this slice. A plugin relying on any of these may fail. The runtime defines no network, filesystem or process API.

### Limits

| Resource | Default |
| --- | --- |
| Script and VM | 3 MiB script, 32 MiB QuickJS heap, 512 KiB JS stack |
| Work | 12 seconds per operation, 4,096 promise jobs, 12 fetches |
| Transport | 64 KiB per serialized request, 2 MiB per response body, 8 MiB total response bodies, 16 KiB of headers per message |
| Results | 2 MiB serialized output, 500 books, 10,000 chapters |
| Identity and keys | 180-byte plugin ID, 4,096-byte keys and terms, 32 approved origins |

The binding is pinned to `rquickjs 0.14.0` for [single-job stepping](https://docs.rs/rquickjs/0.14.0/rquickjs/struct.Ctx.html#method.execute_pending_job). Check cancellation and deadline on every turn. The runtime interrupt handler also checks while JS runs. Pending promises with no work fail immediately. Keep the default allocator configuration so the [engine allocation cap](https://docs.rs/rquickjs/0.14.0/rquickjs/struct.Runtime.html#method.set_memory_limit) remains effective. Host allocations, the OS stack, native parsing and blocking broker calls need independent process limits and a host watchdog. An engine interrupt alone cannot guarantee a hard process deadline.

### Broker requirements

- All connections require an exact approved origin, including the first one. An unknown valid origin returns `OriginRequired` without invoking the broker. Prompt for a specific grant and retry only after an explicit decision. Avoid blindly replaying operations containing POST requests.
- The worker rejects non-HTTPS URLs, credentials, IP literals, local suffixes, nonstandard ports and redirects. It forwards GET or POST with selected headers only. Credentials, host overrides and response cookies are stripped. Validate the whole request again in the controlling process.
- The controlling broker must enforce deadlines and cancellation during I/O. Inspect DNS answers and the connected peer, deny private and reserved addresses, avoid proxy and credential inheritance, refuse redirects, and count bytes as decompressed data arrives. Stop at `FetchPolicy.max_bytes` before buffering. Keep explicit user consent and publisher controls outside the worker.
- A script engine is native code. Use an OS-isolated worker with no ambient app files, network access or credentials. Terminate that specific worker on timeout or cancellation. Never execute plugins directly in the Flutter process. Treat requests from the worker as hostile even when the transport is private.

## Reproduction

From `engine/js_runtime`, run `cargo test --locked`, `cargo test --locked --release`, `cargo fmt --check` and `cargo clippy --locked --all-targets -- -D warnings`. Tests include a cancelled loop, deadline interruption, stalled promises, bounded jobs, heap and stack pressure, disallowed module loading, missing consent, spoofed request headers, redirects and aggregate response limits.

Run `cargo run --locked --release --example probe` for a synthetic benchmark with a fresh VM and an in-memory broker. One Windows x64 run measured 833 µs median for a 304-byte script and 41,950 µs for a generated 1,048,890-byte array-heavy script, nine calls each. The release probe was 1,726,976 bytes on Windows and 2,397,640 bytes when linked for Android arm64 API 24. These sizes include the test driver and Rust dependencies. They do not establish APK overhead, phone RAM use or real plugin latency. No Android execution is implied by linking.

Android requires target-specific `bindgen`. On Windows, the verified environment uses Rust 1.98.1, the `aarch64-linux-android` target, Android NDK 29.0.13846066 and its `libclang.dll`. The local NDK 28 installation lacked that DLL. Set the NDK host toolchain, use clang targeting `aarch64-linux-android24` and pass its sysroot and resource directory to bindgen with forward slashes. Then run `cargo build --locked --release --target aarch64-linux-android --example probe`. Verify the resulting ELF with the NDK's `llvm-readelf`.

## Dependencies and notices

The lockfile pins [rquickjs](https://github.com/DelSkayn/rquickjs) and its [QuickJS-NG](https://github.com/quickjs-ng/quickjs) engine, both MIT-licensed. The bundled C sources report QuickJS-NG 0.16.2. The Rust URL, Serde and serde_json packages offer MIT or Apache-2.0. Include the corresponding notices and review transitive licenses before distribution. The runtime carries no plugin code, icons or third-party book data.
