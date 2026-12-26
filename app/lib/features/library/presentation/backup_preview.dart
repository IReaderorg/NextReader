import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/library.dart';
import 'backup_review_dialog.dart';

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
  BackupNoticeKind.providerLinks => strings.providerRestore(
    strings.formatNumber(notice.count),
  ),
  BackupNoticeKind.savedMedia => strings.mediaBackupTitles(
    strings.formatNumber(notice.count),
  ),
  BackupNoticeKind.existingMedia => strings.mediaBackupLocal(
    strings.formatNumber(notice.count),
  ),
  BackupNoticeKind.illustratedResume => strings.mediaBackupResumes(
    strings.formatNumber(notice.count),
  ),
  BackupNoticeKind.illustratedBookmarks => strings.mediaBackupMarks(
    strings.formatNumber(notice.count),
  ),
};

bool _isWarning(BackupNotice notice) => switch (notice.kind) {
  BackupNoticeKind.unmatchedHistory ||
  BackupNoticeKind.missingOfflineText ||
  BackupNoticeKind.booksWithoutChapters ||
  BackupNoticeKind.skippedPages ||
  BackupNoticeKind.numericHistory ||
  BackupNoticeKind.pendingBooks ||
  BackupNoticeKind.unsupportedFields ||
  BackupNoticeKind.excludedTrackers ||
  BackupNoticeKind.excludedThemes ||
  BackupNoticeKind.excludedStatistics ||
  BackupNoticeKind.excludedSettings => true,
  _ => false,
};

class _ReviewLine extends StatelessWidget {
  const _ReviewLine(this.text, this.icon, {this.warning = false});

  final String text;
  final IconData icon;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      container: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.xs),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              icon,
              size: 20,
              color: warning
                  ? theme.colorScheme.error
                  : theme.colorScheme.primary,
            ),
            const SizedBox(width: Space.sm),
            Expanded(child: Text(text, style: theme.textTheme.bodyLarge)),
          ],
        ),
      ),
    );
  }
}

/// Both the file picker and Google Drive require approval of the same plan.
Future<bool> showBackupPreview(
  BuildContext context,
  BackupReport report, {
  bool fromDrive = false,
  ValueChanged<ModalRoute<dynamic>>? onRoute,
}) async {
  final personal =
      report.quotes > 0 || report.reviews > 0 || report.translations > 0;
  final mediaOnly =
      report.added == 0 &&
      report.duplicates == 0 &&
      report.warnings.any(
        (w) =>
            w.kind == BackupNoticeKind.savedMedia ||
            w.kind == BackupNoticeKind.existingMedia,
      );
  final snapshot = List<BackupNotice>.unmodifiable(report.warnings);
  final details = [
    for (final warning in snapshot)
      if (warning.kind != BackupNoticeKind.missingOfflineText ||
          warning.count != report.unavailable)
        warning,
  ];
  final warnings = details.where(_isWarning).toList(growable: false);
  final notices = details
      .where((item) => !_isWarning(item))
      .toList(growable: false);
  final warningCount = warnings.length + (report.unavailable > 0 ? 1 : 0);
  final summary = warningCount == 0 ? 0 : warnings.length + 1;
  final approved = await showDialog<bool>(
    context: context,
    builder: (context) {
      final route = ModalRoute.of(context)!;
      onRoute?.call(route);
      final strings = context.l10n;
      return BackupReviewDialog(
        key: ObjectKey(snapshot),
        title: fromDrive ? strings.backupDrivePreview : strings.backupPreview,
        action: strings.restore,
        onAccept: () {
          if (context.mounted && route.isCurrent) Navigator.pop(context, true);
        },
        itemCount: summary + 1 + notices.length,
        itemBuilder: (context, index) {
          if (index == 0 && warningCount > 0) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    strings.libraryCareRestoreWarnings(warningCount),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                if (report.unavailable > 0)
                  _ReviewLine(
                    strings.backupUnavailable(report.unavailable),
                    Icons.cloud_off_outlined,
                    warning: true,
                  ),
              ],
            );
          }
          if (index != summary) {
            final warning = index < summary;
            final item = warning
                ? warnings[index - 1]
                : notices[index - summary - 1];
            return _ReviewLine(
              _noticeText(strings, item),
              warning
                  ? Icons.warning_amber_rounded
                  : Icons.info_outline_rounded,
              warning: warning,
            );
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (warningCount > 0) const Divider(height: Space.section),
              if (!mediaOnly &&
                  (!personal || report.added > 0 || report.duplicates > 0)) ...[
                _ReviewLine(
                  strings.backupBooks(report.added),
                  Icons.library_add_outlined,
                ),
                _ReviewLine(
                  strings.backupAlready(report.duplicates),
                  Icons.library_books_outlined,
                ),
              ],
              if (report.quotes > 0)
                _ReviewLine(
                  strings.backupQuotes(report.quotes),
                  Icons.format_quote_rounded,
                ),
              if (report.reviews > 0)
                _ReviewLine(
                  strings.backupReviews(report.reviews),
                  Icons.reviews_outlined,
                ),
              if (report.translations > 0)
                _ReviewLine(
                  strings.backupTranslations(report.translations),
                  Icons.translate_rounded,
                ),
              const SizedBox(height: Space.md),
              Card.outlined(
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.all(Space.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(strings.backupKeep),
                      if (personal) ...[
                        const SizedBox(height: Space.sm),
                        Text(strings.backupNewer),
                      ],
                    ],
                  ),
                ),
              ),
              if (notices.isNotEmpty) ...[
                const SizedBox(height: Space.lg),
                Semantics(
                  header: true,
                  child: Text(
                    strings.libraryCareNotices(
                      strings.formatNumber(notices.length),
                    ),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            ],
          );
        },
      );
    },
  );
  if (approved != true ||
      !context.mounted ||
      snapshot.length != report.warnings.length) {
    return false;
  }
  for (var i = 0; i < snapshot.length; i++) {
    if (snapshot[i] != report.warnings[i]) return false;
  }
  return true;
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
