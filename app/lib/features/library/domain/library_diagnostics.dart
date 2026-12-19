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

/// A separate snapshot of persisted work. A job marked running may have
/// been interrupted in an earlier session. No job or source identities.
typedef LibraryRuntime = ({
  int databaseBytes,
  int walBytes,
  int queuedDownloads,
  int pausedDownloads,
  int failedDownloads,
  int queuedChapters,
  int pausedChapters,
  int failedChapters,
  int queuedTranslations,
  int runningTranslations,
  int completedTranslations,
  int failedTranslations,
  int cancelledTranslations,
  bool translationsPaused,
  int sourceCacheFiles,
  int sourceCacheBytes,
  bool sourceCacheTruncated,
});

final class LibraryDiagnostics {
  const LibraryDiagnostics(
    this.status, {
    this.schemaVersion = 0,
    this.counts,
    this.runtime,
  });
  final LibraryHealth status;
  final int schemaVersion;
  final LibraryCounts? counts;
  final LibraryRuntime? runtime;
}

abstract interface class LibraryDiagnosticsReader {
  Future<LibraryDiagnostics> libraryDiagnostics({required bool checkIntegrity});
}
