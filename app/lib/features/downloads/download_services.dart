import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../sources/source_services.dart';
import 'data/queue_preferences.dart';
import 'domain/linked_library.dart';
import 'domain/source_library.dart';

SourceLibrary createDownloads(
  LinkedLibrary library,
  SharedPreferences? preferences,
) => SourceLibrary(
  library,
  sourceRegistry,
  catalog,
  QueuePreferences(kIsWeb ? null : preferences),
  covers: sourceCovers,
);

/// Created once for the application, so leaving a source never stops its queue.
class DownloadScope extends InheritedWidget {
  const DownloadScope({
    super.key,
    required this.downloads,
    required super.child,
  });
  final SourceLibrary downloads;
  static SourceLibrary of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<DownloadScope>()!.downloads;
  @override
  bool updateShouldNotify(DownloadScope oldWidget) =>
      oldWidget.downloads != downloads;
}
