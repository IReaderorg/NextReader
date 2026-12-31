import 'package:flutter/widgets.dart';

import '../../bridge/native_library.dart';
import '../library/domain/library.dart' show Book;
import '../platform/platform_services.dart';
import '../sources/data/engine_source_comparison.dart';
import '../sources/data/wasm_backend_native.dart';
import '../sources/source_services.dart';
import 'data/engine_downloads.dart';
import 'data/preview_downloads.dart';
import 'data/storage_maintenance.dart';
import 'domain/linked_library.dart';
import 'domain/source_library.dart';
import 'domain/storage_cleanup.dart';

export 'domain/source_library.dart' show BookChapterStreamState;

StorageMaintenance? maintenanceFor(LinkedLibrary library) =>
    library is NativeLibrary
    ? EngineStorageMaintenance(library.database, library.importBook, library)
    : null;

SourceLibrary createDownloads(
  LinkedLibrary library, {
  bool Function()? downloadNewChapters,
}) {
  final sources = wasmBackend;
  return SourceLibrary(
    library,
    sourceRegistry,
    catalog,
    library is NativeLibrary
        ? EngineDownloads(
            database: library.database,
            schedule:
                library.database == null &&
                    sources is NativeWasmBackend &&
                    sources.directory == null
                ? platformNotificationBridge.scheduleDownloadQueue
                : null,
            sources: sources is NativeWasmBackend ? sources : null,
          )
        : PreviewDownloads(library),
    downloadNewChapters: downloadNewChapters,
    covers: sourceCovers,
    comparison: sources is NativeWasmBackend
        ? EngineSourceComparison(sources)
        : null,
  );
}

/// Created once for the application, so leaving a source never stops its queue.
class DownloadScope extends InheritedWidget {
  const DownloadScope({
    super.key,
    required this.downloads,
    this.onLibraryCleared,
    this.onOpenBook,
    required super.child,
  });
  final VoidCallback? onLibraryCleared;
  final Future<void> Function(BuildContext, Book)? onOpenBook;
  static VoidCallback? libraryClearedOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<DownloadScope>()?.onLibraryCleared;
  final SourceLibrary downloads;
  static SourceLibrary? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<DownloadScope>()?.downloads;
  static SourceLibrary of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<DownloadScope>()!.downloads;
  @override
  bool updateShouldNotify(DownloadScope oldWidget) =>
      oldWidget.downloads != downloads || oldWidget.onOpenBook != onOpenBook;
}
