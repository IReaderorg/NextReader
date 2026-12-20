import 'package:flutter/widgets.dart';

import 'data/cloud_sync_store.dart';
import 'data/sync_config_store.dart';
import 'domain/cloud_sync.dart';
import 'domain/destination.dart';

export '../../platform/backup_schedule.dart';
export 'domain/cloud_sync.dart';
export 'domain/sync_config.dart';

final syncConfigStore = EngineSyncConfigStore();
final CloudSyncStore cloudSyncStore = EngineCloudSyncStore();

class StorageScope extends InheritedWidget {
  const StorageScope({super.key, required this.storage, required super.child});
  final BackupDestination? storage;
  static BackupDestination? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<StorageScope>()?.storage;
  @override
  bool updateShouldNotify(StorageScope oldWidget) =>
      storage != oldWidget.storage;
}
