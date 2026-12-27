import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb, listEquals;
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, KeyEvent, LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../../design/controls.dart';
import '../../design/mira.dart';
import '../../design/navigation.dart';
import '../../design/theme.dart';
import '../../l10n/app_strings.dart';
import '../../platform/validated_wifi.dart' show supportsValidatedWifi;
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
import 'presentation/library_display.dart' show libraryOrders;
import 'presentation/library_schedule_controls.dart';
import 'presentation/preference_pages.dart';
import 'presentation/reader_controls.dart' show paletteLabel;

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
    this._keywords = '',
    this.options = const [],
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final List<String> options;
  final String _keywords;
  late final _terms = [
    title,
    subtitle ?? '',
    _keywords,
    ...options,
  ].join(' ').toLowerCase();
  late final _heading = title.toLowerCase();
  late final _labels = [for (final label in options) label.toLowerCase()];
  final VoidCallback onTap;

  bool matches(List<String> terms, [String section = '']) =>
      terms.every((word) => _terms.contains(word) || section.contains(word));

  // Show the actual switch or field that made this destination match, even
  // when part of the query names the parent page. Never show keyword aliases.
  String? detail(List<String> terms) {
    if (terms.isEmpty || options.isEmpty || terms.every(_heading.contains)) {
      return subtitle;
    }
    var best = 0;
    var result = subtitle;
    for (final (index, label) in _labels.indexed) {
      var score = 0;
      for (final word in terms) {
        if (!_heading.contains(word) && label.contains(word)) score++;
      }
      if (score > best) {
        result = options[index];
        best = score;
      }
    }
    return result;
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

typedef _SettingHit = ({
  _SettingSection section,
  _SettingEntry entry,
  String? detail,
});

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
  final _pageFocus = FocusNode();
  final _field = FocusNode();
  final _hits = ValueNotifier<List<_SettingHit>>(const []);
  final _results = ScrollController(keepScrollOffset: false);
  late List<_SettingSection> _catalog;
  Record? _catalogInputs;
  String _query = '';
  bool _searching = false;
  bool _covered = false;
  double? _returnOffset;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _refreshCatalog(context);
    if (ModalRoute.isCurrentOf(context) == false) {
      _covered = true;
    } else if (_covered) {
      _covered = false;
      final offset = _returnOffset;
      _returnOffset = null;
      if (offset == null) return;
      final query = _query;
      // Dismissing a keyboard or changing settings on a nested route can
      // resize the viewport while this route is offstage.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            !_searching ||
            _covered ||
            _query != query ||
            !_results.hasClients) {
          return;
        }
        final position = _results.position;
        if (!position.hasContentDimensions ||
            position.isScrollingNotifier.value) {
          return;
        }
        final target = offset.clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if ((position.pixels - target).abs() >= .5) _results.jumpTo(target);
      });
    }
  }

  @override
  void didUpdateWidget(SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _refreshCatalog(context);
  }

  @override
  void dispose() {
    _searchController.dispose();
    _field.dispose();
    _pageFocus.dispose();
    _hits.dispose();
    _results.dispose();
    super.dispose();
  }

  void _openSearch() {
    if (_searching) {
      if (!_searchController.value.composing.isCollapsed) return;
      _field.requestFocus();
      _searchController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _searchController.text.length,
      );
      return;
    }
    setState(() => _searching = true);
    _field.requestFocus();
  }

  static const _escape = SingleActivator(LogicalKeyboardKey.escape);

  KeyEventResult _searchKey(FocusNode _, KeyEvent event) {
    if (!_escape.accepts(event, HardwareKeyboard.instance)) {
      return KeyEventResult.ignored;
    }
    if (_field.hasPrimaryFocus &&
        !_searchController.value.composing.isCollapsed) {
      return KeyEventResult.skipRemainingHandlers;
    }
    // Holding Escape after closing search must not also pop Settings.
    if (event is! KeyDownEvent) return KeyEventResult.handled;
    if (!_searching) return KeyEventResult.ignored;
    _closeSearch();
    return KeyEventResult.handled;
  }

  void _closeSearch() {
    if (!_searching) return;
    _pageFocus.requestFocus();
    _searchController.clear();
    _search('');
    setState(() => _searching = false);
  }

  void _clearSearch() {
    _searchController.clear();
    _search('');
    _field.requestFocus();
  }

  void _search(String text) {
    final next = text.trim().toLowerCase();
    if (next == _query) return;
    _returnOffset = null;
    final toggleCount = next.isEmpty != _query.isEmpty;
    _query = next;
    final hits = _matchingRows();
    if (!toggleCount && listEquals(hits, _hits.value)) return;
    if (_results.hasClients && _results.offset != 0) _results.jumpTo(0);
    _hits.value = hits;
  }

  void _open(_SettingEntry entry) {
    if (_covered || ModalRoute.of(context)?.isCurrent == false) return;
    _returnOffset = _searching && _results.hasClients ? _results.offset : null;
    if (_field.hasFocus) _pageFocus.requestFocus();
    entry.onTap();
  }

  void _submit(String text) {
    _search(text);
    if (_query.isEmpty) return;
    final hits = _hits.value;
    if (hits.length == 1) {
      _open(hits.single.entry);
      return;
    }
    for (final row in hits) {
      if (row.entry._heading == _query) {
        _open(row.entry);
        return;
      }
    }
  }

  void _refreshCatalog(BuildContext context) {
    final strings = context.l10n;
    final activity = context
        .dependOnInheritedWidgetOfExactType<StatisticsScope>()
        ?.activity;
    final downloads = context
        .dependOnInheritedWidgetOfExactType<DownloadScope>()
        ?.downloads;
    final inputs = (
      strings,
      activity,
      downloads,
      downloads?.queue.pacing,
      widget.library,
      widget.settings,
      widget.onDiagnostics != null,
      widget.settings.fonts != null,
      widget.settings.systemAccents != null,
    );
    if (_catalogInputs == inputs) return;
    _catalogInputs = inputs;

    Future<void> openDownloads() async {
      await showDownloads(context);
      if (context.mounted) widget.onChanged();
    }

    _catalog = [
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
              strings.generalLanguages,
              strings.generalHistoryTab,
              strings.generalUpdates,
              strings.checkForUpdates,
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
            subtitle: strings.communityPair(
              strings.theme,
              strings.appearanceAppFont,
            ),
            keywords:
                'palette colors dark light oled sepia warm gold typeface hex',
            options: [
              if (widget.settings.systemAccents != null)
                strings.appearanceMaterialYou,
              strings.optionsTrueBlack,
              strings.appearanceCoverTheme,
              strings.appearanceFollowReader,
              strings.appearanceDarkThemes,
              strings.appearanceLightThemes,
              strings.appearanceCustomize,
              strings.optionsAccentColor,
              strings.optionsSecondaryColor,
              strings.appearanceToolbar,
              strings.optionsThemeManagement,
              strings.optionsExportTheme,
              strings.optionsSaveTheme,
              strings.optionsBackupAllThemes,
              strings.optionsImportTheme,
              strings.optionsNovelInfo,
              strings.optionsHideBackdrop,
              strings.optionsUseFloatingReadButton,
              strings.optionsRelativeTimestamps,
              for (final palette in Palette.classics)
                paletteLabel(context, palette),
              for (final palette in Palette.reference)
                paletteLabel(context, palette),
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
              strings.optionsShowMira,
              strings.optionsShowMiraHint,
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
                'font size serif margins brightness keep screen on volume keys '
                'auto scroll wifi preloading line spacing gestures',
            options: [
              strings.fontSize,
              strings.fontWeight,
              strings.lineHeight,
              strings.readerSerif,
              strings.paragraphSpacing,
              strings.paragraphIndent,
              strings.optionsLetterSpacing,
              if (widget.settings.fonts != null) strings.importFont,
              strings.displaySettings,
              strings.showPageNumber,
              strings.showCurrentTime,
              strings.margins,
              strings.readerSeparateMargins,
              strings.readerHorizontalMargin,
              strings.readerVerticalMargin,
              strings.readerContentPadding,
              strings.customBrightness,
              strings.backgroundColor,
              strings.textColor,
              strings.textAlignment,
              strings.readingMode,
              strings.pageMode,
              strings.scrollMode,
              strings.readerInfiniteLabel,
              strings.keepScreenOn,
              strings.readerTextShadow,
              strings.showScrollbar,
              strings.readerScrollbarDrag,
              strings.optionsScrollbarWidth,
              strings.optionsScrollbarPadding,
              strings.reducedAnimations,
              strings.autoScroll,
              strings.optionsAutoScrollSpeed,
              strings.optionsAutoScrollInterval,
              strings.navigationControls,
              strings.pageTransitions,
              strings.tapZones,
              strings.invertTapping,
              if (!kIsWeb &&
                  defaultTargetPlatform == TargetPlatform.android) ...[
                strings.immersiveMode,
                strings.volumeKeyNavigation,
                strings.invertVolumeKeys,
              ],
              strings.bionicReading,
              strings.selectableMode,
              strings.paragraphTranslationMenu,
              strings.showReadingTime,
              strings.readingBreakTitle,
              strings.readingBreakInterval,
              strings.optionsPreloadNextChapter,
              if (supportsValidatedWifi) strings.readerWifiPreload,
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
            options: [
              strings.suiteModels,
              strings.suiteStyle,
              strings.suiteCleanup,
              strings.cleanupPresets,
              strings.readingRuleFilters,
              strings.readingRuleRegex,
              strings.sharingTitle,
              strings.readingRuleSavedQueue,
              strings.readingRuleSync,
            ],
            onTap: () => showTranslationSettings(context),
          ),
          _SettingEntry(
            icon: Icons.graphic_eq_rounded,
            title: strings.speechStudio,
            subtitle: strings.appHomeStudioHint,
            keywords: 'tts speech voice listen audio neural',
            options: [
              strings.studioVoices,
              strings.studioModels,
              strings.studioPlayback,
              strings.studioHighlights,
              strings.speechEngines,
              strings.speechAddEngine,
              strings.listeningPlayback,
              strings.autoNextChapter,
              strings.speechFollow,
              strings.ttsPauseOnExit,
              strings.listeningCache,
            ],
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
              strings.sortBy,
              ...libraryOrders(strings).values,
              strings.scheduleDirection,
              strings.ascending,
              strings.descending,
              strings.columns,
              strings.compactLayout,
              strings.comfortableLayout,
              strings.coverOnlyLayout,
              strings.listLayout,
              strings.shelfGridPortrait,
              strings.shelfGridLandscape,
              strings.filingDefaultChoice,
              strings.shelfAutomatic,
              strings.optionsLibraryFab,
              strings.readerShowCharacterArt,
              strings.readerOnlyUpdateOnFinding,
              strings.optionsLastUpdateTime,
              if (widget.library is RefreshDownloads)
                strings.optionsDownloadNew,
              strings.similarSettings,
              strings.similarShow,
              strings.similarLimit,
              strings.similarMode,
              strings.badges,
              strings.readChapters,
              strings.unreadChapters,
              strings.downloadedChapters,
              strings.goToLastChapter,
              strings.bookLocal,
              strings.language,
              if (LibraryScheduleControls.supported) ...[
                strings.scheduleLibrary,
                strings.scheduleInterval,
                strings.scheduleAlerts,
                strings.scheduleQueue,
                strings.optionsCharging,
              ],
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
              options: [
                strings.maintenanceCaches,
                strings.storageHubClearImageCache,
                strings.maintenanceNetwork,
                strings.networkAdvanced,
                strings.maintenanceClearDownloads,
                strings.maintenanceCovers,
                strings.filingReset,
                strings.storageHubResetReader,
                strings.storageHubResetThemes,
                strings.storageHubResetLibrary,
              ],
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
            options: [
              strings.supabaseConfiguration,
              strings.readingProgressSyncAcrossDevices,
              strings.cloudSyncLibrary,
              strings.cloudImportConfig,
              strings.cloudExportConfig,
              strings.cloudBackupLocation,
            ],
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
            options: [
              strings.cloudEnableLan,
              strings.cloudPort,
              strings.peerTitle,
            ],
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
            options: [
              strings.createBackup,
              strings.restoreBackup,
              strings.backupFolder,
              strings.backupCustomize,
              strings.backupSelect,
              strings.backupRecoverText,
            ],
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
              options: [
                strings.leaderboardRefreshReading,
                strings.leaderboardRefreshDonations,
              ],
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
            options: [
              strings.incognitoMode,
              strings.readingStatistics,
              strings.journeyTitle,
              strings.journeySummary,
              strings.appLock,
              strings.enableAppLock,
              strings.usePin,
              strings.usePassword,
              if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows)
                strings.safeWindowsHello
              else
                strings.useBiometric,
              strings.lockAfterInactivity,
              strings.secureScreen,
              strings.blockScreenshotsAndScreenRecording,
              strings.adultContentLock,
              strings.hideContent,
              strings.blurLibraryCoversUntilTapped,
              if (downloads != null) strings.showNsfwContent,
            ],
            onTap: () => showPrivacyPreferences(context, widget.settings),
          ),
          _SettingEntry(
            icon: Icons.notifications_active_outlined,
            title: strings.storageHubPlatform,
            subtitle: strings.storageHubPlatformHint,
            keywords: 'notifications background schedule deep links multi window biometric wifi battery',
            options: [strings.cloudLinkTitle, strings.optionsUnlock],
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
              options: [
                strings.statsMyQuotes,
                strings.statsFavoriteGenres,
                strings.resetStatistics,
              ],
              onTap: () => showReadingHub(context, repository: activity.clock),
            ),
          if (widget.onDiagnostics != null)
            _SettingEntry(
              icon: Icons.monitor_heart_outlined,
              title: strings.diagnosticsTitle,
              subtitle: strings.storageHubDiagnosticsHint,
              keywords: 'diagnostics report runtime health errors',
              onTap: () => widget.onDiagnostics?.call(),
            ),
        ],
      ),
    ];
    _hits.value = _matchingRows();
  }

  static final _space = RegExp(r'\s+');

  List<_SettingHit> _matchingRows() {
    final terms = _query.isEmpty ? const <String>[] : _query.split(_space);
    final hits = <_SettingHit>[];
    void collect({required bool withSection}) {
      for (final section in _catalog) {
        final title = withSection ? section.title.toLowerCase() : '';
        for (final entry in section.entries) {
          if (terms.isEmpty || entry.matches(terms, title)) {
            hits.add((
              section: section,
              entry: entry,
              detail: entry.detail(terms),
            ));
          }
        }
      }
    }

    // Group names are a fallback. Searching for Appearance should not also
    // show its siblings solely because the section is Appearance & Theme.
    collect(withSection: false);
    if (hits.isEmpty) collect(withSection: true);
    return hits;
  }

  Widget _destination(_SettingHit row) => ActionTile(
    key: ValueKey(row.entry.title),
    icon: row.entry.icon,
    title: row.entry.title,
    subtitle: row.detail,
    onTap: () => _open(row.entry),
  );

  Widget _body(List<_SettingHit> hits, {required bool paired}) {
    final s = context.l10n;
    if (hits.isEmpty) {
      return Semantics(
        liveRegion: true,
        child: EmptyPanel(
          icon: Icons.search_off_rounded,
          illustration: widget.settings.showMira
              ? const Mira(pose: MiraPose.confused, size: 112)
              : null,
          title: s.noMatchingSettings,
          message: s.settingsNoMatchHint,
          action: FilledButton.tonal(
            onPressed: _clearSearch,
            child: Text(s.clearSearch),
          ),
        ),
      );
    }
    final groups = <List<_SettingHit>>[];
    for (final hit in hits) {
      if (groups.isEmpty || groups.last.first.section != hit.section) {
        groups.add([]);
      }
      groups.last.add(hit);
    }
    return ListView.separated(
      key: PageStorageKey(('settings', _searching)),
      controller: _searching ? _results : null,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(
        Space.lg,
        Space.sm,
        Space.lg,
        Space.xl,
      ),
      itemCount: groups.length,
      separatorBuilder: (_, _) => const SizedBox(height: Space.lg),
      itemBuilder: (context, index) {
        final rows = groups[index];
        final section = rows.first.section;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (index == 0 && _query.isNotEmpty)
              Semantics(
                liveRegion: true,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(
                    start: Space.lg,
                    bottom: Space.xs,
                  ),
                  child: Text(
                    s.settingsResultCount(hits.length),
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                ),
              ),
            SectionHeader(section.title, icon: section.icon),
            SettingsGroup(
              children: [
                // Keep one scroll position and the catalog's traversal order.
                // Each pair grows with its taller label, including in RTL.
                for (int i = 0; i < rows.length; i += paired ? 2 : 1)
                  if (paired && i + 1 < rows.length)
                    Row(
                      children: [
                        Expanded(child: _destination(rows[i])),
                        const SizedBox(width: Space.sm),
                        Expanded(child: _destination(rows[i + 1])),
                      ],
                    )
                  else
                    _destination(rows[i]),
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
    final page = Scaffold(
      appBar: _toolbar(strings),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
            final paired =
                constraints.maxWidth >= Space.rail + 2 * Space.section &&
                scale <= 1.35 &&
                constraints.maxWidth >= Space.rail * scale;
            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: paired ? Space.maxWidth : 720,
                ),
                child: ValueListenableBuilder<List<_SettingHit>>(
                  valueListenable: _hits,
                  builder: (_, hits, _) => _body(hits, paired: paired),
                ),
              ),
            );
          },
        ),
      ),
    );
    return PopScope<void>(
      canPop: !_searching,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _closeSearch();
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(
            LogicalKeyboardKey.keyF,
            control: true,
            includeRepeats: false,
          ): _openSearch,
          const SingleActivator(
            LogicalKeyboardKey.keyF,
            meta: true,
            includeRepeats: false,
          ): _openSearch,
          if (!_searching)
            const SingleActivator(
              LogicalKeyboardKey.slash,
              includeRepeats: false,
            ): _openSearch,
        },
        child: Focus(
          focusNode: _pageFocus,
          autofocus: true,
          skipTraversal: true,
          onKeyEvent: _searchKey,
          child: page,
        ),
      ),
    );
  }

  AppBar _toolbar(AppStrings strings) => AppBar(
    toolbarHeight: (MediaQuery.textScalerOf(context).scale(18) * 1.6 + Space.lg)
        .clamp(kToolbarHeight, 112.0)
        .toDouble(),
    leading: _searching
        ? IconButton(
            tooltip: strings.closeSearch,
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: _closeSearch,
          )
        : null,
    titleSpacing: _searching ? 0 : null,
    title: _searching
        ? TextField(
            controller: _searchController,
            focusNode: _field,
            autofillHints: null,
            enableIMEPersonalizedLearning: false,
            enableSuggestions: false,
            autocorrect: false,
            textInputAction: TextInputAction.search,
            onChanged: _search,
            onSubmitted: _submit,
            onTapOutside: (_) => _field.unfocus(),
            decoration: InputDecoration(
              hintText: strings.searchSettingsHint,
              border: InputBorder.none,
              isDense: true,
              suffixIconConstraints: const BoxConstraints(
                minHeight: Space.target,
              ),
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
        : Text(strings.settings, maxLines: 1, overflow: TextOverflow.ellipsis),
    actions: [
      if (!_searching)
        Padding(
          padding: const EdgeInsetsDirectional.only(end: Space.sm),
          child: IconButton.filledTonal(
            tooltip: strings.searchSettings,
            icon: const Icon(Icons.search_rounded),
            onPressed: _openSearch,
          ),
        ),
    ],
  );
}
