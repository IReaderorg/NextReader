# Static web transfer checks

The server can serve gzip variants of the Flutter main script, bootstrap, Flutter loader and local CanvasKit JavaScript and WebAssembly. Only the exact public paths in the allowlist qualify. The cache and server feature are optional. The ordinary web files remain authoritative.

## Prepare and measure

From the checkout on Windows, build the release web assets and use an isolated loopback profile. Choose an unused port. Stop the test server after the measurement.

```powershell
$probe = Join-Path (Get-Location) ('.local/transfer-' + [guid]::NewGuid().ToString('N'))
./tool/dev.ps1 serve -Bind 127.0.0.1:8787 -DataDir $probe
```

From another terminal at the same revision, run the following commands while the server is listening.

```powershell
python -B tool/web_transfer.py --port 8787 --require-gzip --json
python -B tool/web_transfer.py --port 8787 --renderer canvaskit --require-gzip --json
```

The version 1 report counts actual response body bytes for two requests per asset, one requesting identity and one allowing gzip. It verifies all decoded bodies against the local bundle. The default sample includes the index, bootstrap, main script, and the asset and font manifests when present. To include one local renderer pair, choose `canvaskit`, `chromium` or `webparagraph`. Select a renderer only when it is present.

The probe uses a fixed IPv4 loopback address, a 30-second overall network deadline and a maximum five-second socket timeout. It sends no credentials, follows no redirects and requests only the fixed assets. A forbidden destination, invalid selection or invalid port exits 2. A missing file, stale build, decoding failure, unexpected framing or timeout exits 1. Without `--require-gzip`, the identity fallback is a valid result. With that flag the main script must arrive as gzip.

These paired samples exclude HTTP headers, connection overhead and later resources. A real browser may use a CDN, a different renderer, existing fonts or cached resources. Measure a separate cold browser navigation before reporting initial transfer or loading time. Never use the paired sample as the observed initial transfer in a release audit.

## Storage and fallback

`python -B tool/dev.py cache ensure` prepares the private variants under `.local/build/web-gzip` while the web build lease is held. A cache hit reuses the existing output hashes. Each variant contains a versioned header with the SHA-256 of both the original and the gzip payload. Publication replaces only the tool's own records atomically. The cache is separate from the Flutter web output and all mobile assets.

The PowerShell `serve` and `app` commands pass the directory to the server. For an independently launched server, opt in with `--web-gzip-dir` pointing to a trusted build cache outside the public web root and profile. Leave the option out to disable compression. The hashes detect stale or damaged pairs. They do not authenticate an untrusted build directory.

The server checks current source and payload hashes for every compressed request. It limits each source to 32 MiB and each gzip variant to 8 MiB. A missing, changed, oversized or inaccessible pair falls back to the original. If the client forbids identity and no accepted encoding is available, the response is HTTP 406. The original MIME type, no-store policy and CORS checks remain in effect. HEAD returns the selected length without a body.

RPCs, health, profile data, downloads, arbitrary files, query aliases, cookies, authorization headers, partial requests, explicit no-transform requests and authenticated LAN sessions bypass compression. The server never compresses response data on demand.

## Example release measurement

The integrated Windows server was exercised through `serve` and the WebView2 `app` server. On the final release web build, Chrome's resource entry for `main.dart.js` reported 1,498,753 encoded and 5,269,267 decoded bytes. The local probe verified each negotiated body by decoding and comparing with the build. Results below include body bytes only. The renderer sets are alternatives. These totals exclude headers, external resources and assets fetched later.

| Live local request set | Identity bytes | Negotiated bytes |
| --- | ---: | ---: |
| Five-file shell | 5,289,742 | 1,510,702 |
| Shell with default CanvasKit | 12,692,225 | 4,518,664 |
| Shell with Chromium CanvasKit | 10,839,551 | 3,653,716 |
| Shell with WebParagraph CanvasKit | 9,119,336 | 2,976,274 |

### Cache preparation on an earlier build

A Windows release build with Flutter 3.50.3 was sampled using Python 3.14.6 and zlib-ng 1.3.1 at gzip level 6. The table uses actual local file sizes and verified gzip bodies. The negotiated column projects a response for clients that accept gzip, before a live HTTP measurement.

| Sample | Original bytes | Projected body bytes | Reduction |
| --- | ---: | ---: | ---: |
| Main script | 5,268,699 | 1,498,703 | 71.55% |
| Five-file shell | 5,289,176 | 1,510,654 | 71.44% |
| Shell and default local CanvasKit | 12,691,659 | 4,518,616 | 64.40% |
| Shell and local Chromium CanvasKit | 10,838,985 | 3,653,668 | 66.29% |
| Shell and local WebParagraph CanvasKit | 9,118,770 | 2,976,226 | 67.36% |

Nine cache records occupied 8,127,290 bytes. Five runs on isolated copies of the same bundle took a median 418.2 ms to prepare a new cache and 12.5 ms to check existing variants. Timing included gzip preparation, verification and file publication where applicable. It excluded Flutter compilation, the existing web fingerprint check and the independent decompression cross-check. Repeat on the same release revision when comparing alternatives.
