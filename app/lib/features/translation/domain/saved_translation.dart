import '../../library/domain/notebook.dart' show SearchCursor, TextResults;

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

enum SavedTranslationIndexIssue { changed, upgrade }

/// The revision belongs to this exact saved text. A notebook range from
/// the original book cannot be used to address a translated chapter.
typedef SavedTranslationView = ({SavedTranslation entry, String revision});

abstract interface class SavedTextSearch {
  Future<SavedTranslationView?> openSavedView(int bookId, int chapterIndex);
  Future<TextResults> findSavedText(
    SavedTranslationView view,
    String query,
    SearchCursor? from,
    int limit,
  );
}

/// Optional engine-backed search and deletion of a reviewed chapter version.
abstract interface class SavedTranslationIndex {
  Future<List<SavedTranslationSummary>> searchSaved({
    int? bookId,
    required String query,
    int? chapterNumber,
    int offset = 0,
    int limit = 50,
  });

  Future<String> reviewDelete(SavedTranslationSummary expected);

  /// Use the same summary and opaque preview returned for the confirmation.
  /// A changed entry must be reviewed again before it can be removed.
  Future<void> deleteReviewed(
    SavedTranslationSummary expected,
    String previewId,
  );
}
