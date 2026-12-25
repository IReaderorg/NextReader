import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/library/domain/similar_titles.dart';
import 'package:nextreader/features/library/presentation/similar_titles.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/settings.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import '../sources/fixtures.dart';
import 'fixtures.dart';

class _RegistryStore extends Store {
  @override
  Future<List<InstalledSource>> load() async => [
    InstalledSource(testSource, null, true),
  ];
}

class _Search extends TestCatalog {
  final queries = <(String, String, int)>[];
  final answer = Completer<List<RemoteBook>>();

  @override
  Future<List<RemoteBook>> browse(Source source, String query, int page) {
    queries.add((source.id, query, page));
    return answer.future;
  }
}

class _Library extends ChapterLibrary
    implements SimilarCatalog, SimilarTitleRepository {
  @override
  Future<List<int>> similarTitleIds({
    required int? bookId,
    required String title,
    required String? sourceId,
    required List<String> genres,
    required List<String> visibleSources,
    required SimilarOptions options,
  }) async => [];

  @override
  Future<SimilarPlan> planSimilar({
    required String title,
    required String? sourceId,
    required List<String> visibleSources,
    required SimilarOptions options,
  }) async => SimilarPlan(terms: [title, 'Tide'], sourceIds: visibleSources);

  @override
  Future<List<int>> rankSimilar({
    required String title,
    required String? sourceId,
    required String? originalUrl,
    required List<String> sourceIds,
    required SimilarOptions options,
    required List<({String sourceId, String url, String title})> matches,
  }) async => [0];
}

Future<SourceLibrary> _show(WidgetTester tester, _Search catalog) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final service = SourceLibrary(
    _Library(),
    SourceRegistry(_RegistryStore()),
    catalog,
    QueueProbe(),
  );
  addTearDown(service.dispose);
  final settings = ReadingPreferences(null)
    ..similarTitles = const SimilarOptions(enabled: true);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SimilarTitles(
          service: service,
          settings: settings,
          bookId: null,
          title: 'Rising Tide',
          sourceId: testSource.id,
          genres: null,
          explore: true,
          onSave: service.save,
          onReturn: () {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Search sources for similar titles'));
  await tester.pumpAndSettle();
  expect(find.textContaining(testSource.base.origin), findsOneWidget);
  expect(catalog.queries, isEmpty);
  return service;
}

void main() {
  const search = Key('similar-source-confirm');
  testWidgets('only the approved term is searched once, on the first page', (
    tester,
  ) async {
    final catalog = _Search();
    await _show(tester, catalog);
    await tester.tap(find.text('Tide'));
    await tester.pump();
    expect(catalog.queries, isEmpty);
    catalog.answer.complete([catalog.book]);
    await tester.tap(find.byKey(search));
    await tester.pumpAndSettle();
    expect(catalog.queries, [(testSource.id, 'Tide', 1)]);
    expect(find.text(catalog.book.title), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text(catalog.book.title), findsNothing);
  });

  testWidgets('registry changes revoke an in-flight source search', (
    tester,
  ) async {
    final catalog = _Search();
    final service = await _show(tester, catalog);
    await tester.tap(find.byKey(search));
    await tester.pump();
    expect(catalog.queries, [(testSource.id, 'Rising Tide', 1)]);
    await service.registry.reload();
    await tester.pump();
    catalog.answer.complete([catalog.book]);
    await tester.pumpAndSettle();
    expect(find.text(catalog.book.title), findsNothing);
    expect(find.byKey(search), findsNothing);
    expect(catalog.queries, hasLength(1));
  });
}
