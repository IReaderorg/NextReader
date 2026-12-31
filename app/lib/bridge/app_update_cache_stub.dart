typedef NativeUpdateCacheStats = ({int fileCount, int totalBytes});

Future<NativeUpdateCacheStats> readAppUpdateCacheStats({
  bool clear = false,
}) async => (fileCount: 0, totalBytes: 0);

Future<int> pruneAppUpdateCache(String installedVersion) async => 0;
