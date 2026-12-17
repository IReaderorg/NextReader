import 'package:flutter/widgets.dart';

import 'domain/destination.dart';

class StorageScope extends InheritedWidget {
  const StorageScope({super.key, required this.storage, required super.child});
  final BackupDestination? storage;
  static BackupDestination? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<StorageScope>()?.storage;
  @override
  bool updateShouldNotify(StorageScope oldWidget) =>
      storage != oldWidget.storage;
}
