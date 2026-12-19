/// A read-only view of the existing library. Only `healthy` represents a
/// completed SQLite quick check and successful relationship checks.
enum LibraryHealth {
  preview,
  counted,
  healthy,
  missing,
  busy,
  timedOut,
  unavailable,
  needsUpgrade,
  newerSchema,
  damaged,
  inconsistent,
}

typedef LibraryCounts = ({
  int books,
  int linkedBooks,
  int chapters,
  int downloadedChapters,
  int unreadChapters,
  int categories,
  int queuedDownloads,
});

final class LibraryDiagnostics {
  const LibraryDiagnostics(this.status, {this.schemaVersion = 0, this.counts});
  final LibraryHealth status;
  final int schemaVersion;
  final LibraryCounts? counts;
}

abstract interface class LibraryDiagnosticsReader {
  Future<LibraryDiagnostics> libraryDiagnostics({required bool checkIntegrity});
}
