import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;

import 'engine_io.dart' if (dart.library.js_interop) 'engine_web.dart';
import 'platform_paths.dart';

export 'engine_io.dart' if (dart.library.js_interop) 'engine_web.dart';

// Only the widget-test bootstrap opts in. Integration tests and distributed
// builds always use the real adapters, regardless of environment variables.
bool _testStores = false;
bool get useTestStores => kDebugMode && _testStores;

@visibleForTesting
void enableTestStores() {
  _testStores = true;
}

/// Resolve one engine-backed library, coalescing concurrent first accesses.
final class EngineDatabase {
  factory EngineDatabase([String? path]) => path == null
      ? _default
      : EngineDatabase.withResolver(() async {
          await ensureEngine();
          return path;
        });

  static final _default = EngineDatabase.withResolver(() async {
    // The native directory lookup does not depend on loading the engine.
    // Await both before exposing a usable database path to any caller.
    late String database;
    await Future.wait<void>([
      ensureEngine(),
      libraryDatabasePath().then<void>((path) {
        database = path;
      }),
    ], eagerError: true);
    return database;
  });

  EngineDatabase.withResolver(this._resolve);
  final Future<String> Function() _resolve;
  Future<String>? _pending;

  Future<String> get path async {
    final opening = _pending ??= _resolve();
    try {
      return await opening;
    } catch (_) {
      if (identical(_pending, opening)) _pending = null;
      rethrow;
    }
  }
}
