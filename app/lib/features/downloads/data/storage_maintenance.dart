import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../domain/storage_cleanup.dart';

final class EngineStorageMaintenance implements StorageMaintenance {
  EngineStorageMaintenance(String? database) : _database = EngineDatabase(database);

  final EngineDatabase _database;

  @override
  Future<int> coverCacheSize({required bool clear}) async =>
      api.coverCacheSize(db: await _database.path, clear: clear);

  @override
  Future<void> reindex({required bool categories, required bool approved}) async =>
      api.storageReindex(
        db: await _database.path, categories: categories, approved: approved,
      );
}
