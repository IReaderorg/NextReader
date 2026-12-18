import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

/// Native app-support locations shared with the Rust engine.
Future<String> libraryDatabasePath() async =>
    path.join((await getApplicationSupportDirectory()).path, 'library.sqlite3');

Future<String> wasmSourcesDirectory() async =>
    path.join((await getApplicationSupportDirectory()).path, 'wasm_sources');
