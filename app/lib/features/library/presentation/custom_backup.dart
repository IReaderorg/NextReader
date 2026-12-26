import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/library.dart';
import 'backup_review_dialog.dart';

String backupSectionLabel(AppStrings s, BackupSection section) =>
    switch (section) {
      BackupSection.covers => s.cloudCovers,
      BackupSection.categories => s.backupOptionCategories,
      BackupSection.annotations => s.backupOptionAnnotations,
      BackupSection.translations => s.backupOptionTranslations,
      BackupSection.reviews => s.backupOptionReviews,
      BackupSection.quotes => s.backupOptionQuotes,
      BackupSection.readingRules => s.backupOptionRules,
      BackupSection.statistics => s.backupOptionStatistics,
      BackupSection.downloads => s.backupOptionDownloads,
      BackupSection.cloud => s.backupOptionCloud,
    };

Future<Set<BackupSection>?> chooseBackupSections(
  BuildContext context, {
  Set<BackupSection> initial = const {},
  ValueChanged<ModalRoute<dynamic>>? onRoute,
}) {
  final chosen = {...initial};
  const priority = [
    BackupSection.annotations,
    BackupSection.statistics,
    BackupSection.covers,
    BackupSection.cloud,
  ];
  final options = [
    ...priority,
    for (final section in BackupSection.values)
      if (!priority.contains(section)) section,
  ];
  return showDialog<Set<BackupSection>>(
    context: context,
    builder: (context) {
      onRoute?.call(ModalRoute.of(context)!);
      final s = context.l10n;
      final summary = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              s.backupNrb,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          const SizedBox(height: Space.xs),
          Text(s.backupCustomWarning),
          const SizedBox(height: Space.sm),
          Text(s.bookFlowSaveNewFile),
          const Divider(height: Space.section),
          Text(s.backupRequiredData),
          const SizedBox(height: Space.sm),
          Text(s.mediaBackupIncluded),
          const SizedBox(height: Space.sm),
          Text(s.bookFlowBackupCloudScope),
          const Divider(height: Space.section),
          Semantics(
            header: true,
            child: Text(
              s.backupOptionalData,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
        ],
      );
      return StatefulBuilder(
        builder: (context, update) => BackupReviewDialog(
          title: s.backupCustomize,
          action: s.backupSaveAs,
          onAccept: () =>
              Navigator.pop(context, Set<BackupSection>.unmodifiable(chosen)),
          itemCount: 2 + options.length,
          itemBuilder: (context, index) {
            if (index == 0) return summary;
            if (index == 1) {
              final all = chosen.length == options.length;
              return Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: Space.sm,
                children: [
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      s.libraryCareOptional(
                        s.formatNumber(chosen.length),
                        s.formatNumber(options.length),
                      ),
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ),
                  TextButton(
                    onPressed: () => update(() {
                      if (all) {
                        chosen.clear();
                      } else {
                        chosen.addAll(options);
                      }
                    }),
                    child: Text(all ? s.deselectAll : s.selectAll),
                  ),
                ],
              );
            }
            final section = options[index - 2];
            return CheckboxListTile(
              key: ValueKey(section),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: chosen.contains(section),
              onChanged: (value) => update(() {
                if (value == true) {
                  chosen.add(section);
                } else {
                  chosen.remove(section);
                }
              }),
              title: Text(backupSectionLabel(s, section)),
              subtitle: section == BackupSection.covers
                  ? Text(s.cloudManualCovers)
                  : null,
            );
          },
        ),
      );
    },
  );
}
