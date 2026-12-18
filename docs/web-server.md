# Web UI with the local engine server

`nextreader-server` (crate `engine/server`) runs the real Rust engine on your
computer, serves the compiled Flutter web build, and answers JSON RPC calls on
`POST /rpc`. The browser UI then uses the same library database and installed
WASM sources as the native app, which makes screens easy to drive, inspect and
test from a browser.

## Run it

From the repository root:

```powershell
./tool/dev.ps1 serve
```

Then open <http://127.0.0.1:8787>. The task builds `app/build/web`, starts the
server with your normal data directory (`%APPDATA%\dev.nextreader\NextReader` on
Windows) and serves both the UI and the API on one origin.

Options:

| Flag / variable | Effect |
| --- | --- |
| `-Bind 127.0.0.1:9000` | Listen address (also `NEXTREADER_BIND`) |
| `-DataDir <dir>` | Use another data directory (also `NEXTREADER_DATA_DIR`) |
| `-SkipWebBuild` | Reuse the existing `app/build/web` output |
| `NEXTREADER_WEB_ROOT` | Serve a different web build directory |
| `--dart-define=NEXTREADER_SERVER=http://127.0.0.1:8787` | Point a separately served UI (for example `./tool/dev.ps1 web`) at the server |

`./tool/dev.ps1 web` runs `flutter run -d web-server` on port 8080 with hot
restart and talks to a `serve` instance in another terminal. The server sends
CORS headers for that case.

## API

`POST /rpc` accepts `{"method": "<name>", "params": {...}}` and returns
`{"ok": true, "result": ...}` or `{"ok": false, "error": "..."}`. Method names
are the snake_case names of `nextreader_engine::api`; the server injects the
database path and WASM sources directory, and encodes `Vec<u8>` values as
base64. Two extra methods exist for browser uploads: `import_upload`
(`name`, `data`) and `restore_backup_upload` (`name`, `data`, `apply`).
`GET /health` reports the active data directory and web root.

The Flutter web build reaches this API through `app/lib/bridge/http/http_api.dart`.
Its model classes are generated from the FRB bindings with
`python tool/gen_http_models.py`; rerun it after changing Rust wire types.

## Limitations

- Cloudflare/WAF verification needs the native WebView flow in the Windows or
  Android app. In the browser the source stays visible and its listings load,
  but browsing a challenge-protected site reports that verification is only
  available in the native app.
- The server has no authentication and binds to loopback by default. Do not
  expose it on a public interface.
