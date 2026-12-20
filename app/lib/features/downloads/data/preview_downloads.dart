import '../../library/domain/chapter_health.dart';
import '../domain/downloads.dart';
import '../domain/linked_library.dart';

/// The preview has no source installations or persistent queue. Never link
/// preview book identifiers to an installed library.
final class PreviewDownloads implements DownloadStore {
  const PreviewDownloads(this._library);
  final LinkedLibrary _library;

  @override
  Future<DownloadSnapshot> load() async => const DownloadSnapshot(revision: 0);

  @override
  Future<DownloadSnapshot?> poll(int revision) async => null;

  @override
  Future<DownloadSnapshot> add(int bookId, List<int> chapters) async =>
      throw const DownloadException(DownloadIssue.unavailable);

  @override
  Future<DownloadSnapshot> repair(
    int bookId,
    List<ChapterHealthRepair> chapters,
  ) async => throw const DownloadException(DownloadIssue.unavailable);

  @override
  Future<DownloadSelection> addBooks(
    List<int> bookIds, {
    required bool unreadOnly,
  }) async {
    for (final id in bookIds) {
      final link = await _library.linkedBook(id);
      if (link == null) continue;
      final chapters = await _library.contents(id);
      for (final index in link.byIndex.keys) {
        final chapter = chapters[index];
        if (!chapter.available && (!unreadOnly || !chapter.wasRead)) {
          throw const DownloadException(DownloadIssue.unavailable);
        }
      }
    }
    return (queue: await load(), selected: 0, failed: 0);
  }

  @override
  Future<DownloadSnapshot> exclude(int bookId, List<int> chapters) => load();

  @override
  Future<DownloadSnapshot> control(DownloadAction operation, {int? bookId}) =>
      load();

  @override
  Future<DownloadSnapshot> work() => load();
}
