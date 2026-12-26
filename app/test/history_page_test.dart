import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/activity_page.dart';
import 'package:nextreader/features/library/presentation/book_cover.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'l10n/feature_locale.dart';

class _SeededHistory extends PreviewLibrary {
  _SeededHistory(this.entries) : super(empty: true);
  final List<ChapterActivity> entries;
  final calls = <ActivityFilter>[];
  final bookRequests = <List<int>>[];

  @override
  Future<List<Book>> shelfPage(List<int> ids) {
    bookRequests.add(List.of(ids));
    return super.shelfPage(ids);
  }

  final removedChapters = <(int, int)>[];
  final clearedBooks = <int?>[];
  bool failRemove = false;
  final pending = <String, Completer<List<ChapterActivity>>>{};

  @override
  Future<List<ChapterActivity>> activity({
    required bool history,
    required int offset,
    int limit = 60,
    ActivityFilter filter = const ActivityFilter.all(),
  }) async {
    calls.add(filter);
    final key = filter.search ?? '';
    if (pending.containsKey(key)) return pending[key]!.future;
    final needle = filter.search?.trim().toLowerCase();
    final hasNeedle = needle != null && needle.isNotEmpty;
    final bookMap = {for (final b in await books()) b.id: b};
    final out = <ChapterActivity>[];
    final seen = <int>{};
    for (final e in entries) {
      if (filter.since != null && e.time < filter.since!) continue;
      if (filter.until != null && e.time >= filter.until!) continue;
      if (hasNeedle) {
        final title = (bookMap[e.bookId]?.title ?? '').toLowerCase();
        if (!title.contains(needle) &&
            !e.title.toLowerCase().contains(needle)) {
          continue;
        }
      }
      if (filter.groupByNovel && !seen.add(e.bookId)) continue;
      out.add(e);
    }
    return out.skip(offset).take(limit).toList();
  }

  @override
  Future<void> removeHistoryEntry(int id, int index) async {
    if (failRemove) throw StateError('secret-remove-error');
    removedChapters.add((id, index));
    entries.removeWhere((e) => e.bookId == id && e.index == index);
  }

  @override
  Future<void> clearHistory({int? id}) async {
    if (failRemove) throw StateError('secret-clear-error');
    clearedBooks.add(id);
    entries.removeWhere((e) => id == null || e.bookId == id);
  }
}

void main() {
  double secs(DateTime dt) => dt.millisecondsSinceEpoch / 1000;

  testWidgets(
    'History groups by date buckets, opens chapter via Resume and details via cover tap',
    (tester) async {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day, 10);
      final yesterday = DateTime(now.year, now.month, now.day - 1, 14);
      final week = DateTime(now.year, now.month, now.day - 4, 12);
      final earlier = DateTime(now.year, now.month, now.day - 20, 9);

      final library = _SeededHistory([]);
      final a = await library.saveBook('Alpha', 'Author', [
        (title: 'A Ch 1', text: 'text'),
        (title: 'A Ch 2', text: 'text'),
      ]);
      final b = await library.saveBook('Beta', 'Author', [
        (title: 'B Ch 1', text: 'text'),
        (title: 'B Ch 2', text: 'text'),
      ]);
      library.entries.addAll([
        (
          bookId: a.id,
          index: 1,
          title: 'A Ch 2',
          time: secs(today),
          available: true,
          wasRead: false,
        ),
        (
          bookId: a.id,
          index: 0,
          title: 'A Ch 1',
          time: secs(yesterday),
          available: false,
          wasRead: true,
        ),
        (
          bookId: b.id,
          index: 1,
          title: 'B Ch 2',
          time: secs(week),
          available: true,
          wasRead: false,
        ),
        (
          bookId: b.id,
          index: 0,
          title: 'B Ch 1',
          time: secs(earlier),
          available: true,
          wasRead: true,
        ),
      ]);
      final opened = <(int, int?)>[];
      await tester.pumpWidget(
        MaterialApp(
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: Scaffold(
            body: ActivityPage(
              history: true,
              library: library,
              open: (book, chapter) async => opened.add((book.id, chapter)),
              onChanged: () {},
              onRefresh: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(library.bookRequests, [
        [a.id, b.id],
      ]);
      expect(find.text('Today'), findsOneWidget);
      expect(find.text('Yesterday'), findsOneWidget);
      expect(find.text('Weekly'), findsOneWidget);
      expect(find.text('Earlier'), findsOneWidget);
      expect(find.text('Text unavailable'), findsOneWidget);

      await tester.tap(find.byTooltip('Resume').first);
      expect(opened.last, (a.id, 1));

      final unavailable = find.ancestor(
        of: find.text('Text unavailable'),
        matching: find.bySubtype<Card>(),
      );
      expect(unavailable, findsOneWidget);
      expect(
        find.descendant(of: unavailable, matching: find.byTooltip('Resume')),
        findsNothing,
      );
      final details = find.descendant(
        of: unavailable,
        matching: find.byWidgetPredicate(
          (widget) => widget is IconButton && widget.tooltip == 'View details',
        ),
      );
      expect(details, findsOneWidget);
      await tester.tap(details);
      expect(opened.last, (a.id, null));

      await tester.tap(find.byType(BookCover).first);
      expect(opened.last, (a.id, null));
      expect(opened, [(a.id, 1), (a.id, null), (a.id, null)]);
    },
  );

  testWidgets(
    'History search filters entries, ignores stale replies, and resets empty state',
    (tester) async {
      final now = DateTime.now();
      final library = _SeededHistory([]);
      final a = await library.saveBook('Starlight', 'Author', [
        (title: 'Moonlit Gate', text: 't'),
      ]);
      final b = await library.saveBook('Harbor', 'Author', [
        (title: 'Pier Nine', text: 't'),
      ]);
      library.entries.addAll([
        (
          bookId: a.id,
          index: 0,
          title: 'Moonlit Gate',
          time: secs(now),
          available: true,
          wasRead: false,
        ),
        (
          bookId: b.id,
          index: 0,
          title: 'Pier Nine',
          time: secs(now.subtract(const Duration(minutes: 5))),
          available: true,
          wasRead: false,
        ),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: Scaffold(
            body: ActivityPage(
              history: true,
              library: library,
              books: [a, b],
              open: (_, _) async {},
              onChanged: () {},
              onRefresh: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Search'));
      await tester.pumpAndSettle();

      // Queue a stale search that resolves after a newer search.
      final stale = Completer<List<ChapterActivity>>();
      library.pending['stale'] = stale;
      await tester.enterText(find.byType(TextField), 'stale');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.enterText(find.byType(TextField), 'moonlit');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('Starlight'), findsOneWidget);
      expect(find.text('Harbor'), findsNothing);

      stale.complete(library.entries);
      await tester.pumpAndSettle();
      expect(find.text('Starlight'), findsOneWidget);
      expect(find.text('Harbor'), findsNothing);

      // No matches offers Clear Filters reset.
      await tester.enterText(find.byType(TextField), 'zzzz-none');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('No matching history'), findsOneWidget);
      await tester.tap(find.text('Clear Filters'));
      await tester.pumpAndSettle();
      expect(find.text('Starlight'), findsOneWidget);
      expect(find.text('Harbor'), findsOneWidget);
    },
  );

  testWidgets(
    'History date filter, persisted Group by novel, single chapter removal and overflow Clear history work',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final store = await SharedPreferences.getInstance();
      final prefs = ReadingPreferences(store);
      final now = DateTime.now();
      final library = _SeededHistory([]);
      final a = await library.saveBook('Alpha', 'Author', [
        (title: 'A1', text: 't'),
        (title: 'A2', text: 't'),
      ]);
      final b = await library.saveBook('Beta', 'Author', [
        (title: 'B1', text: 't'),
      ]);
      library.entries.addAll([
        (
          bookId: a.id,
          index: 1,
          title: 'A2',
          time: secs(now),
          available: true,
          wasRead: false,
        ),
        (
          bookId: a.id,
          index: 0,
          title: 'A1',
          time: secs(now.subtract(const Duration(minutes: 2))),
          available: true,
          wasRead: false,
        ),
        (
          bookId: b.id,
          index: 0,
          title: 'B1',
          time: secs(now.subtract(const Duration(days: 10))),
          available: true,
          wasRead: false,
        ),
      ]);
      await tester.pumpWidget(
        ReadingScope(
          preferences: prefs,
          child: MaterialApp(
            supportedLocales: AppStrings.supportedLocales,
            localizationsDelegates: AppStrings.delegates,
            home: Scaffold(
              body: ActivityPage(
                history: true,
                library: library,
                books: [a, b],
                open: (_, _) async {},
                onChanged: () {},
                onRefresh: () async {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Date filter: Today hides 10-day-old Beta.
      await tester.tap(find.byTooltip('Filter'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Today').last);
      await tester.pumpAndSettle();
      expect(find.text('Alpha'), findsNWidgets(2));
      expect(find.text('Beta'), findsNothing);

      await tester.tap(find.byTooltip('Filter'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('All time').last);
      await tester.pumpAndSettle();
      expect(find.text('Beta'), findsOneWidget);

      // Remove a single chapter (A2) while keeping A1.
      library.failRemove = true;
      await tester.tap(find.byTooltip('Remove from history').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove chapter'));
      await tester.pumpAndSettle();
      expect(find.text('Could not update history.'), findsOneWidget);
      expect(find.textContaining('secret-remove-error'), findsNothing);
      expect(library.removedChapters, isEmpty);

      library.failRemove = false;
      await tester.tap(find.byTooltip('Remove from history').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove chapter'));
      await tester.pumpAndSettle();
      expect(library.removedChapters, [(a.id, 1)]);
      expect(find.text('A2'), findsNothing);
      expect(find.text('A1'), findsOneWidget);

      // Toggle Group by novel and verify persistence.
      library.entries.insert(0, (
        bookId: a.id,
        index: 1,
        title: 'A2',
        time: secs(now),
        available: true,
        wasRead: false,
      ));
      await tester.tap(find.byTooltip('More Options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Group by novel'));
      await tester.pumpAndSettle();
      expect(prefs.groupHistoryByNovel, isTrue);
      expect(store.getBool('groupHistoryByNovel.v1'), isTrue);
      expect(find.text('A2'), findsOneWidget);
      expect(find.text('A1'), findsNothing);

      // Overflow Clear history clears all entries.
      await tester.tap(find.byTooltip('More Options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear history'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('clear'));
      await tester.pumpAndSettle();
      expect(library.clearedBooks, [null]);
      expect(find.text('No reading history'), findsOneWidget);
    },
  );

  testWidgets(
    'Narrow Arabic RTL History at 2x text scale renders cleanly without overflow',
    (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final now = DateTime.now();
      final library = _SeededHistory([]);
      final book = await library.saveBook(
        'رواية طويلة جداً لاختبار العرض',
        'كاتب',
        [(title: 'الفصل الأول من الرحلة', text: 'نص')],
      );
      library.entries.add((
        bookId: book.id,
        index: 0,
        title: 'الفصل الأول من الرحلة',
        time: secs(now),
        available: true,
        wasRead: false,
      ));
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(
            body: ActivityPage(
              history: true,
              library: library,
              books: [book],
              open: (_, _) async {},
              onChanged: () {},
              onRefresh: () async {},
            ),
          ),
          language: 'ar',
          scale: 2,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(book.title), findsOneWidget);
      final s = tester.element(find.byType(ActivityPage)).l10n;
      await tapVisible(tester, find.byTooltip(s.activityRemove));
      await tester.pumpAndSettle();
      expect(find.text(s.activityRemoveChapter), findsOneWidget);
      await tapVisible(tester, find.text(s.cancel));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
