import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../../design/command_palette.dart';
import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../settings.dart';
import '../../community/presentation/community_hub_page.dart';
import '../../downloads/presentation/downloads_page.dart';
import '../../downloads/presentation/storage_cleanup_page.dart';
import '../../speech/presentation/audio_studio_page.dart';
import '../../translation/translation.dart';
import '../../tracking/tracking.dart';
import '../../preferences/settings_page.dart';
import '../../statistics/reading_activity.dart';
import '../../statistics/presentation/reading_hub.dart';
import '../../library/domain/library.dart';
import '../../library/presentation/backup_page.dart';
import '../../library/presentation/collections_sheet.dart';
import 'diagnostics_page.dart';
import 'info_pages.dart';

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
    final strings = context.l10n;
    final activity = StatisticsScope.of(context);
    return Column(
      children: [
        HomeToolbar(strings.more),
        Expanded(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(
                  Space.lg,
                  Space.sm,
                  Space.lg,
                  96,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SettingsGroup(
                      children: [
                        SwitchListTile.adaptive(
                          secondary: const Icon(Icons.visibility_off_outlined),
                          title: Text(strings.incognitoMode),
                          subtitle: Text(strings.incognitoSummary),
                          value: settings.incognito,
                          onChanged: (v) => settings.update(incognito: v),
                        ),
                        ActionTile(
                          icon: Icons.settings_outlined,
                          title: strings.settings,
                          subtitle: strings.configurePreferences,
                          onTap: () => showSettings(
                            context,
                            settings: settings,
                            library: library,
                            onChanged: onChanged,
                          ),
                        ),
                        ActionTile(
                          icon: Icons.language_rounded,
                          title: strings.appLanguage,
                          subtitle: strings.languageName(settings.languageTag),
                          onTap: () => showLanguagePicker(
                            context,
                            selected: settings.languageTag,
                            onSelected: (tag) =>
                                settings.update(languageTag: tag),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: Space.lg),
                    SectionHeader(strings.libraryManagement),
                    SettingsGroup(
                      children: [
                        ActionTile(
                          icon: Icons.category_outlined,
                          title: strings.categories,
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
                          title: strings.downloads,
                          subtitle: 'Manage your download queue',
                          onTap: () async {
                            await showDownloads(context);
                            if (context.mounted) onChanged();
                          },
                        ),
                        ActionTile(
                          icon: Icons.cleaning_services_outlined,
                          title: 'Storage & cleanup',
                          subtitle: 'Inspect offline chapters and clean read downloads',
                          onTap: () async {
                            await showStorageCleanup(context);
                            if (context.mounted) onChanged();
                          },
                        ),
                        ActionTile(
                          icon: Icons.settings_backup_restore_rounded,
                          title: strings.backupAndRestore,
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
                    SettingsGroup(
                      children: [
                        if (activity != null)
                          ActionTile(
                            icon: Icons.insights_outlined,
                            title: strings.readingHub,
                            subtitle: strings.readingActivity,
                            onTap: () => showReadingHub(
                              context,
                              repository: activity.clock,
                            ),
                          ),
                        ActionTile(
                          icon: Icons.groups_outlined,
                          title: 'Community Hub',
                          subtitle: 'Leaderboards, stories, art gallery, Feature Store & Spirit Stones',
                          onTap: () => showCommunityHubPage(context),
                        ),
                        if (trackingSupported)
                          ActionTile(
                            icon: Icons.sync_outlined,
                            title: strings.tracking,
                            subtitle: 'Manage connected accounts',
                            onTap: () => showTrackingSettings(context),
                          ),
                        ActionTile(
                          icon: Icons.translate_rounded,
                          title: strings.readingRuleTitle,
                          subtitle:
                              '${strings.textReplacement} · ${strings.glossary}',
                          onTap: () => showTranslationSettings(context),
                        ),
                        ActionTile(
                          icon: Icons.graphic_eq_rounded,
                          title: 'Audio Studio',
                          subtitle:
                              'Piper, Kokoro / OpenAI, Coqui & Gradio TTS',
                          onTap: () => showAudioStudio(context),
                        ),
                      ],
                    ),
                    const SizedBox(height: Space.lg),
                    const SectionHeader('Information and support'),
                    SettingsGroup(
                      children: [
                        ActionTile(
                          icon: Icons.monitor_heart_outlined,
                          title: 'Diagnostics',
                          subtitle:
                              'Runtime, library health and copyable report',
                          onTap: () => Navigator.push<void>(
                            context,
                            MaterialPageRoute(
                              builder: (_) => DiagnosticsPage(library: library),
                            ),
                          ),
                        ),
                        ActionTile(
                          icon: Icons.keyboard_rounded,
                          title: 'Keyboard shortcuts',
                          subtitle: 'Ctrl+K command palette · Ctrl+1..5 tabs',
                          onTap: () => showKeyboardShortcutsDialog(context),
                        ),
                        ActionTile(
                          icon: Icons.help_outline_rounded,
                          title: 'Help & FAQ',
                          subtitle:
                              'WASM sources, backups, translation and speech',
                          onTap: () => Navigator.push<void>(
                            context,
                            MaterialPageRoute(builder: (_) => const HelpPage()),
                          ),
                        ),
                        ActionTile(
                          icon: Icons.info_outline_rounded,
                          title: strings.about,
                          subtitle:
                              'NextReader ${AboutPage.appVersion} · Changelog & licenses',
                          onTap: () => Navigator.push<void>(
                            context,
                            MaterialPageRoute(
                              builder: (_) => const AboutPage(),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
