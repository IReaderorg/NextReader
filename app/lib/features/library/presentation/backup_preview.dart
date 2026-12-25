import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/library.dart';

String _noticeText(
  AppStrings strings,
  BackupNotice notice,
) => switch (notice.kind) {
  BackupNoticeKind.unmatchedHistory => strings.backupUnmatchedHistory(
    notice.count,
  ),
  BackupNoticeKind.missingOfflineText => strings.backupMissingOfflineText(
    notice.count,
  ),
  BackupNoticeKind.booksWithoutChapters => strings.backupBooksWithoutChapters(
    notice.count,
  ),
  BackupNoticeKind.skippedPages => strings.backupSkippedPages(notice.count),
  BackupNoticeKind.numericHistory => strings.backupNumericHistory(notice.count),
  BackupNoticeKind.unsupportedFields => strings.backupUnsupportedFields,
  BackupNoticeKind.excludedTrackers => strings.backupExcludedTrackers(
    notice.count,
  ),
  BackupNoticeKind.excludedThemes => strings.backupExcludedThemes(notice.count),
  BackupNoticeKind.excludedStatistics => strings.backupExcludedStatistics(
    notice.count,
  ),
  BackupNoticeKind.excludedSettings => strings.backupExcludedSettings(
    notice.count,
  ),
  BackupNoticeKind.pendingBooks => strings.backupPendingBooks(notice.count),
  BackupNoticeKind.collections => strings.backupCollections(notice.count),
  BackupNoticeKind.annotations => strings.backupAnnotations(notice.count),
  BackupNoticeKind.keepGoals => strings.backupKeepGoals,
  BackupNoticeKind.importGoals => strings.backupImportGoals,
  BackupNoticeKind.readingSessions => strings.backupReadingSessions(
    notice.count,
  ),
  BackupNoticeKind.categoryRules => strings.backupCategoryRules(notice.count),
  BackupNoticeKind.readingRules => strings.backupReadingRules(notice.count),
  BackupNoticeKind.downloads => strings.backupDownloads(notice.count),
  BackupNoticeKind.cloudStrategy => strings.backupCloudStrategy,
  BackupNoticeKind.providerLinks =>
    strings.providerRestore(strings.formatNumber(notice.count)),
};

/// Both the file picker and Google Drive require approval of the same plan.
Future<bool> showBackupPreview(
  BuildContext context,
  BackupReport report, {
  bool fromDrive = false,
  ValueChanged<ModalRoute<dynamic>>? onRoute,
}) async {
  final personal =
      report.quotes > 0 || report.reviews > 0 || report.translations > 0;
  return await showDialog<bool>(
        context: context,
        builder: (context) {
          onRoute?.call(ModalRoute.of(context)!);
          final strings = context.l10n;
          return AlertDialog(
            title: Text(
              fromDrive ? strings.backupDrivePreview : strings.backupPreview,
            ),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!personal || report.added > 0 || report.duplicates > 0) ...[
                  Text(strings.backupBooks(report.added)),
                  Text(strings.backupAlready(report.duplicates)),
                ],
                if (report.unavailable > 0)
                  Text(strings.backupUnavailable(report.unavailable)),
                if (report.quotes > 0)
                  Text(strings.backupQuotes(report.quotes)),
                if (report.reviews > 0)
                  Text(strings.backupReviews(report.reviews)),
                if (report.translations > 0)
                  Text(strings.backupTranslations(report.translations)),
                const SizedBox(height: Space.md),
                Text(strings.backupKeep),
                if (personal) ...[
                  const SizedBox(height: Space.sm),
                  Text(strings.backupNewer),
                ],
                for (final warning in report.warnings)
                  if (warning.kind != BackupNoticeKind.missingOfflineText ||
                      warning.count != report.unavailable)
                    Padding(
                      padding: const EdgeInsets.only(top: Space.sm),
                      child: Text(_noticeText(strings, warning)),
                    ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(strings.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(strings.restore),
              ),
            ],
          );
        },
      ) ??
      false;
}

/// Personal record counts describe archive contents. Older edits may have
/// been skipped during the merge, so only report actual book changes here.
String backupRestoreMessage(
  BuildContext context,
  BackupReport report, {
  String? driveFile,
}) {
  final strings = context.l10n;
  if (report.added == 0 && report.duplicates == 0) {
    return driveFile == null
        ? strings.backupRestoredSuccessfully
        : strings.backupDriveDone(driveFile);
  }
  return driveFile == null
      ? strings.backupReceipt(report.added, report.duplicates)
      : strings.backupDriveReceipt(driveFile, report.added, report.duplicates);
}
