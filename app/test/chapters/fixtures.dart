import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/book_page.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;

class ChapterLibrary extends PreviewLibrary {
  ChapterLibrary() : super(empty: true);
  final edits = <({List<int> indices, bool? read, bool? bookmarked})>[];
  bool fail = false;
  @override
  Future<int> changeChapters(
    int bookId,
    List<int> indices, {
    bool? read,
    bool? bookmarked,
  }) async {
    edits.add((indices: indices, read: read, bookmarked: bookmarked));
    if (fail) throw StateError('Disk full');
    return super.changeChapters(
      bookId,
      indices,
      read: read,
      bookmarked: bookmarked,
    );
  }
}

Future<void> openBook(
  WidgetTester tester,
  ChapterLibrary library,
  Book book, {
  SourceLibrary? service,
  ReadingPreferences? settings,
  Size size = const Size(480, 1100),
  double scale = 1,
  EdgeInsets viewInsets = EdgeInsets.zero,
  bool rtl = false,
  Locale? locale,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final downloads =
      service ??
      SourceLibrary(
        library,
        SourceRegistry(Store()),
        TestCatalog(),
        QueueProbe(),
      );
  addTearDown(downloads.dispose);
  final reading = settings ?? ReadingPreferences(null);
  await tester.pumpWidget(
    DownloadScope(
      downloads: downloads,
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: locale == null ? null : AppStrings.delegates,
        supportedLocales: locale == null
            ? const [Locale('en')]
            : AppStrings.supportedLocales,
        theme: ThemeData.dark(),
        home: MediaQuery(
          data: MediaQueryData(
            size: size,
            viewInsets: viewInsets,
            textScaler: TextScaler.linear(scale),
          ),
          child: Directionality(
            textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
            child: BookPage(book: book, library: library, settings: reading),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> press(
  WidgetTester tester,
  Finder control, {
  bool hold = false,
}) async {
  await tester.ensureVisible(control);
  await tester.pumpAndSettle();
  if (hold) {
    await tester.longPress(control);
  } else {
    await tester.tap(control);
  }
  await tester.pumpAndSettle();
}
