# LNReader runtime

## Status and boundaries

`engine/js_runtime` is a standalone Rust library for the bundled LNReader interface. The Android and Windows builds package their isolated hosts by default. Host verification uses synthetic input. Keep downloaded plugins disabled until the app validates publisher trust, consent, network policy and safe rendering on supported devices.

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

Both JavaScript interfaces can supply a cover on a listing or a book. The client resolves it against the first approved website. Only artwork on that same HTTPS origin is eligible. The image helper checks every direct connection and redirect using the public-address and TLS checks for publisher files. It rejects compressed bodies, unsupported media types, mismatched lengths and internal book keys. It accepts JPEG and PNG candidates up to 4 MiB. The worker supplies only a URL. A missing or rejected image leaves the book readable, and stale results are discarded when authorization changes.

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

## Isolated hosts

Packaging the interpreter does not grant permission to run a downloaded script. Downloaded code is outside the current verification scope. The fixtures are synthetic and contain no remote catalog text or author content. The trusted application is responsible for publisher pinning, script integrity, per-origin consent, network policy, cancellation during I/O and safe HTML handling. Neither worker authenticates a package. Do not expose either transport to arbitrary callers.

### Flutter transport and broker

`app/lib/features/sources/data/js_worker/js_worker.dart` exports `JsWorker`, `JsRequest`, `JsOperation`, a cancellable job and typed broker requests. Call `available()` before presenting a source as runnable. Use `worker.run(request)` and await `job.result` for a terminal envelope. Call `job.cancel()` on revocation or navigation, and `worker.close()` when disposing the app-level owner. Each worker allows two simultaneous operations. Unsupported platforms, including the web preview, fail closed. The app must authenticate the exact script and supply the approved origins independently of the worker.

The broker validates serial order, origin, method, selected headers, per-message sizes, aggregate transfer and remaining time again in Dart. Its private [HTTP connection factory](https://api.dart.dev/dart-io/HttpClient/connectionFactory.html) rejects mixed and non-public DNS answers, connects directly to a selected public address, checks the peer, and explicitly establishes TLS for the approved hostname. The address checks exclude private and special-purpose ranges from the [IPv4](https://www.iana.org/assignments/iana-ipv4-special-registry/iana-ipv4-special-registry.xhtml) and [IPv6](https://www.iana.org/assignments/iana-ipv6-special-registry/iana-ipv6-special-registry.xhtml) registries. No cached credentials, custom certificate approvals, automatic proxies or redirects are used. The broker requests identity encoding and refuses compressed bodies. Sources that force compression, use non-UTF-8 text or rely on authentication may fail. Loopback and private responses must remain blocked even if DNS or a script asks for them.

### Protocol v1

`engine/js_host/wire` holds the common Rust envelope types and framing. Use one private stream per operation. Each frame starts with a four-byte unsigned big-endian byte count followed by one UTF-8 JSON object. Reject zero bytes, frames above 4 MiB, more than 20 MiB to the worker or more than 8 MiB from it. Grant at most 32 canonical HTTPS origins from trusted app state. Every broker request has its own strictly increasing serial starting at 1. These limits include wire escaping, so a body close to the VM size limit may still exceed a transport limit.

A trusted fixture can send this operation.

```json
{"v":1,"type":"run","id":"fixture","script":"exports.default={id:'fixture',async searchNovels(){return []}}","origins":[],"operation":{"kind":"search","term":"leaf","page":1}}
```

Other operations use `{"kind":"popular","page":1,"latest":false}`, `{"kind":"novel","path":"book"}` or `{"kind":"chapter","path":"chapter"}`. Process the following event pairs on the same private connection.

| Direction | Example |
| --- | --- |
| Worker asks | `{"v":1,"type":"fetch","serial":1,"request":{"url":"https://catalog.example.org/","method":"GET","headers":{},"body":null},"remainingMs":900,"maxBytes":100}` |
| App replies | `{"v":1,"type":"response","serial":1,"status":200,"headers":{},"body":"example"}` |
| App refuses or cancels | `{"v":1,"type":"denied","serial":1}` or `{"v":1,"type":"cancel","serial":1}` |
| Worker finishes | `{"v":1,"type":"result","output":{"Books":[]}}` or `{"v":1,"type":"error","error":{"OriginRequired":"https://catalog.example.org"}}` |

Results are tagged `Books`, `Novel` or `Chapter`. Treat every field and URL returned by a source as untrusted, even if it appears in a successfully decoded event. A malformed stream, cancellation, unexplained process exit or missed deadline is a failed operation. Never retry automatically with looser permissions.

### Android

The manifest registers a private [isolated service](https://developer.android.com/guide/topics/manifest/service-element). The worker has its own restricted UID. Android 10 and later use [one isolated binding per instance](https://developer.android.com/reference/android/content/Context#bindIsolatedService(android.content.Intent,int,java.lang.String,java.util.concurrent.Executor,android.content.ServiceConnection)), at most two at once. APIs 24–28 serialize requests and accept only one operation per worker process. The client checks the manifest flags, process name and ABI. The worker checks the caller against the application UID, rejects same-UID execution and tests `Process.isIsolated()` where available. A single-use token controls cancellation. A hung service terminates only itself after 16 seconds, with a 15-second client deadline. A busy or unsupported configuration fails closed.

Binder carries a session token and one end of a [socket pair](https://developer.android.com/reference/android/os/ParcelFileDescriptor#createSocketPair()). The worker detaches the descriptor into Rust exactly once. The other socket end stays on a background transport thread. Only trusted Flutter channel calls and completion callbacks cross the platform thread. Replies after cancellation are ignored. The Kotlin app never loads the interpreter in the main process.

The Flutter channel is `dev.nextreader.app/source_worker`. Method `available` returns a boolean. Method `run` accepts `{id,request,origins}` and returns the terminal bytes. Pass a unique operation ID, a UTF-8 `Uint8List` without its length prefix, and the independently approved string list. Method `cancel` accepts `{id}` and returns whether a matching operation was active. The host calls Dart method `fetch` with `{id,serial,url,method,headers,body,remainingMs,maxBytes}`. Return `{status,headers,body}` or null to deny.

The arm64 worker is enabled by default. Disable it explicitly with `-PnextreaderJsHost=false` or `NEXTREADER_JS_HOST=false`. From `app/android`, compile with `./gradlew :app:mergeDebugNativeLibs :app:processDebugMainManifest -PnextreaderJsHost=true`. The Gradle task stages the arm64 library under the generated JNI directory and includes nested wire sources in its incremental inputs. Use Android NDK 29.0.13846066 and Rust target `aarch64-linux-android`. Configure `ANDROID_NDK_29_HOME` for an alternate installation. The Windows task locates the NDK's native libclang. Linux runners need a compatible libclang installation, such as `libclang-dev`, or an explicit `LIBCLANG_PATH`.

From `app` with `NEXTREADER_JS_HOST=true` in the build environment, run the following against a supported, authorized device. The required flag prevents an absent worker from being reported as a successful test.

```sh
flutter test integration_test/source_worker_test.dart --no-pub --dart-define=NEXTREADER_REQUIRE_JS_HOST=true -d DEVICE_ID
```

On a connected Samsung arm64 phone, both synthetic integration cases passed. They verified an unapproved origin, an approved search, cancellation of a pending broker request, a stale callback and a fresh search. The fixture broker returned local data. This is separate from exercising a live site or testing Android 7–9.

### Windows

The Windows CMake build stages the trusted supervisor. To build `engine/js_windows_host` separately on Windows x64, run `cargo build --locked --release`. Its build script compiles the reviewed local worker with a static C runtime and embeds its exact bytes. Package only `target/release/nextreader-js-supervisor.exe` from that crate with the trusted app. Launch it by an absolute, installation-controlled path through direct process APIs. Keep stdin and stdout binary, supply no script arguments, and do not resolve executables through PATH. Cancel by closing or terminating only that operation’s supervisor. Confirm exit and close the pipe ends. Never launch the raw `nextreader-js-worker` harness for third-party sources.

Each operation uses a new zero-capability [AppContainer](https://learn.microsoft.com/en-us/windows/win32/secauthz/implementing-an-appcontainer), a protected read/execute ACL and an explicitly restricted handle list. The launcher supplies only the OS-derived local application data and Windows system directories to Windows during creation. It rejects device paths, alternate streams, reparse points and nonlocal volumes. It checks the staged executable against the compiled bytes and keeps the file pinned while launching.

The detached process starts suspended in a one-process [kill-on-close job](https://learn.microsoft.com/en-us/windows/win32/procthread/job-objects) with a 128 MiB process memory limit and UI restrictions. Before resuming, the supervisor verifies the exact AppContainer SID, zero capabilities, access to its own and restricted-package grants, and denial of the ambient All Application Packages grant. Some Windows builds [return error 87 for the LPAC token query](https://learn.microsoft.com/en-us/answers/questions/6076996/gettokeninformation-tokenislessprivilegedappcontai). On these builds, the explicit LPAC launch flag and all effective ACL checks remain mandatory. Other token-query errors fail closed.

The supervisor independently checks grants, permitted headers, methods, serials, response limits and broker deadlines. Its 15-second deadline runs outside the blocking transport thread. Closing the job ends only that worker. Normal exit removes its dedicated profile and temporary files. After abrupt cancellation the next invocation can recover an expired lease that matches the embedded binary. Unknown content and unmatched versions are left untouched. Only synthetic operations have been verified. The Windows x64 release supervisor measured 2,848,256 bytes in a local build. The Dart launcher supplies a fixed `NEXTREADER_SOURCE_IPC=1` environment marker because the Windows Dart runtime rejects an empty environment block. The supervisor gets no inherited parent environment.

From `engine/js_host` and `engine/js_windows_host` run `cargo test --locked --all-targets`, `cargo test --locked --release --all-targets`, `cargo fmt --all --check` and `cargo clippy --locked --all-targets -- -D warnings`. The Windows tests create and clean up disposable AppContainer profiles. They cover isolation, resource ownership, invalid and stale requests, sibling cancellation, stalled broker timeouts, missing grants and an end-to-end synthetic search.

From `app`, run `flutter test --no-pub test/sources/js_worker` for transport and policy tests. On Windows with a locally built release supervisor, add `--dart-define=NEXTREADER_TEST_WINDOWS_HOST=true` to exercise a real AppContainer round-trip with an in-memory Dart broker. All ten tests passed with that flag. The Windows supervisor also passed twelve independent tests in debug and release configurations. Live network and downloaded-program compatibility remain unverified.

## Reproduction

From `engine/js_runtime`, run `cargo test --locked`, `cargo test --locked --release`, `cargo fmt --check` and `cargo clippy --locked --all-targets -- -D warnings`. Tests include a cancelled loop, deadline interruption, stalled promises, bounded jobs, heap and stack pressure, disallowed module loading, missing consent, spoofed request headers, redirects and aggregate response limits.

Run `cargo run --locked --release --example probe` for a synthetic benchmark with a fresh VM and an in-memory broker. One Windows x64 run measured 833 µs median for a 304-byte script and 41,950 µs for a generated 1,048,890-byte array-heavy script, nine calls each. The release probe was 1,726,976 bytes on Windows and 2,397,640 bytes when linked for Android arm64 API 24. These sizes include the test driver and Rust dependencies. They do not establish APK overhead, phone RAM use or real plugin latency. No Android execution is implied by linking.

Android requires target-specific `bindgen`. On Windows, the verified environment uses Rust 1.98.1, the `aarch64-linux-android` target, Android NDK 29.0.13846066 and its `libclang.dll`. The local NDK 28 installation lacked that DLL. Set the NDK host toolchain, use clang targeting `aarch64-linux-android24` and pass its sysroot and resource directory to bindgen with forward slashes. Then run `cargo build --locked --release --target aarch64-linux-android --example probe`. Verify the resulting ELF with the NDK's `llvm-readelf`.

## Dependencies and notices

The lockfile pins [rquickjs](https://github.com/DelSkayn/rquickjs) and its [QuickJS-NG](https://github.com/quickjs-ng/quickjs) engine, both MIT-licensed. The bundled C sources report QuickJS-NG 0.16.2. The Windows supervisor pins [windows-sys 0.61.2](https://crates.io/crates/windows-sys/0.61.2) under MIT or Apache-2.0. The Rust URL, Serde and serde_json packages offer MIT or Apache-2.0. Include the corresponding notices and review transitive licenses before distribution. The runtime carries no plugin code, icons or third-party book data.
