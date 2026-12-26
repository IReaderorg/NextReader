import '../domain/downloads.dart';

/// Shared error boundary for queue and storage calls on both transports.
Future<T> checkedDownload<T>(Future<T> Function() operation) async {
  try {
    return await operation();
  } on DownloadException {
    rethrow;
  } catch (error, stack) {
    final code = error.toString();
    final issue = code == 'categoryRule.conflict' || code == 'downloads.changed'
        ? DownloadIssue.stale
        : code == 'categoryRule.full'
        ? DownloadIssue.limit
        : code == 'cover.unavailable'
        ? DownloadIssue.unavailable
        : code.startsWith('downloads.')
        ? DownloadIssue.values.asNameMap()[code.substring('downloads.'.length)]
        : null;
    Error.throwWithStackTrace(
      DownloadException(issue ?? DownloadIssue.storage),
      stack,
    );
  }
}
