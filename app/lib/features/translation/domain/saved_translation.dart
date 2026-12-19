/// Persistent translated text for a single chapter.
final class SavedTranslation {
  const SavedTranslation({
    required this.bookId,
    required this.chapterIndex,
    required this.title,
    required this.sourceLang,
    required this.targetLang,
    this.sourceHash = '',
    required this.text,
    required this.updatedAtMs,
  });

  final int bookId;
  final int chapterIndex;
  final String title;
  final String sourceLang;
  final String targetLang;

  /// Provided by the engine on read. New translations use the raw original.
  final String sourceHash;
  final String text;
  final int updatedAtMs;
}

final class SavedTranslationSummary {
  const SavedTranslationSummary({
    required this.bookId,
    required this.chapterIndex,
    required this.title,
    required this.sourceLang,
    required this.targetLang,
    required this.updatedAtMs,
    required this.charCount,
  });

  final int bookId;
  final int chapterIndex;
  final String title;
  final String sourceLang;
  final String targetLang;
  final int updatedAtMs;
  final int charCount;
}

abstract interface class SavedTranslationRepository {
  /// Reader loads require the current chapter text to match the saved source.
  Future<SavedTranslation?> load(
    int bookId,
    int chapterIndex, {
    bool matching = true,
  });

  /// [original] is the unmodified text, before glossary or reading rules.
  Future<void> save(SavedTranslation translation, {required String original});
  Future<List<SavedTranslationSummary>> list({int? bookId});
  Future<void> delete(int bookId, {int? chapterIndex});
}
