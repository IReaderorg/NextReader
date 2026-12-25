import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/library.dart';

Future<Set<BackupSection>?> chooseBackupSections(BuildContext context) {
  final chosen = <BackupSection>{};
  return showDialog<Set<BackupSection>>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) {
        final s = context.l10n;
        return AlertDialog(
          title: Text(s.backupCustomize),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(s.backupRequiredData),
              const SizedBox(height: Space.md),
              Text(
                s.backupOptionalData,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              for (final section in BackupSection.values)
                CheckboxListTile(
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
                  title: Text(switch (section) {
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
                  }),
                ),
              Text(s.backupCustomWarning),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(
                context,
                Set<BackupSection>.unmodifiable(chosen),
              ),
              child: Text(s.backupSaveAs),
            ),
          ],
        );
      },
    ),
  );
}
