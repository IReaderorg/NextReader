import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

// Plugin restoration and the first shelf read share one native lookup.
Future<String>? _support;

Future<String> _supportPath() async {
  final opening = _support ??= getApplicationSupportDirectory().then(
    (directory) => directory.path,
  );
  try {
    return await opening;
  } catch (_) {
    if (identical(_support, opening)) _support = null;
    rethrow;
  }
}

Future<String> libraryDatabasePath() async =>
    path.join(await _supportPath(), 'library.sqlite3');

Future<String> wasmSourcesDirectory() async =>
    path.join(await _supportPath(), 'wasm_sources');
