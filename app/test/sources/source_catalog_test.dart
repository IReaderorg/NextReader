import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/presentation/details_page.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import 'fixtures.dart';

class _Catalog extends TestCatalog {
  final requests = <Uri>[];

  @override
  Future<BookDetails> details(Source source, RemoteBook book) async {
    requests.add(book.url);
    if (requests.length == 1) {
      throw const SourceFailure(
        SourceIssue.catalogLimit,
        operation: SourceOperation.catalog,
      );
    }
    return current;
  }
}

void main() {
  testWidgets(
    'a truncated list cannot be saved and can be retried in Spanish',
    (tester) async {
      final catalog = _Catalog();
      final registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      final service = SourceLibrary(
        PreviewLibrary(empty: true),
        registry,
        catalog,
        QueueProbe(),
      );
      addTearDown(service.dispose);
      await tester.pumpWidget(
        DownloadScope(
          downloads: service,
          child: MaterialApp(
            locale: const Locale('es'),
            supportedLocales: AppStrings.supportedLocales,
            localizationsDelegates: AppStrings.delegates,
            home: DetailsPage(
              match: (source: testSource, book: catalog.book),
              onSave: (_, _, _, {existing}) async => fail('unexpected save'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final labels = tester.element(find.byType(DetailsPage)).l10n;
      expect(
        find.textContaining('No se guardó ningún capítulo.'),
        findsOneWidget,
      );
      expect(find.textContaining('catalog.limit'), findsNothing);
      expect(find.byIcon(Icons.library_add_outlined), findsNothing);
      expect(find.text(labels.addToLibrary), findsNothing);
      expect(labels.tryAgain, isNot('Try again'));
      await tester.tap(find.text(labels.tryAgain));
      await tester.pumpAndSettle();
      expect(catalog.requests, [catalog.book.url, catalog.book.url]);
      expect(find.byIcon(Icons.library_add_outlined), findsOneWidget);
      expect(find.text(labels.addToLibrary), findsOneWidget);
      expect(find.byTooltip(labels.bookFavorite), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
