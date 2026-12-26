import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:flutter/semantics.dart' as semantics show CustomSemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/design/navigation.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/downloads/presentation/downloads_page.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_queries.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_view.dart';
import 'package:nextreader/features/library/presentation/activity_page.dart';
import 'package:nextreader/features/library/presentation/book_page.dart';
import 'package:nextreader/features/library/presentation/library_options.dart';
import 'package:nextreader/features/preferences/settings_page.dart';
import 'package:nextreader/features/reader/presentation/reader_page.dart';
import 'package:nextreader/features/security/domain/app_lock.dart';
import 'package:nextreader/features/security/security_controller.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/presentation/browse_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import '../security/session_case.dart' show TestVault, TestVerifier;
import '../sources/fixtures.dart';

final _navigation = find.byType(ReaderNavigation);

Finder _tab(ReaderTab tab) =>
    find.descendant(of: _navigation, matching: find.byKey(ValueKey(tab)));

ReaderTab _selected(WidgetTester tester) =>
    tester.widget<ReaderNavigation>(_navigation).selected;

Future<void> _tap(WidgetTester tester, ReaderTab tab) async {
  await tester.tap(_tab(tab));
  // An ordinary tap selects before the double-tap window closes.
  await tester.pump();
  expect(_selected(tester), tab);
}

Future<void> _twice(WidgetTester tester, ReaderTab tab) async {
  await _tap(tester, tab);
  await tester.pump(const Duration(milliseconds: 60));
  await tester.tap(_tab(tab));
  await tester.pump();
}

Future<void> _back(WidgetTester tester, ReaderTab expected) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
  expect(_selected(tester), expected);
}

void _size(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

class _Queries extends TestCatalog {
  final queries = <String>[];

  @override
  Future<List<RemoteBook>> browse(Source source, String query, int page) async {
    queries.add(query);
    return const [];
  }
}

class _Starting extends PreviewLibrary {
  final shelf = Completer<void>();

  @override
  Future<ShelfSnapshot> queryShelf(
    ShelfView view, {
    String? search,
    int limit = 64,
  }) async {
    await shelf.future;
    return super.queryShelf(view, search: search, limit: limit);
  }
}

class _Unavailable extends PreviewLibrary {
  @override
  Future<List<ChapterActivity>> activity({
    required bool history,
    required int offset,
    int limit = 60,
    ActivityFilter filter = const ActivityFilter.all(),
  }) async {
    if (history && limit == 1) throw StateError('sensitive-fixture');
    return super.activity(
      history: history,
      offset: offset,
      limit: limit,
      filter: filter,
    );
  }
}

class _Delayed extends PreviewLibrary {
  _Delayed() : super(empty: true);

  final gate = Completer<void>();
  int reads = 0;

  @override
  Future<List<ChapterInfo>> contents(int id) async {
    reads++;
    if (reads == 1) await gate.future;
    return super.contents(id);
  }
}

void main() {
  testWidgets('phone filter works before loading and opens once', (
    tester,
  ) async {
    _size(tester, const Size(320, 720));
    final library = _Starting();
    await tester.pumpWidget(NextReader(library: library));
    await tester.pump();
    await _twice(tester, ReaderTab.library);
    library.shelf.complete();
    await tester.pumpAndSettle();
    expect(find.byType(LibraryOptionsSheet), findsOneWidget);
    await _back(tester, ReaderTab.library);
    expect(find.byType(LibraryOptionsSheet), findsNothing);

    await _twice(tester, ReaderTab.updates);
    await tester.pumpAndSettle();
    expect(find.byType(DownloadsPage), findsOneWidget);
    await _back(tester, ReaderTab.updates);
    expect(find.byType(ActivityPage), findsOneWidget);
    await _twice(tester, ReaderTab.library);
    await tester.pumpAndSettle();
    expect(find.byType(LibraryOptionsSheet), findsOneWidget);
    await _back(tester, ReaderTab.library);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a completed download appears when leaving Ctrl+K Downloads', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    SharedPreferences.setMockInitialValues({
      'shelfView.v1': ShelfView(filters: {ShelfRule.downloaded: true}).encode(),
    });
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
    final catalog = TestCatalog();
    final library = PreviewLibrary(empty: true);
    final book = await library.linkSource(testSource.id, catalog.current);
    final linked = (await library.linkedBook(book.id))!;
    final downloads = SourceLibrary(
      library,
      SourceRegistry(Store()),
      catalog,
      QueueProbe(),
    );
    addTearDown(downloads.dispose);
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      NextReader(library: library, downloads: downloads, preferences: prefs),
    );
    await tester.pumpAndSettle();
    expect(find.text(book.title), findsNothing);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Downloads');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Downloads'));
    await tester.pumpAndSettle();
    expect(find.byType(DownloadsPage), findsOneWidget);

    await library.storeLinked(
      book.id,
      linked.revision,
      0,
      catalog.chapters.first.url,
      'Offline content',
    );
    await _back(tester, ReaderTab.library);
    expect(find.text(book.title), findsOneWidget);
  });

  testWidgets('a slow repeat and switching tabs never open a shortcut', (
    tester,
  ) async {
    final library = PreviewLibrary(empty: true);
    final book = await library.importBook();
    await library.position(book.id, 0, .1);
    await tester.pumpWidget(NextReader(library: library));
    await tester.pumpAndSettle();
    await _tap(tester, ReaderTab.updates);
    await tester.pump(const Duration(milliseconds: 600));
    await _tap(tester, ReaderTab.updates);
    await _tap(tester, ReaderTab.more);
    await _tap(tester, ReaderTab.updates);
    await tester.pumpAndSettle();
    expect(find.byType(DownloadsPage), findsNothing);
    expect(find.byType(SettingsPage), findsNothing);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(_selected(tester), ReaderTab.history);
    expect(find.byType(ReaderPage), findsNothing);
  });

  testWidgets('History opens the exact recent chapter and respects clearing', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final library = PreviewLibrary(empty: true);
    await library.importBook();
    final id = (await library.books()).single.id;
    await library.position(id, 1, .4);
    await tester.pumpWidget(NextReader(library: library));
    await tester.pumpAndSettle();
    await _twice(tester, ReaderTab.history);
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage), findsOneWidget);
    expect(find.textContaining('By morning'), findsOneWidget);
    await _back(tester, ReaderTab.history);
    await library.clearHistory();
    await _tap(tester, ReaderTab.library);
    await _twice(tester, ReaderTab.history);
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage), findsNothing);
    expect(find.text('No reading history'), findsOneWidget);
    expect(_selected(tester), ReaderTab.history);
  });

  testWidgets('an unavailable last chapter opens details without a fetch', (
    tester,
  ) async {
    final catalog = TestCatalog();
    final library = PreviewLibrary(empty: true);
    final book = await library.linkSource(testSource.id, catalog.current);
    await library.position(book.id, 1, .2);
    final downloads = SourceLibrary(
      library,
      SourceRegistry(Store()),
      catalog,
      QueueProbe(),
    );
    addTearDown(downloads.dispose);
    await tester.pumpWidget(NextReader(library: library, downloads: downloads));
    await tester.pumpAndSettle();
    await _twice(tester, ReaderTab.history);
    await tester.pumpAndSettle();
    expect(find.byType(BookPage), findsOneWidget);
    expect(find.byType(ReaderPage), findsNothing);
    expect(catalog.calls, isEmpty);
    await _back(tester, ReaderTab.history);
  });

  testWidgets('failed History lookup stays localized and reveals no data', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'languageTag': 'es'});
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      NextReader(library: _Unavailable(), preferences: prefs),
    );
    await tester.pumpAndSettle();
    final message = tester.element(_navigation).l10n.shelfLoadFailed;
    expect(message, isNot('Could not load your library. Try again.'));
    await _twice(tester, ReaderTab.history);
    await tester.pumpAndSettle();
    expect(find.text(message), findsOneWidget);
    expect(find.textContaining('sensitive-fixture'), findsNothing);
    expect(find.byType(ReaderPage), findsNothing);
    expect(_selected(tester), ReaderTab.history);
  });

  testWidgets('a pending History shortcut cannot reopen after locking', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final session = AppLock(TestVault(), TestVerifier());
    final owner = SecurityController(
      session,
      protect: (_) async => true,
      authenticate: (_) async => true,
      supportsDevice: () async => true,
    );
    addTearDown(owner.dispose);
    final library = _Delayed();
    await library.importBook();
    await library.position((await library.books()).single.id, 0, .1);
    await tester.pumpWidget(NextReader(library: library, security: owner));
    await tester.pumpAndSettle();
    const pin = '1234';
    await owner.run(() => session.setSecret(SecretKind.pin, pin));
    await tester.pumpAndSettle();
    await _twice(tester, ReaderTab.history);
    await _twice(tester, ReaderTab.history);
    // Keep the lookup pending. A prolonged delay opens a modal loading view.
    await tester.pump();
    expect(library.reads, 1);
    owner.lockNow();
    await tester.pumpAndSettle();
    expect(_navigation, findsNothing);
    expect(await owner.run(() => session.unlock(pin)), isTrue);
    await tester.pumpAndSettle();
    library.gate.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage, skipOffstage: false), findsNothing);
    expect(_selected(tester), ReaderTab.history);
  });

  testWidgets('a fresh History tap can replace a lookup after resume', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final owner = SecurityController(
      AppLock(TestVault(), TestVerifier()),
      protect: (_) async => true,
      authenticate: (_) async => true,
      supportsDevice: () async => true,
    );
    addTearDown(owner.dispose);
    final library = _Delayed();
    await library.importBook();
    await library.position((await library.books()).single.id, 0, .1);
    await tester.pumpWidget(NextReader(library: library, security: owner));
    await tester.pumpAndSettle();
    await _twice(tester, ReaderTab.history);
    await tester.pump();
    expect(library.reads, 1);
    owner.background();
    await tester.pumpAndSettle();
    owner.resume();
    await tester.pumpAndSettle();
    await _twice(tester, ReaderTab.history);
    await tester.pumpAndSettle();
    expect(library.reads, 2);
    expect(find.byType(ReaderPage), findsOneWidget);
    await _back(tester, ReaderTab.history);
    library.gate.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage, skipOffstage: false), findsNothing);
  });

  testWidgets('leaving History cancels its pending navigation', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final library = _Delayed();
    await library.importBook();
    await library.position((await library.books()).single.id, 0, .1);
    await tester.pumpWidget(NextReader(library: library));
    await tester.pumpAndSettle();
    await _twice(tester, ReaderTab.history);
    await tester.pump();
    expect(library.reads, 1);
    await _tap(tester, ReaderTab.updates);
    await _tap(tester, ReaderTab.history);
    library.gate.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage), findsNothing);
    expect(_selected(tester), ReaderTab.history);
  });

  testWidgets('the RTL rail offers the localized action and preserves E-Ink', (
    tester,
  ) async {
    _size(tester, const Size(1024, 800));
    SharedPreferences.setMockInitialValues({
      'languageTag': 'fa',
      'palette': 'ink',
    });
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      NextReader(library: PreviewLibrary(), preferences: prefs),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<ReaderNavigation>(_navigation).rail, isTrue);
    final context = tester.element(_navigation);
    expect(Directionality.of(context), TextDirection.rtl);
    expect(MediaQuery.disableAnimationsOf(context), isTrue);
    final settings = context.l10n.settings;
    expect(settings, isNot('Settings'));
    final node = find.semantics.byLabel(context.l10n.more).evaluate().single;
    final id = semantics.CustomSemanticsAction.getIdentifier(
      semantics.CustomSemanticsAction(label: settings),
    );
    node.owner!.performAction(node.id, SemanticsAction.customAction, id);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    await _back(tester, ReaderTab.more);
    await _twice(tester, ReaderTab.more);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    await _back(tester, ReaderTab.more);
    expect(tester.takeException(), isNull);
  });

  testWidgets('global search waits for a query with one searchable source', (
    tester,
  ) async {
    final registry = SourceRegistry(Store());
    await registry.install([testSource], null);
    final library = PreviewLibrary(empty: true);
    final catalog = _Queries();
    final downloads = SourceLibrary(library, registry, catalog, QueueProbe());
    addTearDown(downloads.dispose);
    SharedPreferences.setMockInitialValues({'languageTag': 'es'});
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      NextReader(library: library, downloads: downloads, preferences: prefs),
    );
    await tester.pumpAndSettle();
    await _twice(tester, ReaderTab.sources);
    await tester.pumpAndSettle();
    final browse = find.byType(BrowsePage);
    expect(browse, findsOneWidget);
    expect(tester.widget<BrowsePage>(browse).sources.single, same(testSource));
    expect(catalog.queries, isEmpty);
    await tester.enterText(find.byType(TextField), 'Waves');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(catalog.queries, ['Waves']);
    final strings = tester.element(browse).l10n;
    expect(find.text(strings.noResultsFound), findsOneWidget);
    await _back(tester, ReaderTab.sources);
    await registry.enable(testSource.id, false);
    await _twice(tester, ReaderTab.sources);
    await tester.pumpAndSettle();
    expect(browse, findsNothing);
    expect(
      find.text('Instala o activa una fuente que permita buscar.'),
      findsOneWidget,
    );
    expect(catalog.queries, ['Waves']);
    expect(_selected(tester), ReaderTab.sources);
  });
}
