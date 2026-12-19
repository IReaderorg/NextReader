import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app_services.dart';
import 'package:nextreader/features/downloads/domain/downloads.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_mutations.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_view.dart';
import 'package:nextreader/features/library/presentation/shelf.dart';
import 'package:nextreader/features/library/presentation/shelf_tile.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import '../support/category_rules_fixture.dart';

class BulkLibrary extends PreviewLibrary implements ShelfMutations {
  final changes = <List<int>>[];
  final unfiled = <int>[];
  String? restored;
  bool reject = false;
  @override
  Future<String?> markShelfRead(List<int> ids, bool read) async {
    if (reject) throw StateError('internal');
    changes.add([...ids]);
    return 'opaque';
  }

  @override
  Future<bool> restoreShelfRead(String undo) async {
    restored = undo;
    return true;
  }

  @override
  Future<void> changeShelfCategories(
    List<int> ids,
    List<int> added,
    List<int> removed,
  ) async {
    changes.add([...ids]);
    for (final id in ids) {
      for (final category in added) {
        await assign(category, id, true);
      }
      for (final category in removed) {
        await assign(category, id, false);
      }
    }
  }

  @override
  Future<void> unfileShelf(List<int> ids) async {
    unfiled.addAll(ids);
  }
}

Future<void> mount(
  WidgetTester tester,
  BulkLibrary library, {
  QueueProbe? store,
  ReadingPreferences? settings,
  ValueChanged<bool>? selection,
  VoidCallback? changed,
}) async {
  final preferences = settings ?? ReadingPreferences(null);
  final services = AppServices.create(
    categoryRules: CategoryRulesFixture(library),
  );
  addTearDown(services.dispose);
  addTearDown(preferences.dispose);
  final shelf = LibraryShelf(
    library: library,
    settings: preferences,
    open: (_, _) async {},
    onImport: () {},
    onSources: () {},
    onRefresh: () async {},
    onSelectionChanged: selection,
    onChanged: changed,
  );
  final downloads = store == null
      ? null
      : SourceLibrary(library, SourceRegistry(Store()), TestCatalog(), store);
  if (downloads != null) addTearDown(downloads.dispose);
  await tester.pumpWidget(
    AppServicesScope(
      services: services,
      child: MaterialApp(
        home: Scaffold(
          body: downloads == null
              ? shelf
              : DownloadScope(downloads: downloads, child: shelf),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> press(WidgetTester tester, Finder item) async {
  await tester.ensureVisible(item);
  await tester.pumpAndSettle();
  await tester.tap(item);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'shelf download retries a rejected selection and reports queue counts',
    (tester) async {
      final library = BulkLibrary();
      final selected = <bool>[];
      final store = QueueProbe()
        ..onAddBooks = () async =>
            throw const DownloadException(DownloadIssue.busy);
      await mount(tester, library, store: store, selection: selected.add);
      await tester.longPress(find.text('An Atlas of Rain'));
      await tester.pumpAndSettle();
      await press(tester, find.byTooltip('Select All'));
      await press(tester, find.byTooltip('Download unread'));
      expect(
        find.text('Downloads are busy. Try again in a moment.'),
        findsOneWidget,
      );
      expect(selected, [true]);
      expect(find.byTooltip('Download unread').hitTestable(), findsOneWidget);
      store.onAddBooks = () async =>
          (queue: store.response, selected: 7, failed: 1);
      await press(tester, find.byTooltip('Download unread'));
      expect(store.selections, hasLength(2));
      expect(store.selections.first.$2, isTrue);
      expect(store.selections.first.$1.toSet(), {1, 2, 3});
      expect(store.selections.last.$1, store.selections.first.$1);
      expect(store.adds, isEmpty);
      expect(selected, [true, false]);
      expect(
        find.text('Downloads are busy. Try again in a moment.'),
        findsNothing,
      );
      expect(
        find.textContaining('7 chapters queued for download'),
        findsOneWidget,
      );
      expect(find.textContaining('Could not queue 1 book.'), findsOneWidget);
    },
  );

  testWidgets(
    'over-capacity selections never report that no chapters are missing',
    (tester) async {
      final store = QueueProbe();
      store.onAddBooks = () async =>
          (queue: store.response, selected: 0, failed: 1);
      await mount(tester, BulkLibrary(), store: store);
      await tester.longPress(find.text('An Atlas of Rain'));
      await tester.pumpAndSettle();
      await press(tester, find.byTooltip('Download'));
      expect(store.selections.single.$2, isFalse);
      expect(find.textContaining('Could not queue 1 book.'), findsOneWidget);
      expect(
        find.textContaining('No missing chapters to download.'),
        findsNothing,
      );
      expect(store.starts, 0);
    },
  );

  testWidgets(
    'select all, invert and bulk read use only visible IDs and allow undo',
    (tester) async {
      final library = BulkLibrary();
      final selected = <bool>[];
      var changes = 0;
      await mount(
        tester,
        library,
        selection: selected.add,
        changed: () => changes++,
      );
      await tester.longPress(find.text('An Atlas of Rain'));
      await tester.pumpAndSettle();
      expect(selected, [true]);
      await press(tester, find.byTooltip('Invert Selection'));
      expect(
        tester
            .widgetList<ShelfTile>(find.byType(ShelfTile))
            .where((tile) => tile.selected),
        hasLength(2),
      );
      await press(tester, find.byTooltip('Select All'));
      await press(tester, find.byTooltip('Mark as read'));
      expect(
        library.changes.single.toSet(),
        (await library.books()).map((b) => b.id).toSet(),
      );
      expect(selected, [true, false]);
      expect(changes, 1);
      await press(tester, find.text('Undo'));
      expect(library.restored, 'opaque');
      expect(changes, 2);
    },
  );

  testWidgets(
    'category assignment, back and cancellation keep selected books intact',
    (tester) async {
      final library = BulkLibrary();
      final category = await library.createCollection('Weekend');
      await mount(tester, library);
      await tester.longPress(find.text('An Atlas of Rain'));
      await tester.pumpAndSettle();
      await press(tester, find.byTooltip('Change category'));
      await press(tester, find.widgetWithText(CheckboxListTile, 'Weekend'));
      await press(tester, find.text('Apply'));
      expect(await library.members(category), {1});
      await press(tester, find.text('Weekend').first);
      expect(find.text('Wild Orchard'), findsNothing);
      await tester.longPress(find.text('An Atlas of Rain').first);
      await tester.pumpAndSettle();
      await press(tester, find.byTooltip('Select All'));
      await press(tester, find.byTooltip('Remove'));
      await press(tester, find.text('Cancel'));
      expect(library.unfiled, isEmpty);
      await press(tester, find.byTooltip('Remove'));
      await press(tester, find.text('Remove'));
      expect(library.unfiled, [1]);
      expect(await library.books(), hasLength(3));
    },
  );

  testWidgets(
    'swipes persist by category ID and a global search cannot act on hidden books',
    (tester) async {
      final library = BulkLibrary();
      final settings = ReadingPreferences(null);
      final category = await library.createCollection('Shelf two', bookId: 1);
      await mount(tester, library, settings: settings);
      await tester.fling(find.byType(TabBarView), const Offset(-550, 0), 1500);
      await tester.pumpAndSettle();
      expect(ShelfView.decode(settings.shelfView).category, category);
      await press(tester, find.byTooltip('Search library'));
      await tester.enterText(find.byType(TextField), 'Inez');
      await tester.pumpAndSettle();
      await tester.longPress(find.text('Wild Orchard'));
      await tester.pumpAndSettle();
      await press(tester, find.byTooltip('Select All'));
      await press(tester, find.byTooltip('Mark as read'));
      expect(library.changes, [
        [2],
      ]);
      expect(find.text('Wild Orchard'), findsOneWidget);
      expect(find.text('An Atlas of Rain'), findsNothing);
    },
  );

  testWidgets(
    'selection remains retryable after failure without exposing exception details',
    (tester) async {
      final library = BulkLibrary()..reject = true;
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await mount(tester, library);
      await tester.longPress(find.text('An Atlas of Rain'));
      await tester.pumpAndSettle();
      await press(tester, find.byTooltip('Mark as unread'));
      expect(find.byTooltip('Select All'), findsOneWidget);
      expect(find.textContaining('internal'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byTooltip('Select All'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('category and resume preferences affect real shelf contents', (
    tester,
  ) async {
    final library = BulkLibrary();
    final settings = ReadingPreferences(null);
    await library.position(2, 0, .2);
    final category = await library.createCollection('Work', bookId: 1);
    final view = ShelfView()
        .toggleDisplay(ShelfDisplay.tabs)
        .toggleDisplay(ShelfDisplay.hideCategorized)
        .toggleDisplay(ShelfDisplay.resume);
    await settings.update(shelfView: view.encode());
    await mount(tester, library, settings: settings);
    expect(find.byType(TabBar), findsNothing);
    expect(find.text('An Atlas of Rain'), findsNothing);
    expect(find.text('Continue Reading'), findsOneWidget);
    await press(tester, find.byTooltip('Categories').first);
    await press(tester, find.text('Work'));
    expect(find.text('An Atlas of Rain'), findsOneWidget);
    expect(ShelfView.decode(settings.shelfView).category, category);
  });
}
