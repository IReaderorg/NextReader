enum TranslationIssue {
  cancelled,
  timeout,
  rejected,
  credentials,
  busy,
  unavailable,
  tooLarge,
  badResponse,
  empty,
  stale,
  interrupted,
  storage,
}

final class TranslationFailure implements Exception {
  const TranslationFailure(this.issue, [this.cause, this.operation]);
  final TranslationIssue issue;
  final Object? cause;
  final String? operation;
}

enum TranslationAction { pause, resume, cancel, retry, clear, dismiss }

enum TranslationTaskStatus { queued, running, completed, failed, cancelled }

/// Display metadata only. Chapter content and credentials stay out of the list.
final class TranslationTask {
  const TranslationTask({
    required this.id,
    required this.bookId,
    required this.chapterIndex,
    required this.title,
    required this.status,
    required this.done,
    required this.total,
    required this.foreground,
    required this.saved,
    required this.useGlossary,
    required this.revision,
    this.issue,
  });

  final String id;
  final int bookId;
  final int? chapterIndex;
  final String title;
  final TranslationTaskStatus status;
  final int done;
  final int total;
  final bool foreground;
  final bool saved;
  final bool useGlossary;
  final int revision;
  final TranslationIssue? issue;

  bool get isActive =>
      status == TranslationTaskStatus.queued ||
      status == TranslationTaskStatus.running;
}

final class TranslationSnapshot {
  const TranslationSnapshot({
    this.paused = false,
    this.tasks = const [],
    this.submitted = const [],
  });

  final bool paused;
  final List<TranslationTask> tasks;
  final List<String> submitted;

  Iterable<TranslationTask> background({int? bookId}) => tasks.where(
    (task) => !task.foreground && (bookId == null || task.bookId == bookId),
  );
}

abstract interface class TranslationService {
  /// Only submit on explicit approval of the settings revision shown.
  /// A foreground request carries [text]. A queue request uses local indices.
  Future<TranslationSnapshot> submit({
    required int bookId,
    required List<int> chapterIndices,
    required int revision,
    required bool useGlossary,
    required String apiKey,
    String? text,
  });

  Future<TranslationSnapshot> state();
  Future<TranslationSnapshot> control(
    TranslationAction action, {
    String? id,
    String? apiKey,
  });
  Future<String> result(String id);
  Future<String> bilingual(String original, String translated);
}


/// A temporary grant is scoped to the exact provider configuration shown.
abstract interface class CatalogTranslator {
  Future<String> approveCatalog({
    required int revision,
    required bool titles,
    required bool descriptions,
    required String apiKey,
  });
  Future<List<String>> translateCatalog(
    String token,
    List<String> texts, {
    required bool description,
  });
  Future<void> revokeCatalog(String token);
}
