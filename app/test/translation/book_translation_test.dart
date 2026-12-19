import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/translation/data/settings_store.dart';
import 'package:nextreader/features/translation/data/translation_service.dart';
import 'package:nextreader/features/translation/domain/translation_service.dart';

import '../chapters/fixtures.dart';
import 'test_settings_store.dart';
import 'translation_fixture.dart';

class _ReadProbe extends ChapterLibrary {
  final reads = <int>[];

  @override
  Future<Chapter> read(int id, int chapter) async {
    reads.add(chapter);
    return super.read(id, chapter);
  }
}

void main() {
  testWidgets('opening batch approval does not preload selected chapter text', (
    tester,
  ) async {
    final library = _ReadProbe();
    final book = await library.saveBook('Synthetic', 'Author', [
      for (final title in ['One', 'Two', 'Three', 'Four'])
        (title: title, text: 'Private chapter'),
    ]);
    await openBook(tester, library, book);
    await press(tester, find.text('Four'), hold: true);
    await press(tester, find.text('Two'));
    await press(tester, find.byTooltip('Translate'));
    expect(find.text('Queue translation'), findsOneWidget);
    expect(library.reads, isEmpty);
    await press(tester, find.text('Cancel'));
    expect(find.byTooltip('Select All'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'book selection submits sorted local indices only after approval',
    (tester) async {
      final store = testReadingSettings! as TestSettingsStore;
      final previous = store.settings;
      final priorService = testTranslationService;
      addTearDown(() {
        store.settings = previous;
        testTranslationService = priorService;
      });
      final service = TranslationFixture()
        ..current = const TranslationSnapshot(submitted: ['first', 'second']);
      testTranslationService = service;
      store.settings = configuredSettings().settings;
      final library = _ReadProbe();
      final book = await library.saveBook('Synthetic', 'Author', [
        for (final title in ['One', 'Two', 'Three', 'Four'])
          (title: title, text: 'Private chapter'),
      ]);
      await openBook(tester, library, book);
      await press(tester, find.text('Four'), hold: true);
      await press(tester, find.text('Two'));
      await press(tester, find.byTooltip('Translate'));
      expect(service.submissions, isEmpty);
      await press(tester, find.text('Queue 2 chapters'));
      expect(service.submissions.single.chapterIndices, [1, 3]);
      expect(service.submissions.single.text, isNull);
      expect(library.reads, isEmpty);
      expect(find.byTooltip('Select All'), findsNothing);
      expect(find.text('View queue'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
