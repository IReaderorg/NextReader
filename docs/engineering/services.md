# Local service simulations

Use the CLI to exercise provider adapters with disposable examples. These checks cover protocol compatibility, errors and recovery. Live accounts, hosted infrastructure and external websites require separate verification.

```sh
nextreader dev services start --json
nextreader dev services status
nextreader dev services stop
nextreader --profile agent-a dev services start --preset rate-limit --ttl-seconds 120
nextreader --profile agent-b dev services start --preset offline
nextreader --profile agent-a dev services stop
nextreader --profile agent-b dev services stop
```

Choose a separate `--profile` name per agent. A service uses the name as a namespace without opening or creating a library. The default name is `default`. Starting a second service in the same namespace returns `busy` (exit 5). A stopped or missing service reports `running: false`, including on a repeated stop. Use `--dry-run` to validate arguments without creating state or opening sockets.

Start and status return a standard CLI result. Connect to `http://127.0.0.1:<port>` using the assigned port from that result. The following example illustrates the result object. The operating system chooses the actual port.

```json
{"apiVersion":1,"running":true,"host":"127.0.0.1","port":49152,"preset":"success","ttlSeconds":900}
```

The worker exits after 900 seconds by default. `--ttl-seconds` accepts 1 through 3600. The CLI's global `--timeout` applies to the command requesting a start, status or stop. Stop the worker when the test finishes, particularly before replacing the CLI binary on Windows.

## Presets

Pass one name to `start --preset`. Stop and restart to reset state. For repeatable retry and refresh tests, issue requests in order in a dedicated namespace.

| Name | Effect on a valid request |
| --- | --- |
| `success` | Synthetic response matching the requested route |
| `offline` | Connection closes without an HTTP response |
| `slow` | About 350 ms of added latency |
| `timeout` | 20 second stall followed by HTTP 504. Set the client timeout below 20 seconds to test a client timeout. |
| `gateway-timeout` | Immediate HTTP 504. This exercises a gateway failure without waiting for a client deadline. |
| `rate-limit` | HTTP 429 with a one-second retry interval |
| `invalid-json` | A truncated JSON document on JSON routes |
| `invalid-content-type` | HTTP 200 responses carry a plain text media type |
| `expired` | HTTP 401 until a valid synthetic refresh succeeds |
| `auth-rejected` | HTTP 401 including refresh attempts |
| `failure` | HTTP 500 |
| `interrupted` | Transfer ends halfway through the advertised body |
| `partial` | HTTP 206 with a range and half the response body |
| `retryable` | HTTP 503 on the first valid request, then success |
| `conflict` | HTTP 409 |
| `unexpected-fields` | Adds `futureField` to a JSON object or the first object in a result array |

## Synthetic routes

Use only synthetic values and text. Never send real credentials, books or account data to these endpoints. Anonymous translation accepts batches of 1 through 64 strings. Returned translations and audio are fixed samples. Writes acknowledge requests and discard their contents.

| Integration | Request | Sample result |
| --- | --- | --- |
| LibreTranslate | `POST /translate` with `{"q":["one","two"]}` | Two translated strings |
| OpenAI-compatible translation | `POST /v1/chat/completions` with a JSON array encoded in the second message's content | A single choice containing an encoded array |
| DeepL | `POST /v2/translate` with a `text` array | One translation object per string |
| Piper, Coqui, OpenAI-compatible speech | `POST /`, `POST /api/tts`, `POST /v1/audio/speech` | 100 ms of 16 kHz mono PCM in a WAV container |
| Existing compiled `fixture_novel` | GET `/popular`, `/latest`, `/search`, `/book/starlight`, `/book/starlight/chapters`, `/chapter/1` | Synthetic HTML for listing, details and chapter extraction |
| Supabase auth | `POST /auth/v1/token?grant_type=password`, `POST /auth/v1/token?grant_type=refresh_token`, `POST /auth/v1/logout` | Test session or logout acknowledgement |
| Sync | GET or POST `/rest/v1/reading_progress`, `/rest/v1/synced_books`, `/rest/v1/sync_manifest` | Empty data or write acknowledgement |
| Community | GET `/rest/v1/users`, `/rest/v1/community_announcements`, `/rest/v1/book_reviews`. POST `/rest/v1/rpc/get_user_badges` or `/rest/v1/rpc/is_user_admin` | Reader profile, empty collections or a negative admin check |
| Drive | GET `/drive/v3/files` or `/drive/v3/files/first` | One synthetic private backup's metadata |
| MyAnimeList | GET `/v2/users/@me`, `/v2/manga` or `/v2/manga/7` | Synthetic account, search and progress |
| OAuth refresh | `POST /token` with a form body containing `grant_type=refresh_token&refresh_token=synthetic-refresh` | Synthetic session |

Supabase routes require the `apikey` header set to `synthetic-public-key`. Use `reader@example.test` and `fixture-only` for the JSON password grant or `synthetic-refresh` for the `refresh_token` field. Signed reads and writes, Drive and tracking require `Authorization: Bearer synthetic-user-session`. The two public community lists need just the public key. If a translation client requires a key, use `synthetic-public-key`.

## Isolation and verification

- Send HTTP/1.1 with the exact loopback host and assigned port. Use a fixed content length and one request per connection. The server allows 32 headers, 16 KiB of header data, 256 KiB of body data, four concurrent handlers and two seconds to read a request. Cross-origin browser requests, cookies, unknown authorization values and chunked inputs are rejected.
- The worker owns an exclusive lease below the CLI developer home. A short private handshake activates it. Status and stop authenticate against a separate loopback listener even when HTTP requests stall. Normal shutdown removes the active record. A subsequent start can replace a valid abandoned record under the lease. The permanent ownership marker and lease remain for reuse. Keep the developer home private and exclude it from reports.
- A service only responds to local connections. The [developer scenarios](scenarios.md) reuse these handlers on private, ephemeral listeners for synthetic provider requests. Only the optional source scenario and isolated integration tests enable the source host's loopback test policy. The production policy remains unchanged.
- Build the repository's existing WebAssembly fixture before running the focused checks from the repository root.

```sh
cargo build --manifest-path engine/source_examples/fixture_novel/Cargo.toml --target wasm32-unknown-unknown --release --locked
cargo test --manifest-path engine/Cargo.toml --locked -p nextreader_cli --test services --jobs 2
```
