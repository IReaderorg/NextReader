import '../../../l10n/app_strings.dart';
import '../domain/downloads.dart';

extension DownloadMessages on AppStrings {
  String jobProgress(DownloadJob job, {required bool active}) =>
      switch (job.state) {
        DownloadState.failed => downloadFailedProgress(job.completed, job.total),
        DownloadState.paused => downloadPausedProgress(job.completed, job.total),
        DownloadState.queued when active =>
          downloadActiveProgress(job.completed, job.total),
        DownloadState.queued => downloadQueuedProgress(job.completed, job.total),
      };

  String problem(Object? error) => switch (error) {
    DownloadException(:final issue) => queueIssue(issue),
    DownloadIssue issue => queueIssue(issue),
    _ => downloadStorageIssue,
  };

  String queueIssue(DownloadIssue issue) => switch (issue) {
    DownloadIssue.storage => downloadStorageIssue,
    DownloadIssue.invalid => downloadInvalid,
    DownloadIssue.limit => downloadLimit,
    DownloadIssue.paused => downloadPendingSelection,
    DownloadIssue.unavailable => downloadUnavailable,
    DownloadIssue.busy => downloadBusy,
    DownloadIssue.verification => downloadVerificationFailed,
    DownloadIssue.stale => downloadChanged,
  };

  String failure(DownloadFailure reason) => switch (reason) {
    DownloadFailure.unavailable => downloadUnavailable,
    DownloadFailure.changed => downloadChanged,
    DownloadFailure.network => downloadNetwork,
    DownloadFailure.content => downloadContent,
    DownloadFailure.verification => downloadVerification,
    DownloadFailure.storage => downloadStorageIssue,
  };
}
