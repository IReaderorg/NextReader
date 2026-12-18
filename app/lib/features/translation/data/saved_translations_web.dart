import '../../../bridge/http/http_api.dart' as http_api;
import '../domain/saved_translation.dart';

SavedTranslationRepository createSavedTranslationRepository() =>
    WebSavedTranslationRepository();

final class WebSavedTranslationRepository
    implements SavedTranslationRepository {
  @override
  Future<SavedTranslation?> load(int bookId, int chapterIndex) async {
    final raw = await http_api.translationGet(
      bookId: bookId,
      chapterIndex: chapterIndex,
    );
    return raw == null ? null : SavedTranslation.fromJson(raw);
  }

  @override
  Future<void> save(SavedTranslation translation) =>
      http_api.translationSave(translation.toJson());

  @override
  Future<List<SavedTranslationSummary>> list({int? bookId}) async {
    final rows = await http_api.translationList(bookId: bookId);
    return [for (final row in rows) SavedTranslationSummary.fromJson(row)];
  }

  @override
  Future<void> delete(int bookId, {int? chapterIndex}) =>
      http_api.translationDelete(bookId: bookId, chapterIndex: chapterIndex);
}
