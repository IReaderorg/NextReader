import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/presentation/browse_page.dart';
import 'package:nextreader/features/sources/presentation/details_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import '../l10n/feature_locale.dart';
import 'fixtures.dart';

class _Ordered extends TestCatalog implements OrderedCatalog {
  final orders = <SourceOrder>[];

  @override
  Future<List<RemoteBook>> browseOrdered(
    Source source,
    SourceOrder order,
    int page,
  ) async {
    if (page != 1) return [];
    orders.add(order);
    return [book];
  }
}

void main() {
  testWidgets(
    'Spanish browse filters keep order changes and source deactivation visible',
    (tester) async {
      final registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      final catalog = _Ordered();
      final linked = SourceLibrary(
        PreviewLibrary(empty: true),
        registry,
        catalog,
        QueueProbe(),
      );
      addTearDown(linked.dispose);
      await tester.pumpWidget(
        DownloadScope(
          downloads: linked,
          child: localizedFeature(
            BrowsePage(
              sources: [testSource],
              onSave: (_, _, _, {existing}) async => fail('Unexpected save'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(BrowsePage)).l10n;
      expect(find.byTooltip(s.sourceReportSettings), findsOneWidget);
      expect(catalog.orders, [SourceOrder.popular]);
      await tapVisible(tester, find.text(s.filter));
      expect(find.text('Filtro de exploración'), findsOneWidget);
      await tapVisible(tester, find.widgetWithText(ListTile, s.latest));
      expect(catalog.orders, [SourceOrder.popular, SourceOrder.latest]);
      await registry.enable(testSource.id, false);
      await tester.pumpAndSettle();
      expect(find.textContaining('La fuente ha cambiado'), findsOneWidget);
      expect(find.text(s.filter), findsNothing);
      expect(catalog.calls, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Spanish source chapter selection and live paging preserve titles and selection boundaries',
    (tester) async {
      final registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      final catalog = TestCatalog()..release.complete();
      final linked = SourceLibrary(
        PreviewLibrary(empty: true),
        registry,
        catalog,
        QueueProbe(),
      );
      addTearDown(linked.dispose);
      final selections = <List<String>>[];
      await tester.pumpWidget(
        DownloadScope(
          downloads: linked,
          child: localizedFeature(
            DetailsPage(
              match: (source: testSource, book: catalog.book),
              onSave: (source, details, chapters, {existing}) async {
                selections.add([for (final chapter in chapters) chapter.title]);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(DetailsPage)).l10n;
      expect(find.text(s.addToLibrary), findsOneWidget);
      expect(find.text('Waves'), findsOneWidget);
      await tapVisible(tester, find.text(s.selectChapters));
      expect(find.text('Descargar 0'), findsOneWidget);
      await tapVisible(tester, find.text('Cancelar selección'));
      expect(selections, isEmpty);
      await tapVisible(tester, find.text(s.selectChapters));
      await tapVisible(tester, find.text('Summer'));
      await tapVisible(tester, find.text('Descargar 1'));
      expect(selections, [
        ['Summer'],
      ]);
      expect(catalog.calls, isEmpty);
      expect(find.textContaining('Gestiona las descargas'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tapVisible(tester, find.text('Spring'));
      expect(find.bySemanticsLabel(RegExp('Capítulo 1 de 2')), findsOneWidget);
      await tapVisible(tester, find.byTooltip(s.nextChapter));
      expect(catalog.calls, ['Spring', 'Summer']);
      expect(find.bySemanticsLabel(RegExp('Capítulo 2 de 2')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
