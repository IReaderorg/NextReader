import 'package:flutter/widgets.dart';

import 'data/sync_config_store.dart';
import 'domain/destination.dart';
import 'domain/sync_config.dart';

export 'domain/sync_config.dart';

final SyncConfigStore syncConfigStore = SharedPreferencesSyncConfigStore();

class StorageScope extends InheritedWidget {
  const StorageScope({super.key, required this.storage, required super.child});
  final BackupDestination? storage;
  static BackupDestination? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<StorageScope>()?.storage;
  @override
  bool updateShouldNotify(StorageScope oldWidget) =>
      storage != oldWidget.storage;
}
