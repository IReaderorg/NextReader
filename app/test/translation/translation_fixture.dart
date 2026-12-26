import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:nextreader/features/translation/domain/translation_service.dart';
import 'package:nextreader/features/translation/domain/translation_settings.dart';

import 'test_settings_store.dart';

TestSettingsStore configuredSettings({
  int revision = 8,
  String endpoint = 'https://translator.test/translate',
}) => TestSettingsStore(
  TranslationSettings(
    ReadingRules(const [
      TextRule(
        id: 'term',
        source: 'Sun',
        target: 'Soleil',
        note: 'Private annotation',
        kind: RuleKind.glossary,
        bookId: 3,
      ),
    ], revision: revision),
    TranslationServer(endpoint, target: 'fr'),
  ),
);

TranslationSnapshot snapshot({
  String id = 'task-1',
  int bookId = 3,
  int? chapterIndex = 0,
  bool foreground = true,
  bool paused = false,
  bool saved = true,
  bool useGlossary = true,
  int revision = 8,
  TranslationTaskStatus status = TranslationTaskStatus.completed,
  TranslationIssue? issue,
  int done = 0,
  int total = 0,
}) => TranslationSnapshot(
  paused: paused,
  submitted: [id],
  tasks: [
    TranslationTask(
      id: id,
      bookId: bookId,
      chapterIndex: chapterIndex,
      title: '',
      foreground: foreground,
      saved: saved && status == TranslationTaskStatus.completed,
      status: status,
      revision: revision,
      useGlossary: useGlossary,
      issue: issue,
      done: done,
      total: total,
    ),
  ],
);

/// A scripted engine port. Tests supply snapshots and observe user actions.
final class TranslationFixture
    implements TranslationService, FollowingTranslation {
  NextTranslation? following;
  final nextRequests = <({String job, NextTranslation chapter})>[];
  int nextReviews = 0;

  @override
  Future<NextTranslation?> reviewNext({
    required int bookId,
    required int chapterIndex,
    required int revision,
  }) async {
    nextReviews++;
    return following;
  }

  @override
  Future<void> enqueueNext({
    required TranslationTask foreground,
    required NextTranslation approvedChapter,
    required String apiKey,
    required bool Function() stillApproved,
  }) async {
    if (!stillApproved()) {
      throw const TranslationFailure(TranslationIssue.stale);
    }
    nextRequests.add((job: foreground.id, chapter: approvedChapter));
  }

  TranslationSnapshot current = const TranslationSnapshot();
  final submissions =
      <
        ({
          int bookId,
          List<int> chapterIndices,
          String? text,
          int revision,
          bool useGlossary,
          String apiKey,
        })
      >[];
  final actions = <({TranslationAction action, String? id, String? apiKey})>[];
  final results = <String>[];
  final bilingualRequests = <(String, String)>[];
  Future<TranslationSnapshot> Function()? onSubmit;
  Future<TranslationSnapshot> Function()? onState;
  Future<TranslationSnapshot> Function(TranslationAction)? onControl;
  Future<String> Function()? onBilingual;
  Future<String> Function()? onResult;
  int reads = 0;

  @override
  Future<TranslationSnapshot> submit({
    required int bookId,
    required List<int> chapterIndices,
    required int revision,
    required bool useGlossary,
    required String apiKey,
    String? text,
  }) async {
    submissions.add((
      bookId: bookId,
      chapterIndices: chapterIndices,
      text: text,
      revision: revision,
      useGlossary: useGlossary,
      apiKey: apiKey,
    ));
    return await onSubmit?.call() ?? current;
  }

  @override
  Future<TranslationSnapshot> state() async {
    reads++;
    return await onState?.call() ?? current;
  }

  @override
  Future<TranslationSnapshot> control(
    TranslationAction action, {
    String? id,
    String? apiKey,
  }) async {
    actions.add((action: action, id: id, apiKey: apiKey));
    return await onControl?.call(action) ?? current;
  }

  @override
  Future<String> result(String id) async {
    results.add(id);
    return await onResult?.call() ?? 'Bonjour Soleil';
  }

  @override
  Future<List<int>> bilingualColumns(String original, String translated) async {
    columnRequests.add((original, translated));
    return await onColumns?.call() ?? const [];
  }

  final columnRequests = <(String, String)>[];
  Future<List<int>> Function()? onColumns;

  @override
  Future<String> bilingual(String original, String translated) async {
    bilingualRequests.add((original, translated));
    return await onBilingual!.call();
  }
}
