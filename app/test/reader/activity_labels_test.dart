import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/activity_page.dart';
import 'package:nextreader/features/library/presentation/chapter_actions/chapter_transfers.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';

import '../l10n/feature_locale.dart';

class _History extends PreviewLibrary {
  _History() : super(empty: true);
  bool fail = false;
  final cleared = <int?>[];
  @override
  Future<List<ChapterActivity>> activity({
    required bool history,
    required int offset,
    int limit = 60,
    ActivityFilter filter = const ActivityFilter.all(),
  }) async {
    if (cleared.isNotEmpty) return [];
    return [
      (
        bookId: (await books()).first.id,
        index: 0,
        title: 'Demo',
        time: 0.0,
        available: false,
        wasRead: false,
      ),
    ];
  }

  @override
  Future<void> clearHistory({int? id}) async {
    if (fail) throw StateError('private-history');
    cleared.add(id);
  }
}

void main() {
  testWidgets(
    'Spanish history distinguishes one book from all books and leaves history intact on cancellation or failure',
    (tester) async {
      final library = _History();
      final book = await library.importBook();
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
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(ActivityPage)).l10n;
      expect(find.text('Texto no disponible'), findsOneWidget);
      await tapVisible(tester, find.byTooltip(s.moreOptions));
      await tapVisible(tester, find.text('Borrar historial'));
      expect(find.textContaining('todos los libros'), findsOneWidget);
      await tapVisible(tester, find.text(s.cancel));
      expect(library.cleared, isEmpty);
      library.fail = true;
      await tapVisible(tester, find.byTooltip('Quitar del historial'));
      expect(find.textContaining(book.title), findsWidgets);
      await tapVisible(tester, find.text(s.clear));
      expect(
        find.textContaining('No se pudo actualizar el historial'),
        findsOneWidget,
      );
      expect(find.textContaining('private-history'), findsNothing);
      expect(library.cleared, isEmpty);
      library.fail = false;
      await tapVisible(tester, find.byTooltip('Quitar del historial'));
      await tapVisible(tester, find.text(s.clear));
      expect(library.cleared, [book.id]);
      expect(find.text('Sin historial de lectura'), findsOneWidget);
      expect((await library.books()).single.id, book.id);
    },
  );

  testWidgets(
    'Narrow Arabic removal dialog reports retained progress, bookmarks and the dual count',
    (tester) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      bool? result;
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await confirmRemoval(context, 2);
                },
                child: const Text('Open'),
              ),
            ),
          ),
          language: 'ar',
          scale: 1.75,
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.text('Open')).l10n;
      await tapVisible(tester, find.text('Open'));
      expect(find.textContaining('فصلان'), findsOneWidget);
      expect(find.textContaining('الإشارات المرجعية'), findsOneWidget);
      await tapVisible(tester, find.text(s.cancel));
      expect(result, isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}
