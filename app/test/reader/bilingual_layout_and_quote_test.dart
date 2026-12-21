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
  test('pairBilingualParagraphs skips blanks and handles uneven counts', () {
    final equal = pairBilingualParagraphs(
      'First.\n\nSecond.\r\n',
      'Premier.\nDeuxieme.',
    );
    expect(equal, [
      (original: 'First.', translated: 'Premier.'),
      (original: 'Second.', translated: 'Deuxieme.'),
    ]);

    final uneven = pairBilingualParagraphs('Only one.', 'Un.\nDeux.\n\n');
    expect(uneven, [
      (original: 'Only one.', translated: 'Un.'),
      (original: '', translated: 'Deux.'),
    ]);

    expect(pairBilingualParagraphs('   \n  ', ''), isEmpty);
  });

  testWidgets(
    'side-by-side bilingual layout skips engine pairing and switches back to interleaved',
    (tester) async {
      final previous = testTranslationService;
      addTearDown(() => testTranslationService = previous);
      final service = TranslationFixture()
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
    expect(
      find.descendant(
        of: editor,
        matching: find.text('Lanterns glowed along the pier.'),
      ),
      findsNWidgets(2),
    );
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
