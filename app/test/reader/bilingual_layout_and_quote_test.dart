import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/reader/domain/bilingual.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/preferences_sheet.dart';
import 'package:nextreader/features/reader/presentation/reader_page.dart';
import 'package:nextreader/features/statistics/presentation/quotes_page.dart';
import 'package:nextreader/features/translation/data/translation_service.dart';
import 'package:nextreader/features/translation/domain/saved_translation.dart';
import 'package:nextreader/features/translation/translation.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../translation/translation_fixture.dart';

void main() {
  test(
    'fresh translation choices remain independent across a restart',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      await settings.update(autoTranslateNext: true, bilingualMode: true);
      for (final prefs in [settings, ReadingPreferences(store)]) {
        expect(prefs.showTranslatedContent, isFalse);
        expect(prefs.autoTranslateNext, isTrue);
        expect(prefs.bilingualLayout, BilingualLayout.sideBySide);
        expect(prefs.queueNextTranslation, isFalse);
        prefs.dispose();
      }
    },
  );

  test(
    'an existing bilingual reader keeps the old layout and visibility',
    () async {
      SharedPreferences.setMockInitialValues({'bilingualMode': true});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      await settings.update(bilingualMode: false);
      final restored = ReadingPreferences(store);
      expect(restored.bilingualLayout, BilingualLayout.interleaved);
      expect(restored.showTranslatedContent, isTrue);
      expect(restored.queueNextTranslation, isFalse);
      settings.dispose();
      restored.dispose();
    },
  );

  test('column bounds preserve Unicode and a missing side', () {
    const rows = BilingualRows('🌊 Sea', 'Mer.\nBleu.', [
      0,
      6,
      0,
      4,
      0,
      0,
      5,
      10,
    ]);
    expect(rows.length, 2);
    expect(rows[0], (original: '🌊 Sea', translated: 'Mer.'));
    expect(rows[1], (original: '', translated: 'Bleu.'));
  });

  testWidgets(
    'side-by-side reads bounds once and switches back to interleaved',
    (tester) async {
      final previous = testTranslationService;
      addTearDown(() => testTranslationService = previous);
      final service = TranslationFixture()
        ..onColumns = (() async => const [0, 11, 0, 15, 13, 25, 17, 32])
        ..onBilingual = () async => 'Interleaved engine.';
      testTranslationService = service;

      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      await settings.saveReaderOptions(
        const ReaderOptions(mode: ReadingMode.continuous, transitions: false),
      );

      final library = PreviewLibrary(empty: true);
      final book = await library.saveBook('Harbor', 'Ada', [
        (title: 'One', text: 'First line.\n\nSecond line.'),
      ]);
      await savedTranslations.save(
        SavedTranslation(
          bookId: book.id,
          chapterIndex: 0,
          title: '',
          sourceLang: 'en',
          targetLang: 'fr',
          text: 'Premiere ligne.\n\nDeuxieme ligne.',
          updatedAtMs: 1000,
        ),
        original: 'First line.\n\nSecond line.',
      );
      addTearDown(() => savedTranslations.delete(book.id));

      await settings.update(
        bilingualMode: true,
        showTranslatedContent: true,
        bilingualLayout: BilingualLayout.sideBySide,
      );

      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: MaterialApp(
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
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

      expect(
        find.byKey(const Key('reader-bilingual-side-by-side')),
        findsOneWidget,
      );
      expect(find.text('First line.'), findsOneWidget);
      expect(find.text('Premiere ligne.'), findsOneWidget);
      expect(service.bilingualRequests, isEmpty);
      expect(service.columnRequests, hasLength(1));
      await settings.update(size: 24);
      await tester.pumpAndSettle();
      expect(service.columnRequests, hasLength(1));

      // Persistence check
      final reloaded = ReadingPreferences(store);
      expect(reloaded.bilingualLayout, BilingualLayout.sideBySide);

      // Switch back to interleaved
      await settings.update(bilingualLayout: BilingualLayout.interleaved);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('reader-bilingual-side-by-side')),
        findsNothing,
      );
      expect(service.bilingualRequests, hasLength(1));
      expect(find.textContaining('Interleaved engine.'), findsOneWidget);
    },
  );

  testWidgets(
    'PreferencesSheet bilingual layout selector renders cleanly at 320x680 Arabic RTL 2x',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 680);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      await settings.update(bilingualMode: true);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(body: PreferencesSheet(settings: settings)),
        ),
      );
      await tester.pumpAndSettle();

      final strings = tester.element(find.byType(PreferencesSheet)).l10n;
      await tester.tap(find.text(strings.general));
      await tester.pumpAndSettle();

      final layoutFinder = find.byKey(const Key('reader-bilingual-layout'));
      await tester.scrollUntilVisible(
        layoutFinder,
        160,
        scrollable: find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(layoutFinder, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('ReaderTopBar Save quote opens prefilled QuoteEditorSheet', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final store = await SharedPreferences.getInstance();
    final settings = ReadingPreferences(store);
    final library = PreviewLibrary(empty: true);
    final book = await library.saveBook('Starlight', 'Ada Lovelace', [
      (title: 'Chapter 1', text: 'Lanterns glowed along the pier.\nSecond.'),
    ]);

    await tester.pumpWidget(
      ReadingScope(
        preferences: settings,
        child: MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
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

    await tester.tap(find.byTooltip('Reader actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save quote'));
    await tester.pumpAndSettle();

    final editor = find.byType(QuoteEditorSheet);
    expect(editor, findsOneWidget);
    final s = tester.element(editor).l10n;
    expect(
      find.descendant(
        of: editor,
        matching: find.text(
          s.statsQuotePreview('Lanterns glowed along the pier.'),
        ),
      ),
      findsOneWidget,
    );
    await tester.ensureVisible(find.byKey(const Key('edit-quote-text')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('edit-quote-text')));
    await tester.pumpAndSettle();
    final field = tester.widget<TextFormField>(
      find.byKey(const Key('quote-text')),
    );
    expect(field.initialValue, 'Lanterns glowed along the pier.');
    await tester.tap(find.text(s.cancel));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: editor, matching: find.text('Starlight')),
      findsAtLeastNWidgets(1),
    );
    expect(
      find.descendant(of: editor, matching: find.text('Ada Lovelace')),
      findsAtLeastNWidgets(1),
    );
  });
}
