part of 'app_strings.dart';

extension DownloadStrings on AppStrings {
  String downloadLastRate(int bytesPerSecond) {
    if (bytesPerSecond >= 1024 * 1024) {
      return _text('download.lastMiB', 'Last chapter · {0} MiB/s', [
        formatNumber((bytesPerSecond / (1024 * 1024)).round()),
      ]);
    }
    if (bytesPerSecond >= 1024) {
      return _text('download.lastKiB', 'Last chapter · {0} KiB/s', [
        formatNumber((bytesPerSecond / 1024).round()),
      ]);
    }
    return _text('download.lastBytes', 'Last chapter · {0} B/s', [
      formatNumber(bytesPerSecond),
    ]);
  }

  String downloadQueuedChapters(int count) {
    // Keep existing translations in packs that still have the single template.
    if (!_values.containsKey('download.queuedChapters') &&
        _values.containsKey('chaptersQueuedForDownload')) {
      return chaptersQueuedForDownload(formatNumber(count));
    }
    return _plural('download.queuedChapters', count, const {
      'one': '{0} chapter queued for download',
      'other': '{0} chapters queued for download',
    });
  }

  String downloadSkippedBooks(int count) =>
      _plural('download.skippedBooks', count, const {
        'one': 'Could not queue {0} book.',
        'other': 'Could not queue {0} books.',
      });

  String get downloadClearTitle =>
      _text('download.clearTitle', 'Clear download queue?');
  String get downloadClearHint => _text(
    'download.clearHint',
    'Cancel all queued, paused, and failed chapter downloads? Already downloaded chapters stay offline.',
  );
  String get downloadClearAll => _text('download.clearAll', 'Clear all');
  String get downloadCleared =>
      _text('download.cleared', 'Download queue cleared.');
  String get downloadPauseAll => _text('download.pauseAll', 'Pause all');
  String get downloadResumeAll => _text('download.resumeAll', 'Resume all');
  String get downloadPausedAll =>
      _text('download.pausedAll', 'All downloads paused.');
  String get downloadResumedAll =>
      _text('download.resumedAll', 'Resumed all downloads.');
  String get downloadStorageCleanup =>
      _text('download.storageCleanup', 'Storage & cleanup');
  String get downloadActions => _text('download.actions', 'Queue actions');
  String get downloadRetryFailed =>
      _text('download.retryFailed', 'Retry failed');
  String get downloadRetrying =>
      _text('download.retrying', 'Retrying failed downloads.');
  String get downloadClearQueue => _text('download.clearQueue', 'Clear queue');
  String get downloadLoadFailed =>
      _text('download.loadFailed', 'Downloads unavailable');
  String get downloadEmpty => _text('download.empty', 'No downloads');
  String get downloadEmptyHint => _text(
    'download.emptyHint',
    'Select chapters in a book to read them offline.',
  );
  String get downloadStorageIssue => _text(
    'download.storageIssue',
    'Could not access your download queue. Check the available storage and try again.',
  );
  String get downloadInvalid =>
      _text('download.invalid', 'Select chapters from an available book.');
  String get downloadLimit => _text(
    'download.limit',
    'The download queue is full. Finish or cancel a download before adding more.',
  );
  String get downloadUnavailable => _text(
    'download.unavailable',
    'The book or source is unavailable. Check that the source is installed and enabled.',
  );
  String get downloadBusy =>
      _text('download.busy', 'Downloads are busy. Try again in a moment.');
  String get downloadPendingSelection => _text(
    'download.pendingSelection',
    'Other chapters are still pending for this book. Resume or cancel the previous selection in Downloads first.',
  );
  String get downloadVerification => _text(
    'download.verification',
    'The source needs browser verification. Resume this book to continue.',
  );
  String get downloadVerificationFailed => _text(
    'download.verificationFailed',
    'Verification did not finish. Resume this book to try again.',
  );
  String get downloadChanged => _text(
    'download.changed',
    'The book or source changed. Check the chapter list and try again.',
  );
  String get downloadNetwork => _text(
    'download.network',
    'Could not reach the source. Check your connection and try again.',
  );
  String get downloadContent => _text(
    'download.content',
    'The source did not return a readable chapter.',
  );
  String downloadFailedProgress(int completed, int total) => _text(
    'download.failedProgress',
    'Failed · {0}/{1}',
    [formatNumber(completed), formatNumber(total)],
  );
  String downloadPausedProgress(int completed, int total) => _text(
    'download.pausedProgress',
    'Paused · {0}/{1}',
    [formatNumber(completed), formatNumber(total)],
  );
  String downloadActiveProgress(int completed, int total) => _text(
    'download.activeProgress',
    'Downloading · {0}/{1}',
    [formatNumber(completed), formatNumber(total)],
  );
  String downloadQueuedProgress(int completed, int total) => _text(
    'download.queuedProgress',
    'Queued · {0}/{1}',
    [formatNumber(completed), formatNumber(total)],
  );
  String get downloadSearch =>
      _text('download.search', 'Search downloads by book title');
  String get downloadFilterQueued => _text('download.filterQueued', 'Queued');
  String get downloadFilterPaused => _text('download.filterPaused', 'Paused');
  String get downloadFilterFailed => _text('download.filterFailed', 'Failed');
  String get downloadRetryAllFailed =>
      _text('download.retryAllFailed', 'Retry all failed downloads');
  String get downloadRetrySelected =>
      _text('download.retrySelected', 'Retry selected failures');
  String get downloadPauseSelected =>
      _text('download.pauseSelected', 'Pause selected downloads');
  String get downloadResumeSelected =>
      _text('download.resumeSelected', 'Resume selected downloads');
  String downloadSelectionCount(String count) =>
      _text('download.selectionCount', '{0} selected', [count]);
  String get downloadAlreadyPending => _text(
    'download.alreadyPending',
    'These chapters are already in Downloads.',
  );
  String get downloadEligibleHint => _text(
    'download.eligibleHint',
    'Only linked chapters missing from this device can download. The queue skips chapters already pending.',
  );
}
