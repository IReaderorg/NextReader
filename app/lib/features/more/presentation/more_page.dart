import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../settings.dart';
import '../../downloads/presentation/downloads_page.dart';
import '../../library/domain/library.dart';
import '../../library/presentation/backup_page.dart';
import '../../library/presentation/collections_sheet.dart';

class MorePage extends StatelessWidget {
  const MorePage({
    super.key,
    required this.library,
    required this.settings,
    required this.onChanged,
  });
  final LibraryRepository library;
  final ReadingPreferences settings;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        const HomeToolbar('More'),
        Expanded(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding: const EdgeInsets.symmetric(
                  horizontal: Space.lg,
                  vertical: Space.sm,
                ),
                children: [
                  SettingsGroup(
                    children: [
                      SwitchListTile.adaptive(
                        secondary: const Icon(Icons.visibility_off_outlined),
                        title: const Text('Incognito mode'),
                        subtitle: const Text('Pause reading history'),
                        value: settings.incognito,
                        onChanged: (v) => settings.update(incognito: v),
                      ),
                      ActionTile(
                        icon: Icons.settings_outlined,
                        title: 'Settings',
                        subtitle: 'Configure app preferences',
                        onTap: () => sheet<void>(
                          context,
                          PreferencesSheet(settings: settings),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: Space.lg),
                  const SectionHeader('Library Management'),
                  SettingsGroup(
                    children: [
                      ActionTile(
                        icon: Icons.category_outlined,
                        title: 'Categories',
                        subtitle: 'Organize your library',
                        onTap: () async {
                          await sheet<Collection>(
                            context,
                            CollectionsSheet(library: library),
                          );
                          if (context.mounted) onChanged();
                        },
                      ),
                      ActionTile(
                        icon: Icons.download_outlined,
                        title: 'Downloads',
                        subtitle: 'Manage your download queue',
                        onTap: () async {
                          await showDownloads(context);
                          if (context.mounted) onChanged();
                        },
                      ),
                      if (!kIsWeb)
                        ActionTile(
                          icon: Icons.settings_backup_restore_rounded,
                          title: 'Backup and restore',
                          subtitle: 'Save your library or restore a backup',
                          onTap: () => Navigator.push<void>(
                            context,
                            MaterialPageRoute(
                              builder: (_) => BackupPage(
                                library: library,
                                onChanged: onChanged,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: Space.lg),
                  const SectionHeader('Information and support'),
                  SettingsGroup(
                    children: [
                      ActionTile(
                        icon: Icons.info_outline_rounded,
                        title: 'About',
                        subtitle: 'NextReader',
                        onTap: () => showAboutDialog(
                          context: context,
                          applicationName: 'NextReader',
                          applicationIcon: const BrandMark(size: 48),
                          children: [
                            const Text(
                              'Built on IReader with Flutter and Rust.',
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
