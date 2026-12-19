import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/translation/data/saved_translations_store.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:nextreader/features/translation/domain/saved_translation.dart';
import 'package:nextreader/features/translation/domain/translation_job.dart';
import 'package:nextreader/features/translation/domain/translation_queue.dart';
import 'package:nextreader/features/translation/domain/translation_settings.dart';
import 'package:nextreader/features/translation/presentation/saved_translations_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

final class _RecordingRepository extends MemorySavedTranslationRepository {
  String? lastOriginal;

  @override
  Future<void> save(SavedTranslation translation, {required String original}) {
    lastOriginal = original;
    return super.save(translation, original: original);
  }
}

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

final class _FakeSettingsRepo implements TranslationRepository {
  _FakeSettingsRepo(this._settings);
  TranslationSettings _settings;

  @override
  Future<TranslationSettings> load() async => _settings;

  @override
  Future<void> editRules(ReadingRules Function(ReadingRules) change) async {
    _settings = TranslationSettings(change(_settings.rules), _settings.server);
  }

  @override
  Future<void> setServer(TranslationServer? server) async {
    _settings = TranslationSettings(_settings.rules, server);
  }

  @override
  Future<void> reset() async {
    _settings = TranslationSettings(ReadingRules(const []), null);
  }
}

final class _FakeProvider implements TranslationProvider {
  _FakeProvider(this._handler);
  final Future<List<String>> Function(List<String> texts) _handler;
  int calls = 0;

  @override
  Future<List<String>> translate({
    required TranslationServer server,
    required List<String> texts,
    required String apiKey,
    required Cancellation cancellation,
  }) async {
    calls++;
    cancellation.check();
    final out = await _handler(texts);
    cancellation.check();
    return out;
  }
}

TranslationSettings _configuredSettings() => TranslationSettings(
  ReadingRules(const []),
  TranslationServer.parse(
    'https://translate.example.org/translate',
    source: 'ja',
    target: 'en',
  ),
);

void main() {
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
        final queue = TranslationQueue(
          settingsRepository: _FakeSettingsRepo(_configuredSettings()),
          savedRepository: saved,
          provider: _FakeProvider((items) async => items),
          prepare: PrepareTranslation((task) => Future.sync(task)),
        )..pause();
        addTearDown(queue.dispose);
        queue.enqueue(bookId: 2, chapterIndex: 1, title: '', text: '空');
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
                  queue: queue,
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
        final count = strings.formatNumber(3);
        expect(
          find.textContaining(
            language == 'ar' ? '$count أحرف' : '$count نویسه',
          ),
          findsOneWidget,
        );
        expect(find.text(strings.resume), findsOneWidget);
        await tester.tap(find.byTooltip(strings.cancel));
        await tester.pumpAndSettle();
        expect(find.byTooltip(strings.retry), findsOneWidget);
        expect(find.text(strings.clear), findsOneWidget);
      },
    );
  }

  testWidgets(
    'Spanish queue errors expose the recovery action, never provider codes',
    (tester) async {
      final saved = MemorySavedTranslationRepository();
      final queue = TranslationQueue(
        settingsRepository: _FakeSettingsRepo(_configuredSettings()),
        savedRepository: saved,
        provider: _FakeProvider(
          (_) async =>
              throw const TranslationFailure(TranslationIssue.credentials),
        ),
        prepare: PrepareTranslation((task) => Future.sync(task)),
      );
      addTearDown(queue.dispose);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: SavedTranslationsPage(savedRepository: saved, queue: queue),
        ),
      );
      await tester.pumpAndSettle();
      queue.enqueue(bookId: 2, chapterIndex: 3, title: '', text: '海');
      await tester.pumpAndSettle();
      final strings = tester.element(find.byType(SavedTranslationsPage)).l10n;
      expect(strings.locale.languageCode, 'es');
      expect(find.byTooltip(strings.retry), findsOneWidget);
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

  testWidgets('large libraries only mount visible saved chapters', (
    tester,
  ) async {
    final saved = _LargeRepository();
    final queue = TranslationQueue(
      settingsRepository: _FakeSettingsRepo(_configuredSettings()),
      savedRepository: saved,
      provider: _FakeProvider((texts) async => texts),
      prepare: PrepareTranslation((task) => Future.sync(task)),
    );
    addTearDown(queue.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: SavedTranslationsPage(
          savedRepository: saved,
          queue: queue,
          bookId: 2,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Voyage 0'), findsOneWidget);
    final tiles = find.byType(ListTile, skipOffstage: false);
    expect(tiles.evaluate().length, lessThan(40));
    await tester.scrollUntilVisible(find.text('Voyage 36'), 380);
    await tester.pumpAndSettle();
    expect(find.text('Voyage 36'), findsOneWidget);
    expect(tiles.evaluate().length, lessThan(40));
    queue.enqueue(bookId: 3, chapterIndex: 0, title: 'Elsewhere', text: '海');
    await tester.pumpAndSettle();
    expect(saved.loads, 1);
  });

  test('TranslationQueue deduplicates, persists, fails, and retries', () async {
    final saved = _RecordingRepository();
    final settings = _FakeSettingsRepo(_configuredSettings());
    await settings.editRules(
      (_) => ReadingRules(const [
        TextRule(
          id: 'greeting',
          source: 'Konnichiwa',
          target: 'Hello',
          kind: RuleKind.replacement,
        ),
      ]),
    );
    var failFirst = true;
    final provider = _FakeProvider((texts) async {
      if (failFirst) {
        failFirst = false;
        throw const TranslationFailure(TranslationIssue.busy);
      }
      return [for (final t in texts) 'EN:$t'];
    });
    final queue = TranslationQueue(
      settingsRepository: settings,
      savedRepository: saved,
      provider: provider,
      prepare: PrepareTranslation((task) => Future.sync(task)),
      now: () => DateTime.fromMillisecondsSinceEpoch(1700000000),
    );
    addTearDown(queue.dispose);

    final id1 = queue.enqueue(
      bookId: 4,
      chapterIndex: 0,
      title: 'Chapter 1',
      text: 'Konnichiwa',
    );
    final dup = queue.enqueue(
      bookId: 4,
      chapterIndex: 0,
      title: 'Chapter 1',
      text: 'Konnichiwa',
    );
    expect(dup, id1);

    await queue.changes.firstWhere((_) => !queue.tasks.single.isActive);
    expect(queue.tasks.single.status, TranslationTaskStatus.failed);
    expect(queue.tasks.single.issue, TranslationIssue.busy);
    expect(await saved.load(4, 0), isNull);

    queue.retry(id1);
    await queue.changes.firstWhere((_) => !queue.tasks.single.isActive);
    expect(queue.tasks.single.status, TranslationTaskStatus.completed);
    final persisted = await saved.load(4, 0);
    expect(persisted, isNotNull);
    expect(persisted!.text, 'EN:Hello');
    expect(saved.lastOriginal, 'Konnichiwa');
    expect(persisted.sourceHash, isEmpty);
    expect(persisted.targetLang, 'en');

    queue.clearFinished();
    expect(queue.tasks, isEmpty);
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
      final queue = TranslationQueue(
        settingsRepository: _FakeSettingsRepo(_configuredSettings()),
        savedRepository: saved,
        provider: _FakeProvider((texts) async => texts),
        prepare: PrepareTranslation((task) => Future.sync(task)),
      );
      addTearDown(queue.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: SavedTranslationsPage(savedRepository: saved, queue: queue),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Could not load saved translations'), findsOneWidget);
      saved.failList = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(find.text('Chapter 2: Harbor'), findsOneWidget);
      expect(find.textContaining('zh → en'), findsOneWidget);

      await tester.tap(find.byTooltip('Delete saved translation'));
      await tester.pumpAndSettle();
      expect(find.text('Could not remove saved translation.'), findsOneWidget);
      expect(find.text('Chapter 2: Harbor'), findsOneWidget);
      expect(await saved.load(2, 1), isNotNull);
      saved.failDelete = false;
      await tester.tap(find.byTooltip('Delete saved translation'));
      await tester.pumpAndSettle();

      expect(find.text('No saved translations'), findsOneWidget);
      expect(await saved.load(2, 1), isNull);
    },
  );

  testWidgets(
    'a queued save refreshes summary counts without a manual reload',
    (tester) async {
      final saved = MemorySavedTranslationRepository();
      final queue = TranslationQueue(
        settingsRepository: _FakeSettingsRepo(_configuredSettings()),
        savedRepository: saved,
        provider: _FakeProvider((texts) async => ['🌊 Sea']),
        prepare: PrepareTranslation((task) => Future.sync(task)),
      );
      addTearDown(queue.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: SavedTranslationsPage(
            savedRepository: saved,
            queue: queue,
            bookId: 2,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('No saved translations'), findsOneWidget);
      queue.enqueue(bookId: 2, chapterIndex: 1, title: 'Sea', text: '海');
      await tester.pumpAndSettle();
      expect(queue.tasks.single.status, TranslationTaskStatus.completed);
      expect(find.textContaining('ja → en · 6 chars'), findsOneWidget);
      expect(find.text('No saved translations'), findsNothing);
    },
  );
}
