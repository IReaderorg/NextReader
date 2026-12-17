import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../domain/library.dart';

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

  Future<void> _run({required bool restore}) async {
    if (busy) return;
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
        final saved = await widget.library.backup();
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
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Backup and restore')),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ListView(
            padding: Space.sheet,
            children: [
              if (busy && !reviewing) const LinearProgressIndicator(),
              ActionTile(
                icon: Icons.backup_outlined,
                title: 'Create backup',
                subtitle: 'Save this library, offline chapters, progress, bookmarks and categories in a NextReader file.',
                onTap: busy ? null : () => _run(restore: false),
              ),
              ActionTile(
                icon: Icons.restore_rounded,
                title: 'Restore backup',
                subtitle: 'Choose an IReader backup or a NextReader .nrb file to review.',
                onTap: busy ? null : () => _run(restore: true),
              ),
              const Divider(),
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
  );
}
