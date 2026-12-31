import 'dart:io' show Platform;

import 'package:path_provider/path_provider.dart';

import 'api_client_io.dart' as api;
import 'engine.dart' show ensureEngine, useTestStores;

typedef NativeUpdateCacheStats = ({int fileCount, int totalBytes});

Future<NativeUpdateCacheStats> readAppUpdateCacheStats({
  bool clear = false,
}) async {
  if (useTestStores || !(Platform.isAndroid || Platform.isWindows)) {
    return (fileCount: 0, totalBytes: 0);
  }
  await ensureEngine();
  final cache = await getTemporaryDirectory();
  final raw = await api.appUpdateCacheStats(cacheDir: cache.path, clear: clear);
  return (fileCount: raw.fileCount, totalBytes: raw.totalBytes);
}

Future<int> pruneAppUpdateCache(String installedVersion) async {
  if (useTestStores || !(Platform.isAndroid || Platform.isWindows)) {
    return 0;
  }
  try {
    await ensureEngine();
    final cache = await getTemporaryDirectory();
    return await api.appUpdatePruneCache(
      cacheDir: cache.path,
      currentVersion: installedVersion,
    );
  } catch (_) {
    return 0;
  }
}
