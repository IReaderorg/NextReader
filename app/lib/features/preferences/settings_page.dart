import 'package:material_ui/material_ui.dart';

import '../../design/controls.dart';
import '../../design/navigation.dart';
import '../../design/theme.dart';
import '../../l10n/app_strings.dart';
import '../../settings.dart';
import '../community/presentation/community_hub_page.dart';
import '../community/presentation/feature_store_page.dart';
import '../downloads/download_services.dart';
import '../downloads/download_actions.dart';
import '../downloads/presentation/download_delay.dart';
import '../library/domain/library.dart';
import '../library/presentation/backup_page.dart';
import '../platform/presentation/platform_settings_page.dart';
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
  VoidCallback? onDiagnostics,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) => SettingsPage(
      settings: settings,
      library: library,
      onChanged: onChanged,
      onDiagnostics: onDiagnostics,
    ),
  ),
);

class _SettingEntry {
  const _SettingEntry({
    required this.icon,
    required this.title,
    this.subtitle,
    this.keywords = '',
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final String keywords;
  final VoidCallback onTap;

  bool matches(String query, String sectionTitle) {
    if (query.isEmpty) return true;
    final haystack = '$sectionTitle $title ${subtitle ?? ''} $keywords'
        .toLowerCase();
    return haystack.contains(query);
  }
}

class _SettingSection {
  const _SettingSection({
    required this.title,
    required this.icon,
    required this.entries,
  });

  final String title;
  final IconData icon;
  final List<_SettingEntry> entries;
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.settings,
    required this.library,
    required this.onChanged,
    this.onDiagnostics,
  });

  final ReadingPreferences settings;
  final LibraryRepository library;
  final VoidCallback onChanged;
  final VoidCallback? onDiagnostics;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final TextEditingController _searchController = TextEditingController();
  bool _searching = false;
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _toggleSearch() {
    setState(() {
      _searching = !_searching;
      if (!_searching) {
        _searchController.clear();
        _query = '';
      }
    });
  }

  void _clearSearch() {
    setState(() {
      _searchController.clear();
      _query = '';
    });
  }

  List<_SettingSection> _sections(BuildContext context) {
    final strings = context.l10n;
    final activity = StatisticsScope.of(context);
    final downloads = context
        .getInheritedWidgetOfExactType<DownloadScope>()
        ?.downloads;

    Future<void> openDownloads() async {
      await showDownloads(context);
      if (context.mounted) widget.onChanged();
    }

    return [
      _SettingSection(
        title: strings.appearanceTheme,
        icon: Icons.palette_rounded,
        entries: [
          _SettingEntry(
            icon: Icons.tune_rounded,
            title: strings.general,
            subtitle: strings.generalSummary,
            keywords: 'language translation updater history library downloads performance',
            onTap: () => showGeneralPreferences(
              context,
              widget.settings,
              widget.library,
              widget.onChanged,
            ),
          ),
          _SettingEntry(
            icon: Icons.palette_outlined,
            title: strings.appearance,
            subtitle: strings.communityPair(strings.theme, strings.appLanguage),
            keywords: 'palette colors dark light oled sepia warm gold locale',
            onTap: () => showAppearancePreferences(context, widget.settings),
          ),
          _SettingEntry(
            icon: Icons.speed_rounded,
            title: strings.optionsPerformance,
            subtitle: strings.optionsPerformanceHint,
            keywords: 'performance animations older devices thumbnail quality memory haptics loading',
            onTap: () => showPerformancePreferences(context, widget.settings),
          ),
        ],
      ),
      _SettingSection(
        title: strings.readingExperience,
        icon: Icons.chrome_reader_mode_rounded,
        entries: [
          _SettingEntry(
            icon: Icons.chrome_reader_mode_outlined,
            title: strings.reader,
            subtitle: strings.communityPair(
              strings.typography,
              strings.display,
            ),
            keywords:
                'font size serif margins brightness keep screen on volume keys',
            onTap: () => showReaderPreferences(context, widget.settings),
          ),
          _SettingEntry(
            icon: Icons.translate_rounded,
            title: strings.translation,
            subtitle: strings.communityPair(
              strings.readingRuleReplacements,
              strings.glossary,
            ),
            keywords: 'ai translate bilingual openai deepseek libretranslate',
            onTap: () => showTranslationSettings(context),
          ),
          _SettingEntry(
            icon: Icons.graphic_eq_rounded,
            title: strings.speechStudio,
            subtitle: strings.appHomeStudioHint,
            keywords: 'tts speech voice listen audio neural',
            onTap: () => showAudioStudio(context),
          ),
        ],
      ),
      _SettingSection(
        title: strings.libraryManagement,
        icon: Icons.library_books_rounded,
        entries: [
          _SettingEntry(
            icon: Icons.library_books_outlined,
            title: strings.library,
            subtitle: strings.communityPair(strings.layout, strings.categories),
            keywords: 'grid columns list collections smart rules tabs confirm exit back',
            onTap: () => showLibraryPreferences(
              context,
              widget.settings,
              widget.library,
              widget.onChanged,
            ),
          ),
          if (downloads != null) ...[
            _SettingEntry(
              icon: Icons.download_outlined,
              title: strings.downloads,
              subtitle: strings.downloadQueue,
              keywords: 'offline chapters queue pause retry',
              onTap: openDownloads,
            ),
            if (downloads.queue.pacing case final pacing?)
              _SettingEntry(
                icon: Icons.timer_outlined,
                title: strings.tuningDownloadDelay,
                subtitle: strings.tuningDownloadHint,
                keywords:
                    'delay downloads interval network throttle rate limit',
                onTap: () => showDownloadDelay(context, pacing),
              ),
            _SettingEntry(
              icon: Icons.cleaning_services_outlined,
              title: strings.appHomeStorage,
              subtitle: strings.appHomeStorageHint,
              keywords: 'cache disk space evict clear storage',
              onTap: () async {
                await showStorageCleanup(
                  context,
                  onDiagnostics: widget.onDiagnostics,
                );
                if (context.mounted) widget.onChanged();
              },
            ),
          ],
          if (trackingSupported)
            _SettingEntry(
              icon: Icons.sync_outlined,
              title: strings.tracking,
              subtitle: strings.trackerSettings,
              keywords: 'anilist myanimelist tracker progress',
              onTap: () => showTrackingSettings(context),
            ),
        ],
      ),
      _SettingSection(
        title: strings.dataBackup,
        icon: Icons.cloud_sync_rounded,
        entries: [
          _SettingEntry(
            icon: Icons.cloud_sync_outlined,
            title: strings.cloudTitle,
            subtitle: strings.cloudSettingsHint,
            keywords: 'supabase cloud schedule automatic backup sync',
            onTap: () => showSyncAndBackupConfig(
              context,
              library: widget.library,
              onChanged: widget.onChanged,
            ),
          ),
          _SettingEntry(
            icon: Icons.wifi_rounded,
            title: strings.cloudWifi,
            subtitle: strings.cloudWifiHint,
            keywords: 'lan local network server port phone browser',
            onTap: () => showSyncAndBackupConfig(
              context,
              library: widget.library,
              onChanged: widget.onChanged,
              focusWifi: true,
            ),
          ),
          _SettingEntry(
            icon: Icons.settings_backup_restore_rounded,
            title: strings.backupAndRestore,
            subtitle: strings.saveLibrary,
            keywords: 'export import restore snapshot archive',
            onTap: () => Navigator.push<void>(
              context,
              MaterialPageRoute(
                builder: (_) => BackupPage(
                  library: widget.library,
                  onChanged: widget.onChanged,
                ),
              ),
            ),
          ),
        ],
      ),
      if (downloads != null)
        _SettingSection(
          title: strings.extensionsSources,
          icon: Icons.extension_rounded,
          entries: [
            _SettingEntry(
              icon: Icons.dns_outlined,
              title: strings.sourceInstallRepositories,
              subtitle: strings.storageHubReposHint,
              keywords: 'repo index json wasm url sources',
              onTap: () => showRepositories(context),
            ),
            _SettingEntry(
              icon: Icons.extension_outlined,
              title: strings.extensions,
              subtitle: strings.storageHubSourcesHint,
              keywords: 'plugins catalog wasm sources update recover',
              onTap: () => Navigator.push<void>(
                context,
                MaterialPageRoute(
                  builder: (context) => Scaffold(
                    appBar: AppBar(title: Text(context.l10n.extensions)),
                    body: SourcesPage(
                      discover: false,
                      onSave: (source, details, chapters, {existing}) async {
                        await downloads.save(
                          source,
                          details,
                          chapters,
                          existing: existing,
                        );
                        if (context.mounted) widget.onChanged();
                      },
                    ),
                  ),
                ),
              ),
            ),
            _SettingEntry(
              icon: Icons.storefront_outlined,
              title: strings.featureStore,
              subtitle: strings.communityStoreBrowse,
              keywords: strings.communityStoreKeywords,
              onTap: () => showFeatureStorePage(context),
            ),
            _SettingEntry(
              icon: Icons.groups_outlined,
              title: strings.communityHub,
              subtitle: strings.communityHubSettings,
              keywords: strings.communityHubKeywords,
              onTap: () =>
                  showCommunityHubPage(context, library: widget.library),
            ),
            _SettingEntry(
              icon: Icons.leaderboard_outlined,
              title: strings.leaderboard,
              subtitle: strings.leaderboardRefreshHint,
              keywords: strings.communityHubKeywords,
              onTap: () => showLeaderboardPreferences(context, widget.settings),
            ),
          ],
        ),
      _SettingSection(
        title: strings.privacy,
        icon: Icons.shield_rounded,
        entries: [
          _SettingEntry(
            icon: Icons.security_outlined,
            title: strings.securityPrivacy,
            subtitle: strings.storageHubPrivacyHint,
            keywords: 'lock pin biometric incognito adult 18+',
            onTap: () => showPrivacyPreferences(context, widget.settings),
          ),
          _SettingEntry(
            icon: Icons.notifications_active_outlined,
            title: strings.storageHubPlatform,
            subtitle: strings.storageHubPlatformHint,
            keywords: 'notifications background schedule deep links multi window biometric wifi battery',
            onTap: () => showPlatformSettingsPage(
              context,
              onDownloads: downloads == null ? null : openDownloads,
            ),
          ),
          if (activity != null)
            _SettingEntry(
              icon: Icons.insights_outlined,
              title: strings.readingHub,
              subtitle: strings.readingActivity,
              keywords: 'statistics streak goals quotes badges time',
              onTap: () => showReadingHub(context, repository: activity.clock),
            ),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final term = _query.trim().toLowerCase();

    return Scaffold(
      appBar: AppBar(
        leading: _searching
            ? IconButton(
                tooltip: strings.closeSearch,
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: _toggleSearch,
              )
            : null,
        title: _searching
            ? TextField(
                controller: _searchController,
                autofocus: true,
                textInputAction: TextInputAction.search,
                onChanged: (value) => setState(() => _query = value),
                decoration: InputDecoration(
                  hintText: strings.searchSettingsHint,
                  border: InputBorder.none,
                  isDense: true,
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: strings.clear,
                          icon: const Icon(Icons.clear_rounded),
                          onPressed: _clearSearch,
                        ),
                ),
              )
            : Text(
                strings.settings,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
        actions: [
          if (!_searching)
            IconButton(
              tooltip: strings.searchSettings,
              icon: const Icon(Icons.search_rounded),
              onPressed: _toggleSearch,
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListenableBuilder(
              listenable: widget.settings,
              builder: (context, _) {
                final visibleSections =
                    <(_SettingSection, List<_SettingEntry>)>[];
                for (final section in _sections(context)) {
                  final matching = [
                    for (final entry in section.entries)
                      if (entry.matches(term, section.title)) entry,
                  ];
                  if (matching.isNotEmpty) {
                    visibleSections.add((section, matching));
                  }
                }

                if (visibleSections.isEmpty) {
                  return EmptyPanel(
                    icon: Icons.search_off_rounded,
                    title: strings.noMatchingSettings,
                    message: strings.settingsNoMatchHint,
                    action: FilledButton.tonal(
                      onPressed: _clearSearch,
                      child: Text(strings.clearSearch),
                    ),
                  );
                }

                return ListView(
                  padding: const EdgeInsets.fromLTRB(
                    Space.lg,
                    Space.sm,
                    Space.lg,
                    Space.xl,
                  ),
                  children: [
                    for (final (i, item) in visibleSections.indexed) ...[
                      if (i > 0) const SizedBox(height: Space.lg),
                      SectionHeader(item.$1.title, icon: item.$1.icon),
                      SettingsGroup(
                        children: [
                          for (final entry in item.$2)
                            ActionTile(
                              icon: entry.icon,
                              title: entry.title,
                              subtitle: entry.subtitle,
                              onTap: entry.onTap,
                            ),
                        ],
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
