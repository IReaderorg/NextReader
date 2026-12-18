import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/translation/data/saved_translations_io.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:nextreader/features/translation/domain/saved_translation.dart';
import 'package:nextreader/features/translation/domain/translation_job.dart';
import 'package:nextreader/features/translation/domain/translation_queue.dart';
import 'package:nextreader/features/translation/domain/translation_settings.dart';
import 'package:nextreader/features/translation/presentation/saved_translations_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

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
  test('TranslationQueue deduplicates, persists, fails, and retries', () async {
    final saved = MemorySavedTranslationRepository();
    var failFirst = true;
    final provider = _FakeProvider((texts) async {
      if (failFirst) {
        failFirst = false;
        throw const TranslationFailure(TranslationIssue.busy);
      }
      return [for (final t in texts) 'EN:$t'];
    });
    final queue = TranslationQueue(
      settingsRepository: _FakeSettingsRepo(_configuredSettings()),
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

    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(queue.tasks.single.status, TranslationTaskStatus.failed);
    expect(queue.tasks.single.issue, TranslationIssue.busy);
    expect(await saved.load(4, 0), isNull);

    queue.retry(id1);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(queue.tasks.single.status, TranslationTaskStatus.completed);
    final persisted = await saved.load(4, 0);
    expect(persisted, isNotNull);
    expect(persisted!.text, 'EN:Konnichiwa');
    expect(persisted.sourceHash, chapterTextHash('Konnichiwa'));
    expect(persisted.targetLang, 'en');

    queue.clearFinished();
    expect(queue.tasks, isEmpty);
  });

  testWidgets('SavedTranslationsPage lists saved chapters and deletes one', (
    tester,
  ) async {
    final saved = MemorySavedTranslationRepository();
    await saved.save(
      SavedTranslation(
        bookId: 2,
        chapterIndex: 1,
        title: 'Chapter 2: Harbor',
        sourceLang: 'zh',
        targetLang: 'en',
        sourceHash: chapterTextHash('raw'),
        text: 'Translated harbor text.',
        updatedAtMs: 1700000000,
      ),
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
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        home: SavedTranslationsPage(savedRepository: saved, queue: queue),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Chapter 2: Harbor'), findsOneWidget);
    expect(find.textContaining('zh → en'), findsOneWidget);

    await tester.tap(find.byTooltip('Delete saved translation'));
    await tester.pumpAndSettle();

    expect(find.text('No saved translations'), findsOneWidget);
    expect(await saved.load(2, 1), isNull);
  });
}
