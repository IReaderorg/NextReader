import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/reader/presentation/paged_chapter.dart';
import 'package:nextreader/features/reader/presentation/reader_chapter.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../l10n/feature_locale.dart';

void main() {
  testWidgets(
    'Chapter title is a heading and the position identifies a chapter',
    (tester) async {
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(
            body: ReaderChapter(
              title: 'El faro',
              index: 1,
              count: 8,
              active: true,
              settings: settings,
              onAction: (_) {},
              child: const Text('Mar'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.semantics.byLabel('El faro').evaluate().single,
        isSemantics(isHeader: true),
      );
      expect(
        find.semantics.byLabel('Capítulo 2 de 8').evaluate(),
        hasLength(1),
      );
      expect(find.text('2 / 8'), findsOneWidget);
      expect(find.byKey(const Key('reader-position')), findsOneWidget);
    },
  );

  testWidgets(
    'RTL page counter updates without changing the chapter heading or index',
    (tester) async {
      final settings = ReadingPreferences(null);
      final pages = ValueNotifier<PageProgress?>(null);
      addTearDown(settings.dispose);
      addTearDown(pages.dispose);
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(
            body: ReaderChapter(
              title: 'نور',
              index: 2,
              count: 9,
              active: true,
              settings: settings,
              pages: pages,
              onAction: (_) {},
              child: const SizedBox.expand(),
            ),
          ),
          language: 'fa',
          scale: 1.5,
        ),
      );
      await tester.pumpAndSettle();
      final strings = tester.element(find.byType(ReaderChapter)).l10n;
      final chapter = strings.chapterPosition(3, 9);
      expect(find.semantics.byLabel(chapter).evaluate(), hasLength(1));
      for (final n in [0, 3]) {
        pages.value = (page: n, count: 6, fraction: n / 5);
        await tester.pump();
        final reading = strings.setupPosition(n + 1, 6);
        expect(reading, contains('صفحه'));
        expect(find.semantics.byLabel(reading).evaluate(), hasLength(1));
        expect(find.semantics.byLabel(chapter).evaluate(), isEmpty);
        expect(find.text(strings.chapterRatio(n + 1, 6)), findsOneWidget);
        expect(
          find.semantics.byLabel('نور').evaluate().single,
          isSemantics(isHeader: true),
        );
        expect(find.byKey(const Key('reader-position')), findsOneWidget);
      }
    },
  );
}
