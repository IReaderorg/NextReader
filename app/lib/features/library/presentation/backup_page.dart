import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../domain/library.dart';
import '../../../l10n/app_strings.dart';
import '../../storage/domain/destination.dart';
import '../../storage/storage_scope.dart';

class BackupPage extends StatefulWidget {
  const BackupPage({super.key, required this.library, required this.onChanged});
  final BackupRepository library;
  final VoidCallback onChanged;
  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  bool busy = false;
  bool reviewing = false;
  Future<bool> _approve(BackupReport report) async {
    if (!mounted) return false;
    setState(() => reviewing = true);
    try {
      return await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('Review backup'),
              scrollable: true,
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${report.added} ${report.added == 1 ? 'book' : 'books'} to add',
                  ),
                  Text('${report.duplicates} already in your library'),
                  if (report.unavailable > 0)
                    Text(
                      '${report.unavailable} ${report.unavailable == 1 ? 'chapter has' : 'chapters have'} no offline text.',
                    ),
                  const SizedBox(height: Space.md),
                  const Text(
                    'Existing books stay unchanged. No extensions will be installed.',
                  ),
                  for (final warning in report.warnings)
                    Padding(
                      padding: const EdgeInsets.only(top: Space.sm),
                      child: Text(warning),
                    ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Restore'),
                ),
              ],
            ),
          ) ??
          false;
    } finally {
      if (mounted) setState(() => reviewing = false);
    }
  }

  Future<void> _folder(BackupDestination storage) async {
    if (busy) return;
    final strings = context.l10n;
    final choose = await showModalBottomSheet<bool>(
      context: context,
      useSafeArea: true,
      builder: (context) => SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ActionTile(
              icon: Icons.folder_open_outlined,
              title: strings.selectFolder,
              onTap: () => Navigator.pop(context, true),
            ),
            ActionTile(
              icon: Icons.lock_outline,
              title: strings.useAppStorage,
              onTap: () => Navigator.pop(context, false),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choose == null) return;
    setState(() => busy = true);
    try {
      if (choose) {
        await storage.chooseFolder();
      } else {
        await storage.useAppStorage();
      }
    } catch (_) {
      if (mounted) {
        notify(
          context,
          'Could not change the backup folder. Try a writable folder.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _run({required bool restore, bool saveAs = false}) async {
    if (busy) return;
    final storage = StorageScope.of(context);
    setState(() => busy = true);
    try {
      if (restore) {
        final report = await widget.library.restore(_approve);
        if (report != null) {
          widget.onChanged();
          if (mounted) {
            notify(
              context,
              'Restored ${report.added} ${report.added == 1 ? 'book' : 'books'}. Skipped ${report.duplicates} duplicates.',
            );
          }
        }
      } else {
        final archive = widget.library;
        bool saved;
        if (!saveAs &&
            storage != null &&
            storage.label != null &&
            archive is BackupArchive) {
          await storage.write(await (archive as BackupArchive).backupBytes());
          saved = true;
        } else {
          saved = await widget.library.backup();
        }
        if (saved && mounted) notify(context, 'Backup saved.');
      }
    } catch (_) {
      if (mounted) {
        notify(
          context,
          restore
              ? 'Couldn’t restore this backup. Choose an intact IReader or NextReader backup up to 128 MiB.'
              : 'Couldn’t save the backup. Check file access and available space.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final storage = StorageScope.of(context);
    final folders =
        storage != null &&
        storage.canChooseFolder &&
        widget.library is BackupArchive;
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.backupAndRestore)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: SingleChildScrollView(
              padding: Space.sheet,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (busy && !reviewing) const LinearProgressIndicator(),
                  if (folders)
                    ActionTile(
                      icon: Icons.folder_outlined,
                      title: 'Backup folder',
                      subtitle:
                          storage.label ?? 'Ask where to save each backup',
                      onTap: busy ? null : () => _folder(storage),
                    ),
                  ActionTile(
                    icon: Icons.backup_outlined,
                    title: context.l10n.createBackup,
                    subtitle: 'Save this library, offline chapters, progress, bookmarks and categories in a NextReader file.',
                    onTap: busy ? null : () => _run(restore: false),
                  ),
                  if (folders && storage.label != null)
                    ActionTile(
                      icon: Icons.save_as_outlined,
                      title: 'Save backup as…',
                      onTap: busy
                          ? null
                          : () => _run(restore: false, saveAs: true),
                    ),
                  ActionTile(
                    icon: Icons.restore_rounded,
                    title: context.l10n.restoreBackup,
                    subtitle: 'Choose an IReader backup or a NextReader .nrb file to review.',
                    onTap: busy ? null : () => _run(restore: true),
                  ),
                  const SizedBox(height: Space.lg),
                  const SectionHeader(
                    'Local folders & formats',
                    icon: Icons.folder_special_outlined,
                  ),
                  SettingsGroup(
                    children: [
                      const ListTile(
                        leading: Icon(Icons.inventory_2_outlined),
                        title: Text('Library storage'),
                        subtitle: Text(
                          'Private app SQLite database (offline chapters, progress & annotations)',
                        ),
                      ),
                      if (!folders)
                        ListTile(
                          leading: const Icon(Icons.folder_outlined),
                          title: const Text('Backup destination'),
                          subtitle: Text(
                            storage?.label ??
                                'Browser download / private app storage',
                          ),
                        ),
                      const Padding(
                        padding: EdgeInsets.fromLTRB(
                          Space.lg,
                          Space.xs,
                          Space.lg,
                          Space.md,
                        ),
                        child: Wrap(
                          spacing: Space.xs,
                          runSpacing: Space.xs,
                          children: [
                            Chip(label: Text('EPUB import/export')),
                            Chip(label: Text('TXT / Markdown')),
                            Chip(label: Text('Text PDF ≤ 32 MiB')),
                            Chip(label: Text('NextReader .nrb')),
                            Chip(label: Text('IReader legacy backup')),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: Space.md),
                  Padding(
                    padding: const EdgeInsets.all(Space.lg),
                    child: Text(
                      'The backup contains readable, unencrypted books and reading history. Keep it in a private location. Source packages and account credentials are excluded.',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
