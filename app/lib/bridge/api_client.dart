// Platform API surface: native platforms call the Rust engine through
// flutter_rust_bridge (FFI); the web build calls nextreader-server over JSON RPC.
export 'api_client_io.dart' if (dart.library.js_interop) 'http/http_api.dart';
