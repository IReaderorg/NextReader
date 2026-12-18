import 'package:material_ui/material_ui.dart';

import '../../design/controls.dart';
import '../../design/navigation.dart';
import '../../design/theme.dart';
import '../../l10n/app_strings.dart';
import '../../settings.dart';
import '../downloads/download_services.dart';
import '../downloads/presentation/downloads_page.dart';
import '../downloads/presentation/storage_cleanup_page.dart';
import '../library/domain/library.dart';
import '../library/presentation/backup_page.dart';
import '../sources/presentation/sources_page.dart';
import '../sources/repositories.dart';
import '../speech/presentation/audio_studio_page.dart';
import '../statistics/presentation/reading_hub.dart';
import '../statistics/reading_activity.dart';
import '../storage/presentation/sync_backup_page.dart';
import '../tracking/tracking.dart';
import '../translation/translation.dart';
import 'presentation/preference_pages.dart';

Future<void> showSettings(
  BuildContext context, {
  required ReadingPreferences settings,
  required LibraryRepository library,
  required VoidCallback onChanged,
}) => openPreferencePage(
  context,
  settings,
  title: (s) => s.settings,
  content: (context) {
    final strings = context.l10n;
    final activity = StatisticsScope.of(context);
    final downloads = context
        .getInheritedWidgetOfExactType<DownloadScope>()
        ?.downloads;
    return [
      SectionHeader(strings.appearanceTheme),
      SettingsGroup(
        children: [
          ActionTile(
            icon: Icons.palette_outlined,
            title: strings.appearance,
            subtitle: '${strings.theme} · ${strings.appLanguage}',
            onTap: () => showAppearancePreferences(context, settings),
          ),
        ],
      ),
      const SizedBox(height: Space.lg),
      SectionHeader(strings.readingExperience),
      SettingsGroup(
        children: [
          ActionTile(
            icon: Icons.chrome_reader_mode_outlined,
            title: strings.reader,
            subtitle: '${strings.typography} · ${strings.display}',
            onTap: () => showReaderPreferences(context, settings),
          ),
          ActionTile(
            icon: Icons.translate_rounded,
            title: strings.translation,
            subtitle: '${strings.textReplacement} · ${strings.glossary}',
            onTap: () => showTranslationSettings(context),
          ),
          ActionTile(
            icon: Icons.graphic_eq_rounded,
            title: 'Audio & Voice Studio',
            subtitle: 'Piper, Kokoro / OpenAI, Coqui & Gradio TTS',
            onTap: () => showAudioStudio(context),
          ),
        ],
      ),
      const SizedBox(height: Space.lg),
      SectionHeader(strings.libraryManagement),
      SettingsGroup(
        children: [
          ActionTile(
            icon: Icons.library_books_outlined,
            title: strings.library,
            subtitle: '${strings.layout} · ${strings.categories}',
            onTap: () =>
                showLibraryPreferences(context, settings, library, onChanged),
          ),
          if (downloads != null) ...[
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
              title: 'Storage & cleanup',
              subtitle: 'Inspect offline chapters and clean read downloads',
              onTap: () async {
                await showStorageCleanup(context);
                if (context.mounted) onChanged();
              },
            ),
          ],
          if (trackingSupported)
            ActionTile(
              icon: Icons.sync_outlined,
              title: strings.tracking,
              subtitle: 'Sync reading progress with AniList & MAL',
              onTap: () => showTrackingSettings(context),
            ),
        ],
      ),
      const SizedBox(height: Space.lg),
      SectionHeader(strings.dataBackup),
      SettingsGroup(
        children: [
          ActionTile(
            icon: Icons.cloud_sync_outlined,
            title: 'Sync & Cloud Backup',
            subtitle: 'Supabase configuration & automatic local backups',
            onTap: () => showSyncAndBackupConfig(
              context,
              library: library,
              onChanged: onChanged,
            ),
          ),
          ActionTile(
            icon: Icons.wifi_rounded,
            title: 'WiFi Sync',
            subtitle: 'Access your NextReader server across your local network',
            onTap: () => showSyncAndBackupConfig(
              context,
              library: library,
              onChanged: onChanged,
              focusWifi: true,
            ),
          ),
          ActionTile(
            icon: Icons.settings_backup_restore_rounded,
            title: strings.backupAndRestore,
            subtitle: strings.saveLibrary,
            onTap: () => Navigator.push<void>(
              context,
              MaterialPageRoute(
                builder: (_) =>
                    BackupPage(library: library, onChanged: onChanged),
              ),
            ),
          ),
        ],
      ),
      if (downloads != null) ...[
        const SizedBox(height: Space.lg),
        SectionHeader(strings.extensionsSources),
        SettingsGroup(
          children: [
            ActionTile(
              icon: Icons.dns_outlined,
              title: 'Repositories',
              subtitle: 'Manage external WASM source repositories',
              onTap: () => showRepositories(context),
            ),
            ActionTile(
              icon: Icons.extension_outlined,
              title: strings.extensions,
              onTap: () => Navigator.push<void>(
                context,
                MaterialPageRoute(
                  builder: (context) => Scaffold(
                    appBar: AppBar(title: Text(context.l10n.extensions)),
                    body: SourcesPage(
                      discover: false,
                      onSave: (source, details, chapters) async {
                        await downloads.save(source, details, chapters);
                        if (context.mounted) onChanged();
                      },
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
      const SizedBox(height: Space.lg),
      SectionHeader(strings.privacy),
      SettingsGroup(
        children: [
          ActionTile(
            icon: Icons.security_outlined,
            title: strings.securityPrivacy,
            onTap: () => showPrivacyPreferences(context, settings),
          ),
          if (activity != null)
            ActionTile(
              icon: Icons.insights_outlined,
              title: strings.readingHub,
              subtitle: strings.readingActivity,
              onTap: () => showReadingHub(context, repository: activity.clock),
            ),
        ],
      ),
    ];
  },
);
