import '../domain/downloads.dart';

/// The preview has no source installations or persistent queue. Never link
/// preview book identifiers to an installed library.
final class PreviewDownloads implements DownloadStore {
  const PreviewDownloads();

  @override
  Future<DownloadSnapshot> load() async => const DownloadSnapshot(revision: 0);

  @override
  Future<DownloadSnapshot?> poll(int revision) async => null;

  @override
  Future<DownloadSnapshot> add(int bookId, List<int> chapters) async =>
      throw const DownloadException(DownloadIssue.unavailable);

  @override
  Future<DownloadSnapshot> exclude(int bookId, List<int> chapters) => load();

  @override
  Future<DownloadSnapshot> control(DownloadAction operation, {int? bookId}) =>
      load();

  @override
  Future<DownloadSnapshot> work() => load();
}
