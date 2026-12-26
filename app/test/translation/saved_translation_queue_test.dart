import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/translation/data/saved_translations_store.dart';
import 'package:nextreader/features/translation/domain/saved_translation.dart';
import 'package:nextreader/features/translation/domain/translation_service.dart';
import 'package:nextreader/features/translation/presentation/saved_translations_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'translation_fixture.dart';

final class _LargeRepository extends MemorySavedTranslationRepository {
  int loads = 0;

  @override
  Future<List<SavedTranslationSummary>> list({int? bookId}) async {
    loads++;
    return List.generate(
      10000,
      (index) => SavedTranslationSummary(
        bookId: bookId ?? 2,
        chapterIndex: index,
        title: 'Voyage $index',
        sourceLang: 'ja',
        targetLang: 'en',
        updatedAtMs: 1700000000123,
        charCount: index + 1,
      ),
    );
  }
}

final class _InterruptedRepository extends MemorySavedTranslationRepository {
  bool failList = true;
  bool failDelete = true;

  @override
  Future<List<SavedTranslationSummary>> list({int? bookId}) async {
    if (failList) throw StateError('Read interrupted');
    return super.list(bookId: bookId);
  }

  @override
  Future<void> delete(int bookId, {int? chapterIndex}) async {
    if (failDelete) throw StateError('Delete interrupted');
    await super.delete(bookId, chapterIndex: chapterIndex);
  }
}

void main() {
  Finder listScroll() => find
      .descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(Scrollable),
      )
      .first;

  for (final language in ['ar', 'fa']) {
    testWidgets(
      'RTL saved translations localize counts, controls and paused jobs in $language',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(320, 820));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final saved = MemorySavedTranslationRepository();
        await saved.save(
          const SavedTranslation(
            bookId: 2,
            chapterIndex: 0,
            title: '',
            sourceLang: 'ja',
            targetLang: 'en',
            text: '海🌊',
            updatedAtMs: 1700000000,
          ),
          original: '原文',
        );
        final service = TranslationFixture()
          ..current = snapshot(
            bookId: 2,
            chapterIndex: 1,
            foreground: false,
            paused: true,
            status: TranslationTaskStatus.queued,
          )
          ..onControl = (action) async {
            expect(action, TranslationAction.cancel);
            return snapshot(
              bookId: 2,
              chapterIndex: 1,
              foreground: false,
              paused: true,
              status: TranslationTaskStatus.cancelled,
            );
          };
        await tester.pumpWidget(
          MaterialApp(
            locale: Locale(language),
            supportedLocales: AppStrings.supportedLocales,
            localizationsDelegates: AppStrings.delegates,
            home: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(1.4)),
                child: SavedTranslationsPage(
                  savedRepository: saved,
                  service: service,
                  repository: configuredSettings(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final context = tester.element(find.byType(SavedTranslationsPage));
        final strings = context.l10n;
        expect(Directionality.of(context), TextDirection.rtl);
        expect(
          find.text(
            language == 'ar' ? 'الترجمات المحفوظة' : 'ترجمه‌های ذخیره‌شده',
          ),
          findsOneWidget,
        );
        expect(
          find.text(language == 'ar' ? 'متوقفة مؤقتًا' : 'متوقف‌شده'),
          findsOneWidget,
        );
        expect(find.text(strings.libraryCareResumeJobs), findsOneWidget);
        final count = strings.formatNumber(3);
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey((2, 0))),
          160,
          scrollable: listScroll(),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining(
            language == 'ar' ? '$count أحرف' : '$count نویسه',
          ),
          findsOneWidget,
        );
        await tester.scrollUntilVisible(
          find.byTooltip(strings.cancel),
          -160,
          scrollable: listScroll(),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip(strings.cancel));
        await tester.pumpAndSettle();
        expect(find.widgetWithText(TextButton, strings.retry), findsOneWidget);
        expect(find.text(strings.clear), findsOneWidget);
      },
    );
  }

  testWidgets(
    'Spanish queue errors expose the recovery action, never provider codes',
    (tester) async {
      final saved = MemorySavedTranslationRepository();
      final service = TranslationFixture()
        ..current = snapshot(
          bookId: 2,
          chapterIndex: 3,
          foreground: false,
          status: TranslationTaskStatus.failed,
          issue: TranslationIssue.credentials,
        );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: SavedTranslationsPage(
            savedRepository: saved,
            service: service,
            repository: configuredSettings(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final strings = tester.element(find.byType(SavedTranslationsPage)).l10n;
      expect(strings.locale.languageCode, 'es');
      expect(find.widgetWithText(TextButton, strings.retry), findsOneWidget);
      expect(find.byTooltip(strings.refresh), findsOneWidget);
      expect(find.text('Traducciones guardadas'), findsOneWidget);
      expect(find.text('Capítulo 4'), findsOneWidget);
      expect(
        find.text('Comprueba la clave de API de este servidor.'),
        findsOneWidget,
      );
      expect(find.textContaining('credentials'), findsNothing);
    },
  );

  testWidgets('retry confirms the current server and uses a fresh key', (
    tester,
  ) async {
    final service = TranslationFixture()
      ..current = snapshot(
        foreground: false,
        status: TranslationTaskStatus.failed,
        issue: TranslationIssue.interrupted,
      );
    await tester.pumpWidget(
      MaterialApp(
        home: SavedTranslationsPage(
          savedRepository: MemorySavedTranslationRepository(),
          service: service,
          repository: configuredSettings(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Retry'));
    await tester.pumpAndSettle();
    expect(service.actions, isEmpty);
    expect(find.textContaining('https://translator.test'), findsWidgets);
    await tester.enterText(
      find.byKey(const ValueKey('translation-key')),
      'new-key',
    );
    final approval = find.widgetWithText(FilledButton, 'Retry');
    await tester.ensureVisible(approval);
    await tester.tap(approval);
    await tester.pumpAndSettle();
    expect(service.actions, isEmpty);
    final dialog = find.byType(AlertDialog);
    expect(
      find.descendant(of: dialog, matching: find.textContaining('Chapter 1')),
      findsOneWidget,
    );
    await tester.tap(find.descendant(of: dialog, matching: approval));
    await tester.pumpAndSettle();
    expect(service.actions.single, (
      action: TranslationAction.retry,
      id: 'task-1',
      apiKey: 'new-key',
    ));
    expect(service.submissions, isEmpty);
  });

  testWidgets(
    'interrupted jobs require explicit removal, independently of clear',
    (tester) async {
      final service = TranslationFixture()
        ..current = snapshot(
          foreground: false,
          status: TranslationTaskStatus.failed,
          issue: TranslationIssue.interrupted,
        )
        ..onControl = (_) async => const TranslationSnapshot();
      await tester.pumpWidget(
        MaterialApp(
          home: SavedTranslationsPage(
            savedRepository: MemorySavedTranslationRepository(),
            service: service,
            repository: configuredSettings(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(SavedTranslationsPage)).l10n;
      expect(find.text(s.clear), findsNothing);
      await tester.tap(find.text(s.remove));
      await tester.pumpAndSettle();
      expect(
        find.text(
          s.communityPair(
            s.translationRemoveTask,
            s.savedTranslationChapter(1),
          ),
        ),
        findsOneWidget,
      );
      expect(service.actions, isEmpty);
      await tester.tap(find.widgetWithText(FilledButton, s.remove));
      await tester.pumpAndSettle();
      expect(service.actions.single.action, TranslationAction.dismiss);
      expect(service.actions.single.id, 'task-1');
      expect(find.text(s.translationInterrupted), findsNothing);
    },
  );

  testWidgets('paused jobs remain available after a failed command', (
    tester,
  ) async {
    final service = TranslationFixture()
      ..current = snapshot(
        foreground: false,
        paused: true,
        status: TranslationTaskStatus.queued,
      )
      ..onControl = (_) async =>
          throw const TranslationFailure(TranslationIssue.storage);
    await tester.pumpWidget(
      MaterialApp(
        home: SavedTranslationsPage(
          savedRepository: MemorySavedTranslationRepository(),
          service: service,
          repository: configuredSettings(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final labels = tester.element(find.byType(SavedTranslationsPage)).l10n;
    await tester.tap(find.text(labels.libraryCareResumeJobs));
    await tester.pumpAndSettle();
    expect(service.actions.single.action, TranslationAction.resume);
    expect(find.text(labels.libraryCareResumeJobs), findsOneWidget);
    expect(find.text('Paused'), findsOneWidget);
    expect(find.textContaining('storage'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('large libraries only mount visible saved chapters', (
    tester,
  ) async {
    final saved = _LargeRepository();
    final service = TranslationFixture()
      ..current = snapshot(
        bookId: 3,
        foreground: false,
        status: TranslationTaskStatus.running,
      );
    service.onState = () async => service.reads == 1
        ? service.current
        : snapshot(bookId: 3, foreground: false);
    await tester.pumpWidget(
      MaterialApp(
        home: SavedTranslationsPage(
          savedRepository: saved,
          service: service,
          repository: configuredSettings(),
          bookId: 2,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final labels = tester.element(find.byType(SavedTranslationsPage)).l10n;
    Finder voyage(int index) => find.text(
      labels.communityPair(
        labels.savedTranslationChapter(index + 1),
        'Voyage $index',
      ),
    );
    expect(voyage(0), findsOneWidget);
    final tiles = find.byType(ListTile, skipOffstage: false);
    expect(tiles.evaluate().length, lessThan(40));
    await tester.scrollUntilVisible(voyage(36), 380, scrollable: listScroll());
    await tester.pumpAndSettle();
    expect(voyage(36), findsOneWidget);
    expect(tiles.evaluate().length, lessThan(40));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    expect(saved.loads, 1);
  });

  testWidgets(
    'saved chapters retry loading and preserve rows on failed deletion',
    (tester) async {
      final saved = _InterruptedRepository();
      await saved.save(
        const SavedTranslation(
          bookId: 2,
          chapterIndex: 1,
          title: 'Chapter 2: Harbor',
          sourceLang: 'zh',
          targetLang: 'en',
          text: 'Translated harbor text.',
          updatedAtMs: 1700000000,
        ),
        original: 'raw',
      );
      final service = TranslationFixture();

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: SavedTranslationsPage(
              savedRepository: saved,
              service: service,
              repository: configuredSettings(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Could not load saved translations'), findsOneWidget);
      saved.failList = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      final s = tester.element(find.byType(SavedTranslationsPage)).l10n;
      final title = s.communityPair(
        s.savedTranslationChapter(2),
        'Chapter 2: Harbor',
      );
      final summary = s.savedTranslationSummary(
        s.communityPair(s.readerTranslationChinese, 'zh'),
        s.communityPair(s.languageName('en'), 'en'),
        'Translated harbor text.'.length,
      );
      expect(find.text(title), findsOneWidget);
      expect(find.text(summary), findsOneWidget);

      Future<void> delete() async {
        await tester.tap(find.byTooltip(s.moreOptions));
        await tester.pumpAndSettle();
        await tester.tap(find.text(s.savedTranslationDelete));
        await tester.pumpAndSettle();
        expect(await saved.load(2, 1), isNotNull);
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.textContaining('$title\n\n$summary'),
          ),
          findsOneWidget,
        );
        await tester.tap(find.widgetWithText(FilledButton, s.delete));
        await tester.pumpAndSettle();
      }

      await delete();
      expect(find.text('Could not remove saved translation.'), findsOneWidget);
      expect(find.text(title), findsOneWidget);
      expect(await saved.load(2, 1), isNotNull);
      saved.failDelete = false;
      await delete();

      expect(find.text('No saved translations'), findsOneWidget);
      expect(await saved.load(2, 1), isNull);
    },
  );

  testWidgets(
    'a queued save refreshes summary counts without a manual reload',
    (tester) async {
      final saved = MemorySavedTranslationRepository();
      final service = TranslationFixture()
        ..current = snapshot(
          bookId: 2,
          chapterIndex: 1,
          foreground: false,
          status: TranslationTaskStatus.running,
          done: 1,
          total: 3,
        );
      await tester.pumpWidget(
        MaterialApp(
          home: SavedTranslationsPage(
            savedRepository: saved,
            service: service,
            repository: configuredSettings(),
            bookId: 2,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('No saved translations'), findsOneWidget);
      await tester.pumpAndSettle();
      await saved.save(
        const SavedTranslation(
          bookId: 2,
          chapterIndex: 1,
          title: 'Sea',
          sourceLang: 'ja',
          targetLang: 'en',
          text: '🌊 Sea',
          updatedAtMs: 1200,
        ),
        original: '海',
      );
      service.current = snapshot(bookId: 2, chapterIndex: 1, foreground: false);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(SavedTranslationsPage)).l10n;
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey((2, 1))),
        160,
        scrollable: listScroll(),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          s.savedTranslationSummary(
            s.communityPair(s.languageName('ja'), 'ja'),
            s.communityPair(s.languageName('en'), 'en'),
            6,
          ),
        ),
        findsOneWidget,
      );
      expect(find.text('No saved translations'), findsNothing);
    },
  );
}
