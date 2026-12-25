import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../../design/command_palette.dart';
import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../settings.dart';
import '../../community/presentation/community_hub_page.dart';
import '../../community/presentation/leaderboard_profile_page.dart';
import '../../downloads/download_actions.dart';
import '../../plugins/plugin_scope.dart';
import '../../video/presentation/video_player_page.dart';
import '../../plugins/presentation/plugins_page.dart';
import '../../speech/presentation/audio_studio_page.dart';
import '../../translation/translation.dart';
import '../../tracking/tracking.dart';
import '../../preferences/settings_page.dart';
import '../../preferences/presentation/reader_controls.dart'
    show savePreference;
import '../../statistics/reading_activity.dart';
import '../../statistics/presentation/reading_hub.dart';
import '../../library/domain/library.dart';
import '../../library/presentation/backup_page.dart';
import '../../library/presentation/collections_sheet.dart';
import 'diagnostics_page.dart';
export 'diagnostics_page.dart' show DiagnosticsPage;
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
              child: ListView(
                padding: const EdgeInsets.fromLTRB(
                  Space.lg,
                  Space.sm,
                  Space.lg,
                  Space.section,
                ),
                children: [
                  const Center(child: BrandMark(size: 64)),
                  const SizedBox(height: Space.lg),
                  SettingsGroup(
                    children: [
                      ListenableBuilder(
                        listenable: settings,
                        builder: (context, _) {
                          final colors = Theme.of(context).colorScheme;
                          return SwitchListTile(
                            secondary: CircleAvatar(
                              backgroundColor: settings.incognito
                                  ? colors.primary
                                  : colors.surfaceContainerHighest,
                              foregroundColor: settings.incognito
                                  ? colors.onPrimary
                                  : colors.onSurfaceVariant,
                              child: const Icon(Icons.visibility_off_outlined),
                            ),
                            title: Text(strings.incognitoMode),
                            subtitle: Text(strings.incognitoSummary),
                            value: settings.incognito,
                            onChanged: (v) => savePreference(
                              context,
                              () => settings.update(incognito: v),
                            ),
                          );
                        },
                      ),
                      ActionTile(
                        icon: Icons.account_circle_outlined,
                        title: strings.profile,
                        onTap: () =>
                            showCloudProfilePage(context, library: library),
                      ),
                      ActionTile(
                        icon: Icons.groups_outlined,
                        title: strings.communityHub,
                        subtitle: strings.communityHubBrowse,
                        onTap: () =>
                            showCommunityHubPage(context, library: library),
                      ),
                      ActionTile(
                        icon: Icons.video_library_outlined,
                        title: strings.videoPlayer,
                        subtitle: strings.videoLocal,
                        onTap: () => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => const VideoPlayerPage.local(),
                          ),
                        ),
                      ),
                      if (PluginScope.controllerOf(context) case final plugins?)
                        ActionTile(
                          icon: Icons.extension_outlined,
                          title: strings.pluginTitle,
                          subtitle: strings.pluginSubtitle,
                          onTap: () => showPlugins(context, plugins),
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
                          onDiagnostics: () => Navigator.push<void>(
                            context,
                            MaterialPageRoute(
                              builder: (_) => DiagnosticsPage(library: library),
                            ),
                          ),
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
                        subtitle: strings.storageHubCategoriesHint,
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
                        subtitle: strings.downloadQueue,
                        onTap: () async {
                          await showDownloads(context);
                          if (context.mounted) onChanged();
                        },
                      ),
                      ActionTile(
                        icon: Icons.cleaning_services_outlined,
                        title: strings.appHomeStorage,
                        subtitle: strings.appHomeStorageHint,
                        onTap: () async {
                          await showStorageCleanup(
                            context,
                            onDiagnostics: () => Navigator.push<void>(
                              context,
                              MaterialPageRoute(
                                builder: (_) =>
                                    DiagnosticsPage(library: library),
                              ),
                            ),
                          );
                          if (context.mounted) onChanged();
                        },
                      ),
                      ActionTile(
                        icon: Icons.settings_backup_restore_rounded,
                        title: strings.backupAndRestore,
                        subtitle: strings.saveLibrary,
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
                      if (trackingSupported)
                        ActionTile(
                          icon: Icons.sync_outlined,
                          title: strings.tracking,
                          subtitle: strings.trackerConnectedAccounts,
                          onTap: () => showTrackingSettings(context),
                        ),
                      ActionTile(
                        icon: Icons.translate_rounded,
                        title: strings.readingRuleTitle,
                        subtitle: strings.communityPair(
                          strings.readingRuleReplacements,
                          strings.glossary,
                        ),
                        onTap: () => showTranslationSettings(context),
                      ),
                      ActionTile(
                        icon: Icons.graphic_eq_rounded,
                        title: strings.appHomeStudio,
                        subtitle: strings.appHomeStudioHint,
                        onTap: () => showAudioStudio(context),
                      ),
                    ],
                  ),
                  const SizedBox(height: Space.lg),
                  SectionHeader(strings.diagnosticsSupport),
                  SettingsGroup(
                    children: [
                      ActionTile(
                        icon: Icons.monitor_heart_outlined,
                        title: strings.diagnosticsTitle,
                        subtitle: strings.diagnosticsHint,
                        onTap: () => Navigator.push<void>(
                          context,
                          MaterialPageRoute(
                            builder: (_) => DiagnosticsPage(library: library),
                          ),
                        ),
                      ),
                      ActionTile(
                        icon: Icons.keyboard_rounded,
                        title: strings.diagnosticsShortcuts,
                        subtitle: strings.diagnosticsShortcutsHint,
                        onTap: () => showKeyboardShortcutsDialog(context),
                      ),
                      ActionTile(
                        icon: Icons.help_outline_rounded,
                        title: strings.diagnosticsHelp,
                        subtitle: strings.diagnosticsHelpHint,
                        onTap: () => Navigator.push<void>(
                          context,
                          MaterialPageRoute(builder: (_) => const HelpPage()),
                        ),
                      ),
                      ActionTile(
                        icon: Icons.info_outline_rounded,
                        title: strings.about,
                        subtitle: strings.diagnosticsAbout(
                          AboutPage.appVersion,
                        ),
                        onTap: () => Navigator.push<void>(
                          context,
                          MaterialPageRoute(builder: (_) => const AboutPage()),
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
