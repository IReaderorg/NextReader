import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app_services.dart';
import 'package:nextreader/design/mira.dart';
import 'package:nextreader/features/downloads/domain/downloads.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_mutations.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_queries.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_view.dart';
import 'package:nextreader/features/library/presentation/shelf.dart';
import 'package:nextreader/features/library/presentation/shelf_tile.dart';
import 'package:nextreader/features/security/domain/app_lock.dart';
import 'package:nextreader/features/security/presentation/privacy_gate.dart';
import 'package:nextreader/features/security/security_controller.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import '../security/session_case.dart' show TestVault, TestVerifier;
import '../support/category_rules_fixture.dart';

class BulkLibrary extends PreviewLibrary implements ShelfMutations {
  BulkLibrary({super.empty});

  final changes = <List<int>>[];
  final unfiled = <int>[];
  Completer<void>? categoriesReady;
  Completer<void>? readReady;

  @override
  Future<ShelfFilingReview> reviewShelfFiling(
    List<int> ids, {
    bool unfile = false,
  }) async {
    final snapshot = await super.reviewShelfFiling(ids, unfile: unfile);
    await categoriesReady?.future;
    return snapshot;
  }

  String? restored;
  bool reject = false;
  @override
  Future<String?> markShelfRead(List<int> ids, bool read) async {
    if (reject) throw StateError('internal');
    changes.add([...ids]);
    await readReady?.future;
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
    List<int> removed, {
    required String revision,
  }) async {
    await super.changeShelfCategories(ids, added, removed, revision: revision);
    changes.add([...ids]);
  }

  @override
  Future<void> unfileShelf(List<int> ids, {required String revision}) async {
    await super.unfileShelf(ids, revision: revision);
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
  int revision = 0,
  SecurityController? security,
}) async {
  final preferences = settings ?? ReadingPreferences(null);
  final services = AppServices.create(
    categoryRules: CategoryRulesFixture(library),
  );
  addTearDown(services.dispose);
  if (settings == null) addTearDown(preferences.dispose);
  final shelf = LibraryShelf(
    library: library,
    revision: revision,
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
        builder: security == null
            ? null
            : (_, child) => PrivacyGate(controller: security, child: child!),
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

Future<void> discardDraft(WidgetTester tester, AppStrings labels) async {
  await press(tester, find.text(labels.cancel));
  await press(tester, find.text(labels.bookFlowDiscardDraft));
}

Future<SecurityController> protectedShelf() async {
  final security = SecurityController(
    AppLock(TestVault(), TestVerifier()),
    protect: (_) async => true,
    authenticate: (_) async => false,
    supportsDevice: () async => false,
  );
  addTearDown(security.dispose);
  await security.load();
  await security.session.setSecret(SecretKind.pin, '4567');
  return security;
}

void main() {
  testWidgets(
    'an empty Library welcomes, while an empty search can be closed',
    (tester) async {
      tester.view
        ..physicalSize = const Size(320, 530)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await mount(tester, BulkLibrary(empty: true));
      final s = tester.element(find.byType(LibraryShelf)).l10n;
      MiraPose pose() => tester.widget<Mira>(find.byType(Mira)).pose;
      expect(pose(), MiraPose.waving);
      expect(find.text(s.shelfEmpty), findsOneWidget);
      expect(find.text(s.shelfBrowseSources), findsOneWidget);
      expect(find.text(s.importFile), findsOneWidget);

      await press(tester, find.byTooltip(s.shelfSearch));
      expect(pose(), MiraPose.confused);
      expect(find.text(s.noMatchesFound), findsOneWidget);
      await press(tester, find.text(s.shelfCloseSearch));
      expect(pose(), MiraPose.waving);
      expect(find.byType(TextField), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a late read result refreshes the shelf without offering an old undo',
    (tester) async {
      final library = BulkLibrary()..readReady = Completer<void>();
      final security = await protectedShelf();
      var changed = 0;
      await mount(
        tester,
        library,
        security: security,
        changed: () => changed++,
      );
      await tester.longPress(find.text('An Atlas of Rain'));
      await tester.pumpAndSettle();
      await press(tester, find.byTooltip('Mark as read'));
      expect(library.changes.single, [1]);
      security.lockNow();
      await tester.pumpAndSettle();
      expect(await security.run(() => security.session.unlock('4567')), isTrue);
      await tester.pumpAndSettle();
      library.readReady!.complete();
      await tester.pumpAndSettle();
      expect(changed, 1);
      expect(find.text('Undo'), findsNothing);
    },
  );

  testWidgets('a queued undo tap cannot reach the library during lock', (
    tester,
  ) async {
    final library = BulkLibrary();
    final security = await protectedShelf();
    await mount(tester, library, security: security);
    await tester.longPress(find.text('An Atlas of Rain'));
    await tester.pumpAndSettle();
    await press(tester, find.byTooltip('Mark as read'));
    final undo = tester.widget<SnackBarAction>(find.byType(SnackBarAction));
    security.lockNow();
    undo.onPressed();
    await tester.pumpAndSettle();
    expect(library.restored, isNull);
  });

  testWidgets(
    'a late membership snapshot cannot open an editor after lock and unlock',
    (tester) async {
      final library = BulkLibrary()..categoriesReady = Completer<void>();
      await library.createCollection('Weekend');
      final security = await protectedShelf();
      await mount(tester, library, security: security);
      await tester.longPress(find.text('An Atlas of Rain'));
      await tester.pumpAndSettle();
      await press(tester, find.byTooltip('Change category'));
      security.lockNow();
      await tester.pumpAndSettle();
      expect(security.sealed, isTrue);
      expect(await security.run(() => security.session.unlock('4567')), isTrue);
      await tester.pumpAndSettle();
      library.categoriesReady!.complete();
      await tester.pumpAndSettle();
      final option = find.widgetWithText(CheckboxListTile, 'Weekend');
      expect(option, findsNothing);
      expect(find.byTooltip('Change category'), findsNothing);
      expect(library.changes, isEmpty);
      await tester.longPress(find.text('An Atlas of Rain'));
      await tester.pumpAndSettle();
      await press(tester, find.byTooltip('Change category'));
      await press(tester, option);
      await press(tester, find.text('Apply'));
      expect(library.changes, [
        [1],
      ]);
    },
  );

  testWidgets(
    'a refresh invalidates old membership counts even for the same books',
    (tester) async {
      final library = BulkLibrary()..categoriesReady = Completer<void>();
      final weekend = await library.createCollection('Weekend', bookId: 1);
      await mount(tester, library);
      await tester.longPress(find.text('An Atlas of Rain'));
      await tester.pumpAndSettle();
      await press(tester, find.byTooltip('Change category'));
      await library.assign(weekend, 1, false);
      await mount(tester, library, revision: 1);
      library.categoriesReady!.complete();
      await tester.pumpAndSettle();
      final option = find.widgetWithText(CheckboxListTile, 'Weekend');
      expect(option, findsNothing);
      await press(tester, find.byTooltip('Change category'));
      expect(tester.widget<CheckboxListTile>(option).value, isFalse);
      await press(tester, find.text('Cancel'));
      expect(library.changes, isEmpty);
      expect(await library.members(weekend), isEmpty);
    },
  );

  for (final remove in [false, true]) {
    final action = remove ? 'Remove' : 'Change category';
    testWidgets(
      '$action refuses a membership change without any shelf notification',
      (tester) async {
        final library = BulkLibrary();
        final group = await library.createCollection('Batch', bookId: 1);
        await library.assign(group, 2, true);
        final other = await library.createCollection('Weekend', bookId: 3);
        await mount(tester, library);
        final labels = tester.element(find.byType(LibraryShelf)).l10n;
        await press(tester, find.text('Batch'));
        await tester.longPress(find.text('An Atlas of Rain'));
        await tester.pumpAndSettle();
        await press(tester, find.byTooltip('Select All'));
        await press(tester, find.byTooltip(action));
        if (!remove) {
          await press(tester, find.widgetWithText(CheckboxListTile, 'Weekend'));
        }
        await library.assign(group, 1, false);
        // Unlike the observed-revision test, no widget has learned of this write.
        await press(tester, find.text(remove ? 'Remove' : 'Apply'));
        if (remove) {
          expect(find.text(labels.bookFlowShelfDropped(1)), findsOneWidget);
        } else {
          expect(find.text(labels.bookFlowFilingRefresh), findsOneWidget);
          expect(find.text(labels.apply), findsNothing);
          await press(tester, find.text(labels.refresh));
          expect(find.text(labels.bookFlowFilingReconfirm), findsOneWidget);
          final apply = find.widgetWithText(FilledButton, labels.apply);
          expect(tester.widget<FilledButton>(apply).onPressed, isNull);
          await discardDraft(tester, labels);
        }
        expect(library.unfiled, isEmpty);
        expect(library.changes, isEmpty);
        expect(await library.members(group), {2});
        expect(await library.members(other), {3});
        expect(find.text('An Atlas of Rain'), findsNothing);
      },
    );
    testWidgets(
      '$action approval expires when another client narrows the active category',
      (tester) async {
        final library = BulkLibrary();
        final settings = ReadingPreferences(null);
        addTearDown(settings.dispose);
        final group = await library.createCollection('Batch', bookId: 1);
        await library.assign(group, 2, true);
        final other = await library.createCollection('Weekend', bookId: 3);
        await mount(tester, library, settings: settings);
        final labels = tester.element(find.byType(LibraryShelf)).l10n;
        await press(tester, find.text('Batch'));
        await tester.longPress(find.text('An Atlas of Rain'));
        await tester.pumpAndSettle();
        await press(tester, find.byTooltip('Select All'));
        final option = find.widgetWithText(CheckboxListTile, 'Weekend');
        Future<void> start() async {
          await press(tester, find.byTooltip(action));
          if (!remove) await press(tester, option);
        }

        await start();
        await library.assign(group, 1, false);
        await mount(tester, library, settings: settings, revision: 1);
        final submit = find.text(remove ? 'Remove' : 'Apply');
        await press(tester, submit);
        if (remove) {
          expect(find.text(labels.bookFlowShelfChanged), findsOneWidget);
        } else {
          expect(find.text(labels.bookFlowFilingExpired), findsOneWidget);
          expect(submit, findsNothing);
          await discardDraft(tester, labels);
        }
        expect(library.changes, isEmpty);
        expect(library.unfiled, isEmpty);
        expect(await library.members(group), {2});
        expect(await library.members(other), {3});
        expect(find.text('An Atlas of Rain'), findsNothing);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await start();
        await press(tester, submit);
        if (remove) {
          expect(library.unfiled, [2]);
          expect(await library.members(other), {3});
        } else {
          expect(library.changes, [
            [2],
          ]);
          expect(await library.members(other), {2, 3});
        }
      },
    );
  }

  testWidgets(
    'the first category can still be created and assigned in one flow',
    (tester) async {
      final library = BulkLibrary();
      await mount(tester, library);
      await tester.longPress(find.text('An Atlas of Rain'));
      await tester.pumpAndSettle();
      await press(tester, find.byTooltip('Change category'));
      await tester.enterText(find.byType(TextField), 'Weekend');
      await press(tester, find.byTooltip('Create category'));
      await press(tester, find.text('Weekend'));
      await press(tester, find.widgetWithText(CheckboxListTile, 'Weekend'));
      await press(tester, find.text('Apply'));
      expect(await library.members((await library.collections()).single.id), {
        1,
      });
    },
  );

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
      addTearDown(settings.dispose);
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
    addTearDown(settings.dispose);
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
