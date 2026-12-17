import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/repositories/directory.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/presentation/repositories/repositories_page.dart';

import '../fixtures.dart';
import '../registry.dart' show MemoryStore;

class _Store implements RepositoryStore {
  List<RepositoryPin> saved = [];
  @override
  Future<List<RepositoryPin>> load() async => saved;
  @override
  Future<void> save(List<RepositoryPin> next) async => saved = next;
}

void main() {
  const url = 'https://repo.example.org/fixture/index.json';
  final index = Uri.parse(url);
  late SourceRegistry registry;
  late RepositoryDirectory directory;
  late List<String> requests;
  late List<RepositoryPreview> reviews;
  late bool offline;

  Future<void> open(
    WidgetTester tester,
    double width, {
    bool saved = false,
  }) async {
    requests = [];
    reviews = [];
    offline = false;
    registry = SourceRegistry(MemoryStore());
    await registry.install(decodeSources(sourceJson).sources, index);
    directory = RepositoryDirectory(
      _Store(),
      preview: (uri) async {
        requests.add(uri);
        if (offline) throw const SourceFailure('Offline');
        final updated = sourceJson.replaceFirst('"version": 1', '"version": 2');
        return (origin: index, batch: decodeSources('[$updated,$legadoJson]'));
      },
    );
    await directory.load();
    if (saved) await directory.save('Fixture', url);
    await tester.binding.setSurfaceSize(Size(width, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: RepositoriesPage(
          directory: directory,
          registry: registry,
          presets: const {'Fixture': url},
          review: (context, pin, batch) async {
            reviews.add((
              origin: pin,
              batch: batch ?? (sources: [], extensions: [], rejected: 0),
            ));
            return false;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'narrow layout saves a pin, reviews one update and all entries only after refresh',
    (tester) async {
      await open(tester, 320);
      await press(tester, find.byTooltip('Add repository'));
      await press(tester, find.text('Fixture'));
      await press(tester, find.text('Save repository'));
      expect(directory.pins.single.url, index);
      expect(requests, isEmpty);
      await press(tester, find.byTooltip('Refresh Fixture'));
      expect(requests, [url]);
      expect(reviews, isEmpty);
      await press(tester, find.text('Online shelf'));
      expect(reviews.single.origin, index);
      expect(reviews.single.batch.sources.single.version, 2);
      expect(registry.entries.single.source.version, 1);
      await press(tester, find.text('Review all sources'));
      expect(reviews.last.batch.sources, hasLength(2));
      expect(requests, [url]);
      offline = true;
      await press(tester, find.byTooltip('Refresh Fixture'));
      expect(find.text('Offline'), findsOneWidget);
      expect(find.text('Online shelf'), findsNothing);
      expect(directory.pins.single.count, 2);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'desktop supports manual review, editing, disable and confirmed removal without losing sources',
    (tester) async {
      await open(tester, 1240, saved: true);
      await press(tester, find.text('Fixture'));
      await press(tester, find.text('Open repository'));
      expect(reviews.single.origin, index);
      expect(reviews.single.batch.sources, isEmpty);
      await press(tester, find.text('Fixture'));
      await press(tester, find.text('Edit repository'));
      await tester.enterText(find.byType(TextField).first, 'Changed');
      await press(tester, find.text('Save repository'));
      await press(tester, find.text('Changed'));
      await press(tester, find.text('Disable repository'));
      expect(directory.pins.single.enabled, isFalse);
      await press(tester, find.text('Changed'));
      expect(find.text('Open repository'), findsNothing);
      await press(tester, find.text('Remove repository'));
      expect(directory.pins, hasLength(1));
      await press(tester, find.text('Remove'));
      expect(directory.pins, isEmpty);
      expect(requests, isEmpty);
      expect(registry.entries.single.repository, index);
      expect(tester.takeException(), isNull);
    },
  );
}
