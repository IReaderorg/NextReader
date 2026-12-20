import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../domain/library.dart';
import '../../../l10n/app_strings.dart';
import '../../storage/domain/destination.dart';
import '../../storage/storage_scope.dart';
import 'backup_preview.dart';

class BackupPage extends StatelessWidget {
  const BackupPage({super.key, required this.library, required this.onChanged});
  final BackupRepository library;
  final VoidCallback onChanged;

  // Keep the result with the review. Otherwise a later route can inherit
  // the message and cover its first actions after a quick return.
  @override
  Widget build(BuildContext context) =>
      ScaffoldMessenger(child: _BackupView(library, onChanged));
}

class _BackupView extends StatefulWidget {
  const _BackupView(this.library, this.onChanged);
  final BackupRepository library;
  final VoidCallback onChanged;

  @override
  State<_BackupView> createState() => _BackupPageState();
}

class _BackupPageState extends State<_BackupView> {
  bool busy = false;
  bool reviewing = false;
  Future<bool> _approve(BackupReport report) async {
    if (!mounted) return false;
    setState(() => reviewing = true);
    try {
      return await showBackupPreview(context, report);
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
        notify(context, context.l10n.backupFolderFailed);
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
            notify(context, backupRestoreMessage(context, report));
          }
        }
      } else {
        final archive = widget.library;
        bool saved;
        if (!saveAs &&
            storage != null &&
            storage.label != null &&
            archive is BackupArchive) {
          await storage.write(archive as BackupArchive);
          saved = true;
        } else {
          saved = await widget.library.backup();
        }
        if (saved && mounted) notify(context, context.l10n.backupSaved);
      }
    } catch (error) {
      if (mounted) {
        final strings = context.l10n;
        notify(context, switch (error) {
          RestoreIssue.stale => strings.backupPreviewChanged,
          RestoreIssue.limit => strings.backupPreviewLimit,
          _ => restore ? strings.backupRestoreFailed : strings.backupSaveFailed,
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final storage = StorageScope.of(context);
    final folders =
        storage != null &&
        storage.canChooseFolder &&
        widget.library is BackupArchive;
    return Scaffold(
      appBar: AppBar(title: Text(strings.backupAndRestore)),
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
                      title: strings.backupFolder,
                      subtitle: storage.label ?? strings.backupAskFolder,
                      onTap: busy ? null : () => _folder(storage),
                    ),
                  ActionTile(
                    icon: Icons.backup_outlined,
                    title: strings.createBackup,
                    subtitle: strings.backupContents,
                    onTap: busy ? null : () => _run(restore: false),
                  ),
                  if (folders && storage.label != null)
                    ActionTile(
                      icon: Icons.save_as_outlined,
                      title: strings.backupSaveAs,
                      onTap: busy
                          ? null
                          : () => _run(restore: false, saveAs: true),
                    ),
                  ActionTile(
                    icon: Icons.restore_rounded,
                    title: strings.restoreBackup,
                    subtitle: strings.backupSelect,
                    onTap: busy ? null : () => _run(restore: true),
                  ),
                  const SizedBox(height: Space.lg),
                  SectionHeader(
                    strings.backupFoldersFormats,
                    icon: Icons.folder_special_outlined,
                  ),
                  SettingsGroup(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.inventory_2_outlined),
                        title: Text(strings.backupLibraryStorage),
                        subtitle: Text(strings.backupDatabase),
                      ),
                      if (!folders)
                        ListTile(
                          leading: const Icon(Icons.folder_outlined),
                          title: Text(strings.backupDestination),
                          subtitle: Text(
                            storage?.label ?? strings.backupFallback,
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          Space.lg,
                          Space.xs,
                          Space.lg,
                          Space.md,
                        ),
                        child: Wrap(
                          spacing: Space.xs,
                          runSpacing: Space.xs,
                          children: [
                            Chip(label: Text(strings.backupEpub)),
                            Chip(label: Text(strings.backupMarkdown)),
                            Chip(label: Text(strings.backupPdf)),
                            Chip(label: Text(strings.backupNrb)),
                            Chip(label: Text(strings.backupLegacy)),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: Space.md),
                  Padding(
                    padding: const EdgeInsets.all(Space.lg),
                    child: Text(
                      strings.backupPrivacy,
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
