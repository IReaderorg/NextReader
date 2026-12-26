import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/reader/domain/bilingual.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation.dart'
    show ReaderEdition;
import 'package:nextreader/features/reader/presentation/reader_page.dart';
import 'package:nextreader/features/translation/data/translation_service.dart';
import 'package:nextreader/features/translation/domain/saved_translation.dart';
import 'package:nextreader/features/translation/domain/translation_service.dart';
import 'package:nextreader/features/translation/translation.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

import 'translation_fixture.dart';

void main() {
  late TranslationFixture service;

  Future<ReadingPreferences> open(
    WidgetTester tester, {
    bool autoNext = false,
    bool translated = true,
  }) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final library = PreviewLibrary(empty: true);
    final book = await library.saveBook('Voyage', 'Ada', [
      (title: 'One', text: 'Original one.'),
      (title: 'Two', text: 'Original two.'),
    ]);
    for (final (index, text) in ['Premier.', 'Deuxième.'].indexed) {
      await savedTranslations.save(
        SavedTranslation(
          bookId: book.id,
          chapterIndex: index,
          title: '',
          sourceLang: 'en',
          targetLang: 'fr',
          text: text,
          updatedAtMs: 1000,
        ),
        original: (await library.read(book.id, index)).text,
      );
    }
    addTearDown(() => savedTranslations.delete(book.id));
    final settings = ReadingPreferences(null);
    await settings.update(
      autoTranslateNext: autoNext,
      showTranslatedContent: translated,
      bilingualLayout: BilingualLayout.interleaved,
    );
    await settings.saveReaderOptions(
      const ReaderOptions(mode: ReadingMode.continuous, transitions: false),
    );
    await tester.pumpWidget(
      ReadingScope(
        preferences: settings,
        child: MaterialApp(
          home: ReaderPage(
            book: book,
            library: library,
            chapters: await library.contents(book.id),
            start: 0,
            settings: settings,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return settings;
  }

  setUp(() {
    final previous = testTranslationService;
    addTearDown(() => testTranslationService = previous);
    testTranslationService = service = TranslationFixture();
  });

  testWidgets(
    'displaying a saved translation can be changed without a submission',
    (tester) async {
      final settings = await open(tester, translated: false);
      expect(find.textContaining('Original one.'), findsOneWidget);
      await settings.update(showTranslatedContent: true);
      await tester.pumpAndSettle();
      expect(find.textContaining('Premier.'), findsOneWidget);
      await settings.update(showTranslatedContent: false);
      await tester.pumpAndSettle();
      expect(find.textContaining('Original one.'), findsOneWidget);
      expect(service.submissions, isEmpty);
    },
  );

  testWidgets(
    'bilingual text is requested once on enable and reused on rebuild',
    (tester) async {
      service.onBilingual = () async => 'Paired in engine.';
      final settings = await open(tester);
      expect(find.textContaining('Premier.'), findsOneWidget);
      expect(service.bilingualRequests, isEmpty);
      await settings.update(bilingualMode: true);
      await tester.pumpAndSettle();
      expect(find.textContaining('Paired in engine.'), findsOneWidget);
      await settings.update(size: 24);
      await tester.pumpAndSettle();
      expect(service.bilingualRequests, [('Original one.', 'Premier.')]);
      await settings.update(bilingualMode: false);
      await tester.pumpAndSettle();
      expect(find.textContaining('Premier.'), findsOneWidget);
      expect(service.submissions, isEmpty);
    },
  );

  testWidgets('a late bilingual result cannot replace the next chapter', (
    tester,
  ) async {
    final pair = Completer<String>();
    service.onBilingual = () => pair.future;
    final settings = await open(tester);
    await settings.update(bilingualMode: true);
    await tester.pump();
    expect(service.bilingualRequests, hasLength(1));
    await tester.tap(find.byTooltip('Next chapter'));
    await tester.pumpAndSettle();
    pair.complete('Late result');
    await tester.pumpAndSettle();
    expect(find.textContaining('Original two.'), findsOneWidget);
    expect(find.textContaining('Late result'), findsNothing);
    expect(service.submissions, isEmpty);
  });

  testWidgets(
    'opt-in chapter navigation uses cached translations without a provider request',
    (tester) async {
      await open(tester, autoNext: true);
      await tester.tap(find.byTooltip('Next chapter'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Deuxième.'), findsOneWidget);
      expect(service.submissions, isEmpty);
      expect(service.bilingualRequests, isEmpty);
    },
  );

  testWidgets(
    'a saved translation is still available manually with automatic display off',
    (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('Next chapter'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Original two.'), findsOneWidget);
      final labels = tester.element(find.byType(ReaderPage)).l10n;
      await tester.tap(find.byTooltip(labels.readingFlowChooseEdition));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(
          CheckedPopupMenuItem<ReaderEdition>,
          labels.translated,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Deuxième.'), findsOneWidget);
      expect(service.submissions, isEmpty);
    },
  );

  testWidgets('a pairing failure keeps the translation readable', (
    tester,
  ) async {
    service.onBilingual = () async =>
        throw const TranslationFailure(TranslationIssue.tooLarge);
    final settings = await open(tester);
    await settings.update(bilingualMode: true);
    await tester.pumpAndSettle();
    expect(find.textContaining('Premier.'), findsOneWidget);
    expect(service.bilingualRequests, hasLength(1));
    expect(tester.takeException(), isNull);
  });
}
