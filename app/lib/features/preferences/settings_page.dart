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
import '../downloads/domain/linked_library.dart' show RefreshDownloads;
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
import 'presentation/library_schedule_controls.dart';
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
  _SettingEntry({
    required this.icon,
    required this.title,
    this.subtitle,
    String keywords = '',
    List<String> options = const [],
    required this.onTap,
  }) : _terms = [title, subtitle ?? '', keywords, ...options].join(' ').toLowerCase();

  final IconData icon;
  final String title;
  final String? subtitle;
  final String _terms;
  final VoidCallback onTap;

  bool matches(List<String> terms, [String section = '']) =>
      terms.every((word) => _terms.contains(word) || section.contains(word));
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
  final _query = ValueNotifier<String>('');
  final _results = ScrollController(keepScrollOffset: false);
  bool _searching = false;

  @override
  void dispose() {
    _searchController.dispose();
    _query.dispose();
    _results.dispose();
    super.dispose();
  }

  void _toggleSearch() {
    if (_searching) {
      FocusScope.of(context).unfocus();
      _clearSearch();
    }
    setState(() => _searching = !_searching);
  }

  void _clearSearch() {
    _searchController.clear();
    _search('');
  }

  void _search(String text) {
    final next = text.trim().toLowerCase();
    if (next == _query.value) return;
    if (_results.hasClients && _results.offset != 0) _results.jumpTo(0);
    _query.value = next;
  }

  List<_SettingSection> _sections(BuildContext context) {
    final strings = context.l10n;
    final activity = context
        .dependOnInheritedWidgetOfExactType<StatisticsScope>()
        ?.activity;
    final downloads = context
        .dependOnInheritedWidgetOfExactType<DownloadScope>()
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
            keywords: 'language translation updater history confirm exit back',
            options: [
              strings.appLanguage,
              strings.generalHistoryTab,
              strings.generalUpdates,
              strings.optionsConfirmExit,
            ],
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
            subtitle: strings.communityPair(strings.theme, strings.appearanceAppFont),
            keywords: 'palette colors dark light oled sepia warm gold typeface hex',
            options: [
              if (widget.settings.systemAccents != null) strings.appearanceMaterialYou,
              strings.optionsTrueBlack,
              strings.appearanceCoverTheme,
              strings.appearanceFollowReader,
              strings.appearanceDarkThemes,
              strings.appearanceLightThemes,
              strings.appearanceCustomize,
              strings.optionsAccentColor,
              strings.optionsSecondaryColor,
              strings.appearanceToolbar,
              strings.optionsExportTheme,
              strings.optionsSaveTheme,
              strings.optionsBackupAllThemes,
              strings.optionsImportTheme,
              strings.optionsNovelInfo,
              strings.optionsHideBackdrop,
              strings.optionsUseFloatingReadButton,
              strings.optionsRelativeTimestamps,
            ],
            onTap: () => showAppearancePreferences(context, widget.settings),
          ),
          _SettingEntry(
            icon: Icons.speed_rounded,
            title: strings.optionsPerformance,
            subtitle: strings.optionsPerformanceHint,
            keywords: 'performance animations older devices thumbnail quality memory haptics loading',
            options: [
              strings.optionsMaxPerformance,
              strings.optionsThumbnailQuality,
              strings.optionsDisableHaptics,
              strings.optionsDisableLoadingAnimations,
            ],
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
            options: [
              strings.fontSize,
              strings.fontWeight,
              if (widget.settings.fonts != null) strings.importFont,
              strings.margins,
              strings.customBrightness,
              strings.readingMode,
              strings.keepScreenOn,
              strings.readerTextShadow,
              strings.showScrollbar,
              strings.reducedAnimations,
              strings.autoScroll,
              strings.selectableMode,
              strings.readingBreakTitle,
              strings.optionsPreloadNextChapter,
              strings.optionsReadingSpeed,
            ],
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
            keywords: 'grid columns list collections smart rules tabs badges',
            options: [
              strings.shelfAutomatic,
              strings.optionsLibraryFab,
              strings.readerShowCharacterArt,
              strings.readerOnlyUpdateOnFinding,
              strings.optionsLastUpdateTime,
              if (widget.library is RefreshDownloads) strings.optionsDownloadNew,
              strings.similarSettings,
              strings.badges,
              if (LibraryScheduleControls.supported) strings.scheduleLibrary,
            ],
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
            options: [strings.incognitoMode, strings.readingStatistics],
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
          if (widget.onDiagnostics case final open?)
            _SettingEntry(
              icon: Icons.monitor_heart_outlined,
              title: strings.diagnosticsTitle,
              subtitle: strings.storageHubDiagnosticsHint,
              keywords: 'diagnostics report runtime health errors',
              onTap: open,
            ),
        ],
      ),
    ];
  }

  Widget _body(List<_SettingSection> sections, String query) {
    final s = context.l10n;
    final terms = query.isEmpty ? const <String>[] : query.split(RegExp(r'\s+'));
    final visible = <(_SettingSection, List<_SettingEntry>)>[];
    for (final section in sections) {
      final rows = terms.isEmpty
          ? section.entries
          : [for (final entry in section.entries) if (entry.matches(terms)) entry];
      if (rows.isNotEmpty) visible.add((section, rows));
    }
    // A group label is a fallback. Searching for “Appearance” should not also
    // return every sibling under Appearance & Theme.
    if (visible.isEmpty) {
      for (final section in sections) {
        final title = section.title.toLowerCase();
        final rows = [
          for (final entry in section.entries)
            if (entry.matches(terms, title)) entry,
        ];
        if (rows.isNotEmpty) visible.add((section, rows));
      }
    }
    if (visible.isEmpty) {
      return EmptyPanel(
        icon: Icons.search_off_rounded,
        title: s.noMatchingSettings,
        message: s.settingsNoMatchHint,
        action: FilledButton.tonal(
          onPressed: _clearSearch,
          child: Text(s.clearSearch),
        ),
      );
    }
    return ListView.separated(
      key: PageStorageKey(('settings', _searching)),
      controller: _searching ? _results : null,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.lg, Space.xl),
      itemCount: visible.length,
      separatorBuilder: (_, _) => const SizedBox(height: Space.lg),
      itemBuilder: (context, index) {
        final (section, rows) = visible[index];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionHeader(section.title, icon: section.icon),
            SettingsGroup(
              children: [
                for (final entry in rows)
                  ActionTile(
                    key: ValueKey(entry.title),
                    icon: entry.icon,
                    title: entry.title,
                    subtitle: entry.subtitle,
                    onTap: () {
                      FocusScope.of(context).unfocus();
                      entry.onTap();
                    },
                  ),
              ],
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    // The destinations depend on locale and installed services. Individual
    // preference writes do not change this page's labels or actions.
    final sections = _sections(context);
    return PopScope<void>(
      canPop: !_searching,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _searching) _toggleSearch();
      },
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: (MediaQuery.textScalerOf(context).scale(18) * 1.6 + Space.lg)
              .clamp(kToolbarHeight, 112.0)
              .toDouble(),
          leading: _searching
              ? IconButton(
                  tooltip: strings.closeSearch,
                  icon: const Icon(Icons.arrow_back_rounded),
                  onPressed: _toggleSearch,
                )
              : null,
          titleSpacing: _searching ? 0 : null,
          title: _searching
              ? TextField(
                  controller: _searchController,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  onChanged: _search,
                  onTapOutside: (_) => FocusScope.of(context).unfocus(),
                  decoration: InputDecoration(
                    hintText: strings.searchSettingsHint,
                    border: InputBorder.none,
                    isDense: true,
                    suffixIcon: ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _searchController,
                      builder: (context, value, _) => value.text.isEmpty
                          ? const SizedBox.shrink()
                          : IconButton(
                              tooltip: strings.clearSearch,
                              icon: const Icon(Icons.clear_rounded),
                              onPressed: _clearSearch,
                            ),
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
              child: ValueListenableBuilder<String>(
                valueListenable: _query,
                builder: (_, query, _) => _body(sections, query),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
