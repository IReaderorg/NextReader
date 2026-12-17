import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/downloads/data/queue_preferences.dart';
import 'package:nextreader/features/downloads/domain/source_covers.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/library/presentation/book_cover.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/presentation/browse_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:flutter/foundation.dart' show Uint8List;

import 'orders_test.dart' show OrderedShelf, edition;
import 'registry.dart' show MemoryStore;

class _Pictures extends PreviewLibrary implements CoverRenderer {
  @override
  Future<Uint8List> thumbnail(Uint8List bytes) async => bytes;
}

void main() {
  testWidgets(
    'the same cover renderer shows a valid catalog image and falls back when the next one is unavailable',
    (tester) async {
      final registry = SourceRegistry(MemoryStore());
      final source = edition();
      await registry.install([source], null);
      int calls = 0;
      final covers = SourceCovers((s, image) async {
        calls++;
        return base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
        );
      });
      covers.remember(
        source,
        source.base.resolve('popular/1'),
        source.base.resolve('cover.png'),
      );
      final service = SourceLibrary(
        _Pictures(),
        registry,
        OrderedShelf(),
        QueuePreferences(null),
        covers: covers,
      );
      addTearDown(service.dispose);
      await tester.pumpWidget(
        DownloadScope(
          downloads: service,
          child: MaterialApp(
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            home: BrowsePage(sources: [source], onSave: (_, _, _) async {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.byType(Image), findsOneWidget);
      expect(find.byType(MissingBookCover), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
