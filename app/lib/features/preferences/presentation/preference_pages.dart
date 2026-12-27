import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../reader/presentation/reader_navigation_controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../library/domain/library.dart';
import '../../library/domain/similar_titles.dart';
import '../../downloads/domain/linked_library.dart';
import '../../library/domain/shelf/shelf_view.dart';
import '../../downloads/download_services.dart';
import '../../downloads/presentation/download_delay.dart';
import '../../more/presentation/info_pages.dart' show AppUpdateSettings;
import '../../plugins/plugin_scope.dart';
import '../../translation/translation.dart' show showTranslationSettings;
import '../../sources/presentation/source_visibility_tile.dart';
import '../../security/presentation/security_controls.dart';
import '../../library/presentation/collections_sheet.dart';
import '../../library/presentation/default_category.dart';
import 'library_display.dart';
import 'library_schedule_controls.dart';
import 'leaderboard_refresh_tile.dart';
import 'reader_controls.dart';

/// Build inside each route so changing language, theme or preferences also
/// refreshes pages already in the navigation stack.
Future<void> openPreferencePage(
  BuildContext context,
  ReadingPreferences settings, {
  required String Function(AppStrings) title,
  required List<Widget> Function(BuildContext) content,
  Record Function()? observe,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (context) => Scaffold(
      appBar: AppBar(
        title: Text(
          title(context.l10n),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: SafeArea(
        top: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: _PreferenceRows(
              settings: settings,
              content: content,
              observe: observe,
            ),
          ),
        ),
      ),
    ),
  ),
);

/// Preference pages can stay on the stack behind another page or picker.
/// A route becoming current rebuilds with the latest settings automatically.
class _PreferenceRows extends StatefulWidget {
  const _PreferenceRows({
    required this.settings,
    required this.content,
    required this.observe,
  });
  final ReadingPreferences settings;
  final List<Widget> Function(BuildContext) content;
  final Record Function()? observe;

  @override
  State<_PreferenceRows> createState() => _PreferenceRowsState();
}

class _PreferenceRowsState extends State<_PreferenceRows> {
  ModalRoute<dynamic>? _route;
  Record? _selection;

  @override
  void initState() {
    super.initState();
    widget.settings.addListener(_changed);
  }

  @override
  void didUpdateWidget(_PreferenceRows oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.settings == oldWidget.settings) return;
    oldWidget.settings.removeListener(_changed);
    widget.settings.addListener(_changed);
  }

  @override
  void dispose() {
    widget.settings.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (_route?.isCurrent == false) return;
    final next = widget.observe?.call();
    if (next != null && next == _selection) return;
    setState(() => _selection = next);
  }

  @override
  Widget build(BuildContext context) {
    _route = ModalRoute.of(context);
    _selection = widget.observe?.call();
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        Space.lg,
        Space.sm,
        Space.lg,
        Space.xl,
      ),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: widget.content(context),
    );
  }
}

Future<void> showAppearancePreferences(
  BuildContext context,
  ReadingPreferences settings,
) => openPreferencePage(
  context,
  settings,
  title: (s) => s.appearance,
  observe: () => (
    settings.palette,
    settings.pluginThemeKey,
    settings.systemAccents,
    settings.materialYou,
    settings.trueBlackMode,
    settings.coverTheme,
    settings.appTypeface,
    settings.fonts?.active,
    settings.serif,
    settings.customPrimaryColor,
    settings.customSecondaryColor,
    settings.customToolbarColor,
    settings.hideNovelBackdrop,
    settings.novelInfoFab,
    settings.relativeTime,
  ),
  content: (context) {
    final strings = context.l10n;
    return [
      SettingsGroup(
        children: [
          if (settings.systemAccents != null)
            SwitchListTile.adaptive(
              title: Text(strings.appearanceMaterialYou),
              subtitle: Text(strings.appearanceMaterialHint),
              value: settings.materialYou,
              onChanged: settings.palette == Palette.ink
                  ? null
                  : (v) => savePreference(
                      context,
                      () => settings.update(materialYou: v),
                    ),
            ),
          SwitchListTile.adaptive(
            title: Text(strings.optionsTrueBlack),
            subtitle: Text(strings.optionsTrueBlackHint),
            value: settings.trueBlackMode,
            onChanged: (v) => savePreference(
              context,
              () => settings.update(trueBlackMode: v),
            ),
          ),
          SwitchListTile.adaptive(
            title: Text(strings.appearanceCoverTheme),
            subtitle: Text(strings.appearanceCoverHint),
            value: settings.coverTheme,
            onChanged: settings.palette == Palette.ink
                ? null
                : (v) => savePreference(
                    context,
                    () => settings.update(coverTheme: v),
                  ),
          ),
          _AppFontTile(settings: settings),
        ],
      ),
      const SizedBox(height: Space.lg),
      _FilterableAppearanceChoices(settings: settings),
      const Divider(),
      _heading(context, strings.appearanceCustomize),
      SettingsGroup(
        children: [
          _AccentRow(
            key: const Key('appearance-primary-color'),
            title: strings.optionsAccentColor,
            inherited: Theme.of(context).colorScheme.primary,
            selected: settings.customPrimaryColor,
            onSelect: (color) => savePreference(
              context,
              () => color == null
                  ? settings.update(clearCustomPrimary: true)
                  : settings.update(customPrimaryColor: color),
            ),
          ),
          _AccentRow(
            key: const Key('appearance-secondary-color'),
            title: strings.optionsSecondaryColor,
            inherited: Theme.of(context).colorScheme.secondary,
            selected: settings.customSecondaryColor,
            onSelect: (color) => savePreference(
              context,
              () => color == null
                  ? settings.update(clearCustomSecondary: true)
                  : settings.update(customSecondaryColor: color),
            ),
          ),
          _AccentRow(
            key: const Key('appearance-toolbar-color'),
            title: strings.appearanceToolbar,
            inherited:
                Theme.of(context).appBarTheme.backgroundColor ??
                Theme.of(context).colorScheme.surface,
            selected: settings.customToolbarColor,
            onSelect: (color) => savePreference(
              context,
              () => color == null
                  ? settings.update(clearCustomToolbar: true)
                  : settings.update(customToolbarColor: color),
            ),
          ),
        ],
      ),
      const Divider(),
      SectionHeader(strings.optionsThemeManagement),
      ListenableBuilder(
        listenable: settings,
        builder: (_, _) => _ThemeManagementActions(settings: settings),
      ),
      const SizedBox(height: Space.lg),
      SectionHeader(strings.optionsNovelInfo),
      SettingsGroup(
        children: [
          SwitchListTile.adaptive(
            title: Text(strings.optionsHideBackdrop),
            subtitle: Text(strings.optionsHideBackdropHint),
            value: settings.hideNovelBackdrop,
            onChanged: (v) => savePreference(
              context,
              () => settings.update(hideNovelBackdrop: v),
            ),
          ),
          SwitchListTile.adaptive(
            title: Text(strings.optionsUseFloatingReadButton),
            subtitle: Text(strings.optionsUseFloatingReadButtonHint),
            value: settings.novelInfoFab,
            onChanged: (v) =>
                savePreference(context, () => settings.update(novelInfoFab: v)),
          ),
        ],
      ),
      const SizedBox(height: Space.lg),
      SectionHeader(strings.optionsRelativeTimestamps),
      _PreferenceSegments<RelativeTimeMode>(
        selected: settings.relativeTime,
        options: {
          RelativeTimeMode.off: strings.optionsRelativeTimeOff,
          RelativeTimeMode.short: strings.optionsRelativeTimeShort,
          RelativeTimeMode.long: strings.optionsRelativeTimeLong,
        },
        onChanged: (choice) => savePreference(
          context,
          () => settings.update(relativeTime: choice),
        ),
      ),
    ];
  },
);

Widget _confirmExit(BuildContext context, ReadingPreferences settings) {
  final strings = context.l10n;
  return SwitchListTile.adaptive(
    secondary: const Icon(Icons.exit_to_app_rounded),
    title: Text(strings.optionsConfirmExit),
    subtitle: Text(strings.optionsConfirmExitHint),
    value: settings.confirmExit,
    onChanged: (v) =>
        savePreference(context, () => settings.update(confirmExit: v)),
  );
}

List<Widget> _libraryDefaults(
  BuildContext context,
  ReadingPreferences settings,
  LibraryRepository library,
  VoidCallback onChanged,
) {
  final shelf = ShelfView.decode(settings.shelfView);
  final strings = context.l10n;
  return [
    SwitchListTile.adaptive(
      secondary: const Icon(Icons.auto_awesome_outlined),
      title: Text(strings.shelfAutomatic),
      value: shelf.show(ShelfDisplay.smartCategories),
      onChanged: (enabled) => savePreference(context, () async {
        var next = shelf.toggleDisplay(ShelfDisplay.smartCategories);
        if (!enabled && next.category < 0) next = next.inCategory(0);
        await settings.update(shelfView: next.encode());
        if (context.mounted) onChanged();
      }),
    ),
    SwitchListTile.adaptive(
      secondary: const Icon(Icons.play_circle_outline_rounded),
      title: Text(strings.optionsLibraryFab),
      subtitle: Text(strings.optionsLibraryFabHint),
      value: settings.showLibraryFab,
      onChanged: (v) =>
          savePreference(context, () => settings.update(showLibraryFab: v)),
    ),
    SwitchListTile.adaptive(
      secondary: const Icon(Icons.palette_outlined),
      title: Text(strings.readerShowCharacterArt),
      subtitle: Text(strings.readerShowCharacterArtHint),
      value: settings.showCharacterArtInDetails,
      onChanged: (v) => savePreference(
        context,
        () => settings.update(showCharacterArtInDetails: v),
      ),
    ),
    SwitchListTile.adaptive(
      secondary: const Icon(Icons.search_rounded),
      title: Text(strings.readerOnlyUpdateOnFinding),
      subtitle: Text(strings.readerOnlyUpdateHint),
      value: settings.onlyUpdateOnFinding,
      onChanged: (v) => savePreference(
        context,
        () => settings.update(onlyUpdateOnFinding: v),
      ),
    ),
    SwitchListTile.adaptive(
      secondary: const Icon(Icons.update_rounded),
      title: Text(strings.optionsLastUpdateTime),
      value: settings.showLastUpdateTime,
      onChanged: (v) =>
          savePreference(context, () => settings.update(showLastUpdateTime: v)),
    ),
    if (library is RefreshDownloads)
      SwitchListTile.adaptive(
        secondary: const Icon(Icons.download_for_offline_outlined),
        title: Text(strings.optionsDownloadNew),
        subtitle: Text(strings.optionsDownloadNewHint),
        value: settings.downloadNewChapters,
        onChanged: (v) => savePreference(
          context,
          () => settings.update(downloadNewChapters: v),
        ),
      ),
  ];
}

Widget _heading(BuildContext context, String label, [IconData? icon]) {
  final theme = Theme.of(context);
  final accent = theme.colorScheme.primary;
  return Semantics(
    header: true,
    child: Padding(
      padding: const EdgeInsets.only(top: Space.xl, bottom: Space.md),
      child: Row(
        children: [
          if (icon != null) ...[
            Icon(icon, size: 18, color: accent),
            const SizedBox(width: Space.sm),
          ],
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.labelLarge?.copyWith(
                color: accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

Future<void> showGeneralPreferences(
  BuildContext context,
  ReadingPreferences settings,
  LibraryRepository library,
  VoidCallback onChanged,
) => openPreferencePage(
  context,
  settings,
  title: (s) => s.general,
  observe: () =>
      (settings.languageTag, settings.showHistoryTab, settings.confirmExit),
  content: (context) {
    final s = context.l10n;
    final pacing = context
        .dependOnInheritedWidgetOfExactType<DownloadScope>()
        ?.downloads
        .queue
        .pacing;
    return [
      _heading(context, s.generalLanguages, Icons.language_rounded),
      ListTile(
        leading: const Icon(Icons.language_rounded),
        title: Text(s.appLanguage),
        subtitle: Text(s.languageName(settings.languageTag)),
        trailing: const Icon(Icons.arrow_drop_down_rounded),
        onTap: () => showLanguagePicker(
          context,
          selected: settings.languageTag,
          onSelected: (tag) =>
              savePreference(context, () => settings.update(languageTag: tag)),
        ),
      ),
      ListTile(
        leading: const Icon(Icons.translate_rounded),
        title: Text(s.translation),
        subtitle: Text(s.generalTranslationHint),
        onTap: () => showTranslationSettings(context),
      ),
      _heading(context, s.generalUpdates, Icons.system_update_alt_rounded),
      const AppUpdateSettings(),
      SwitchListTile.adaptive(
        secondary: const Icon(Icons.history_rounded),
        title: Text(s.generalHistoryTab),
        subtitle: Text(s.generalHistoryHint),
        value: settings.showHistoryTab,
        onChanged: (v) =>
            savePreference(context, () => settings.update(showHistoryTab: v)),
      ),
      _confirmExit(context, settings),
      _heading(context, s.generalInterface, Icons.tune_rounded),
      SettingsGroup(
        children: [
          ActionTile(
            icon: Icons.library_books_outlined,
            title: s.library,
            subtitle: s.communityPair(s.layout, s.categories),
            onTap: () =>
                showLibraryPreferences(context, settings, library, onChanged),
          ),
          ActionTile(
            icon: Icons.speed_rounded,
            title: s.optionsPerformance,
            subtitle: s.optionsPerformanceHint,
            onTap: () => showPerformancePreferences(context, settings),
          ),
          ActionTile(
            icon: Icons.leaderboard_outlined,
            title: s.leaderboard,
            subtitle: s.leaderboardRefreshHint,
            onTap: () => showLeaderboardPreferences(context, settings),
          ),
        ],
      ),
      if (pacing != null) ...[
        _heading(context, s.downloads, Icons.download_rounded),
        ActionTile(
          icon: Icons.timer_outlined,
          title: s.tuningDownloadDelay,
          subtitle: s.tuningDownloadHint,
          onTap: () => showDownloadDelay(context, pacing),
        ),
      ],
    ];
  },
);

Future<void> showPerformancePreferences(
  BuildContext context,
  ReadingPreferences settings,
) => openPreferencePage(
  context,
  settings,
  title: (s) => s.optionsPerformance,
  observe: () => (
    settings.maxPerformanceMode,
    settings.effectiveThumbnailQuality,
    settings.hapticsDisabled,
    settings.staticLoading,
    settings.reduceMotion,
    settings.showMira,
  ),
  content: (context) => _performanceRows(context, settings),
);

List<Widget> _performanceRows(
  BuildContext context,
  ReadingPreferences settings,
) {
  final s = context.l10n;
  String qualityLabel(ThumbnailQuality q) => switch (q) {
    ThumbnailQuality.low => s.optionsThumbnailLow,
    ThumbnailQuality.medium => s.optionsThumbnailMedium,
    ThumbnailQuality.high => s.optionsThumbnailHigh,
    ThumbnailQuality.ultra => s.optionsThumbnailUltra,
  };
  final forced = settings.maxPerformanceMode;
  return [
    SwitchListTile.adaptive(
      secondary: const Icon(Icons.speed_rounded),
      title: Text(s.optionsMaxPerformance),
      subtitle: Text(
        forced ? s.generalPerformanceOverride : s.optionsMaxPerformanceHint,
      ),
      value: forced,
      onChanged: (v) =>
          savePreference(context, () => settings.update(maxPerformanceMode: v)),
    ),
    PopupMenuButton<ThumbnailQuality>(
      initialValue: settings.effectiveThumbnailQuality,
      enabled: !forced,
      tooltip: s.optionsThumbnailQuality,
      itemBuilder: (_) => [
        for (final quality in ThumbnailQuality.values)
          CheckedPopupMenuItem(
            value: quality,
            checked: settings.effectiveThumbnailQuality == quality,
            child: Text(qualityLabel(quality)),
          ),
      ],
      onSelected: (value) {
        if (settings.maxPerformanceMode || settings.thumbnailQuality == value) {
          return;
        }
        savePreference(context, () => settings.update(thumbnailQuality: value));
      },
      child: ListTile(
        leading: const Icon(Icons.photo_outlined),
        title: Text(s.optionsThumbnailQuality),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(qualityLabel(settings.effectiveThumbnailQuality)),
            Text(s.optionsThumbnailQualityHint),
          ],
        ),
        enabled: !forced,
        trailing: const Icon(Icons.arrow_drop_down_rounded),
      ),
    ),
    SwitchListTile.adaptive(
      secondary: const Icon(Icons.touch_app_rounded),
      title: Text(s.optionsDisableHaptics),
      subtitle: Text(s.optionsDisableHapticsHint),
      value: settings.hapticsDisabled,
      onChanged: forced
          ? null
          : (v) => savePreference(
              context,
              () => settings.update(disableHapticFeedback: v),
            ),
    ),
    SwitchListTile.adaptive(
      secondary: const Icon(Icons.autorenew_rounded),
      title: Text(s.optionsDisableLoadingAnimations),
      subtitle: Text(s.optionsDisableLoadingAnimationsHint),
      value: settings.staticLoading,
      onChanged: settings.reduceMotion
          ? null
          : (v) => savePreference(
              context,
              () => settings.update(disableLoadingAnimations: v),
            ),
    ),
    SwitchListTile.adaptive(
      secondary: const Icon(Icons.nights_stay_outlined),
      title: Text(s.optionsShowMira),
      subtitle: Text(s.optionsShowMiraHint),
      value: settings.showMira,
      onChanged: (value) =>
          savePreference(context, () => settings.update(showMira: value)),
    ),
  ];
}

Future<void> showReaderPreferences(
  BuildContext context,
  ReadingPreferences settings,
) => openPreferencePage(
  context,
  settings,
  title: (s) => s.reader,
  observe: () => (
    settings.readerOptions,
    settings.size,
    settings.leading,
    settings.serif,
    settings.appTypeface,
    settings.palette,
    settings.fonts?.active,
    settings.showPageNumber,
    settings.showCurrentTime,
    settings.keepScreenOn,
    settings.preloadNextChapter,
    settings.preloadOnWifi,
  ),
  content: (context) {
    final strings = context.l10n;
    return [
      Padding(
        padding: const EdgeInsets.all(Space.lg),
        child: settings.typeControls,
      ),
      const SizedBox(height: Space.sm),
      SectionHeader(strings.displaySettings),
      SettingsGroup(children: settings.displayControls(context)),
      const SizedBox(height: Space.lg),
      // Reuse the quick sheet's lazy sections, including the full page's
      // appearance controls. Keep the same insets and reading order.
      for (final section in ReaderNavigationControls.sections(
        context,
        settings,
        showBackdrop: true,
      ))
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.lg),
          child: section,
        ),
    ];
  },
);

Future<void> showLeaderboardPreferences(
  BuildContext context,
  ReadingPreferences settings,
) => openPreferencePage(
  context,
  settings,
  title: (s) => s.leaderboard,
  observe: () => (
    settings.leaderboardRefresh,
    settings.donationLeaderboardRefresh,
    settings.savingLeaderboardRefresh,
  ),
  content: (context) => [
    SettingsGroup(
      children: [
        LeaderboardRefreshTile(settings: settings, donations: false),
        LeaderboardRefreshTile(settings: settings, donations: true),
      ],
    ),
  ],
);

Future<void> showLibraryPreferences(
  BuildContext context,
  ReadingPreferences settings,
  LibraryRepository library,
  VoidCallback onChanged,
) => openPreferencePage(
  context,
  settings,
  title: (s) => s.library,
  observe: () => (
    settings.shelfView,
    settings.layout,
    settings.columns,
    settings.landscapeColumns,
    settings.showLibraryFab,
    settings.showCharacterArtInDetails,
    settings.onlyUpdateOnFinding,
    settings.showLastUpdateTime,
    settings.downloadNewChapters,
  ),
  content: (context) {
    final strings = context.l10n;
    final shelf = ShelfView.decode(settings.shelfView);
    final orders = libraryOrders(strings);
    void save(ShelfView next) => savePreference(context, () async {
      await settings.update(shelfView: next.encode());
      if (context.mounted) onChanged();
    });
    return [
      SectionHeader(strings.layout),
      SettingsGroup(
        children: [
          ActionTile(
            icon: Icons.sort_rounded,
            title: strings.sortBy,
            subtitle: orders[shelf.order],
            onTap: () async {
              final chosen = await sheet<ShelfOrder>(
                context,
                RadioGroup<ShelfOrder>(
                  groupValue: shelf.order,
                  onChanged: (value) => Navigator.pop(context, value),
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      SectionHeader(strings.sortBy),
                      for (final entry in orders.entries)
                        RadioListTile<ShelfOrder>(
                          value: entry.key,
                          title: Text(entry.value),
                        ),
                    ],
                  ),
                ),
              );
              if (!context.mounted || chosen == null) return;
              final current = ShelfView.decode(settings.shelfView);
              if (chosen != current.order) save(current.sortBy(chosen));
            },
          ),
          ListTile(
            leading: Icon(
              shelf.ascending ? Icons.arrow_upward : Icons.arrow_downward,
            ),
            title: Text(strings.scheduleDirection),
            subtitle: Text(
              shelf.ascending ? strings.ascending : strings.descending,
            ),
            onTap: () => save(shelf.sortBy(shelf.order)),
          ),
          LibraryDisplayControls(
            layout: settings.layout,
            columns: settings.columns,
            landscapeColumns: settings.landscapeColumns,
            onLandscapeColumnsChanged: (v) => savePreference(
              context,
              () => settings.update(landscapeColumns: v),
            ),
            onLayoutChanged: (v) =>
                savePreference(context, () => settings.update(layout: v)),
            onColumnsChanged: (v) =>
                savePreference(context, () => settings.update(columns: v)),
          ),
        ],
      ),
      const SizedBox(height: Space.lg),
      SectionHeader(strings.badges),
      SettingsGroup(
        children: libraryBadgeControls(
          strings,
          (flag, title) => SwitchListTile.adaptive(
            title: Text(title),
            value: shelf.show(flag),
            onChanged: (_) => save(shelf.toggleDisplay(flag)),
          ),
        ),
      ),
      if (LibraryScheduleControls.supported) ...[
        const SizedBox(height: Space.lg),
        SectionHeader(strings.scheduleLibrary),
        const LibraryScheduleControls(),
      ],
      const SizedBox(height: Space.lg),
      SettingsGroup(
        children: [
          const DefaultCategoryTile(),
          ActionTile(
            icon: Icons.category_outlined,
            title: strings.categories,
            onTap: () async {
              await sheet<Collection>(
                context,
                CollectionsSheet(library: library),
              );
              if (context.mounted) onChanged();
            },
          ),
          ..._libraryDefaults(context, settings, library, onChanged),
          ActionTile(
            icon: Icons.manage_search_rounded,
            title: strings.similarSettings,
            subtitle: strings.similarLocalHint,
            onTap: () => showSimilarPreferences(context, settings),
          ),
        ],
      ),
    ];
  },
);

Future<void> showSimilarPreferences(
  BuildContext context,
  ReadingPreferences settings,
) => openPreferencePage(
  context,
  settings,
  title: (s) => s.similarSettings,
  observe: () => (settings.similarTitles,),
  content: (context) => [_SimilarControls(settings)],
);

class _SimilarControls extends StatefulWidget {
  const _SimilarControls(this.settings);
  final ReadingPreferences settings;

  @override
  State<_SimilarControls> createState() => _SimilarControlsState();
}

class _SimilarControlsState extends State<_SimilarControls> {
  bool saving = false;

  Future<void> _save(SimilarOptions value) async {
    if (saving) return;
    setState(() => saving = true);
    try {
      await savePreference(
        context,
        () => widget.settings.saveSimilarTitles(value),
      );
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final options = widget.settings.similarTitles;
    final enabled = options.enabled && !saving;
    Widget choice<T extends Object>(
      IconData icon,
      String label,
      T value,
      Map<T, String> choices,
      SimilarOptions Function(T selected) change,
    ) => ListTile(
      leading: Icon(icon),
      enabled: enabled,
      title: Text(label),
      subtitle: Text(choices[value]!),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: !enabled
          ? null
          : () async {
              final selected = await sheet<T>(
                context,
                Builder(
                  builder: (sheetContext) => ListView(
                    shrinkWrap: true,
                    padding: Space.sheet,
                    children: [
                      SectionHeader(label),
                      for (final item in choices.entries)
                        ListTile(
                          title: Text(item.value),
                          selected: item.key == value,
                          trailing: item.key == value
                              ? const Icon(Icons.check_rounded)
                              : null,
                          onTap: () => Navigator.pop(sheetContext, item.key),
                        ),
                    ],
                  ),
                ),
              );
              if (mounted && selected != null) await _save(change(selected));
            },
    );
    return SettingsGroup(
      children: [
        SwitchListTile.adaptive(
          secondary: const Icon(Icons.manage_search_rounded),
          title: Text(labels.similarShow),
          subtitle: Text(labels.similarLocalHint),
          value: options.enabled,
          onChanged: saving ? null : (v) => _save(options.copyWith(enabled: v)),
        ),
        SwitchListTile.adaptive(
          secondary: const Icon(Icons.explore_outlined),
          title: Text(labels.similarExplore),
          subtitle: Text(labels.similarExploreHint),
          value: options.exploreOnly,
          onChanged: enabled
              ? (v) => _save(options.copyWith(exploreOnly: v))
              : null,
        ),
        choice<SimilarScope>(
          Icons.hub_outlined,
          labels.similarSource,
          options.source,
          {
            SimilarScope.same: labels.similarSame,
            SimilarScope.other: labels.similarOther,
            SimilarScope.all: labels.similarAll,
          },
          (v) => options.copyWith(source: v),
        ),
        choice<SimilarMatch>(
          Icons.tune_rounded,
          labels.similarMode,
          options.match,
          {
            SimilarMatch.name: labels.similarName,
            SimilarMatch.genre: labels.similarGenre,
            SimilarMatch.category: labels.similarCategory,
          },
          (v) => options.copyWith(match: v),
        ),
        choice<int>(
          Icons.format_list_numbered_rounded,
          labels.similarLimit,
          options.limit,
          {
            for (final n in const [5, 10, 15]) n: labels.formatNumber(n),
          },
          (v) => options.copyWith(limit: v),
        ),
      ],
    );
  }
}

Future<void> showPrivacyPreferences(
  BuildContext context,
  ReadingPreferences settings,
) => openPreferencePage(
  context,
  settings,
  title: (s) => s.securityPrivacy,
  observe: () =>
      (settings.incognito, settings.trackReading, settings.showReadingJourney),
  content: (context) {
    final strings = context.l10n;
    return [
      const SecurityControls(),
      SettingsGroup(
        children: [
          SwitchListTile.adaptive(
            title: Text(strings.incognitoMode),
            subtitle: Text(strings.incognitoSummary),
            value: settings.incognito,
            onChanged: (v) =>
                savePreference(context, () => settings.update(incognito: v)),
          ),
          SwitchListTile.adaptive(
            title: Text(strings.readingStatistics),
            subtitle: Text(strings.readerStatisticsHint),
            value: settings.trackReading,
            onChanged: (v) =>
                savePreference(context, () => settings.update(trackReading: v)),
          ),
          SwitchListTile.adaptive(
            title: Text(strings.journeyTitle),
            subtitle: Text(strings.journeySummary),
            value: settings.trackReading && settings.showReadingJourney,
            onChanged: settings.trackReading
                ? (v) => savePreference(
                    context,
                    () => settings.update(showReadingJourney: v),
                  )
                : null,
          ),
          if (context
                  .dependOnInheritedWidgetOfExactType<DownloadScope>()
                  ?.downloads
                  .registry
              case final registry?)
            SourceVisibilityTile(registry: registry),
        ],
      ),
    ];
  },
);

const _accentPresets = <int>[
  0xFFC8941E,
  0xFF0057CE,
  0xFF146E36,
  0xFFA81C3E,
  0xFF6750A4,
  0xFF006A6A,
];

final _hexDigits = RegExp(r'^[0-9a-fA-F]{6}$');

int? _parseHexColor(String input) {
  final raw = input.trim();
  final trimmed = raw.startsWith('#') ? raw.substring(1) : raw;
  if (!_hexDigits.hasMatch(trimmed)) return null;
  final rgb = int.tryParse(trimmed, radix: 16);
  if (rgb == null) return null;
  return 0xFF000000 | rgb;
}

String _formatHexColor(int color) =>
    '#${(color & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

class _AppFontTile extends StatelessWidget {
  const _AppFontTile({required this.settings});
  final ReadingPreferences settings;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final current = settings.appTypeface;
    return ActionTile(
      icon: Icons.text_fields_rounded,
      title: s.appearanceAppFont,
      subtitle: current == AppTypeface.reader
          ? s.communityPair(
              s.appearanceFollowReader,
              settings.fonts?.active?.name ?? settings.appFontFamily(current),
            )
          : settings.appFontFamily(current),
      onTap: () async {
        final chosen = await sheet<AppTypeface>(
          context,
          _AppFontPicker(settings: settings),
        );
        if (!context.mounted ||
            chosen == null ||
            chosen == settings.appTypeface) {
          return;
        }
        await savePreference(
          context,
          () => settings.update(appTypeface: chosen),
        );
      },
    );
  }
}

/// Only preview faces already available in the renderer. Following the
/// reader is a live choice, separate from selecting or importing a reader font.
class _AppFontPicker extends StatefulWidget {
  const _AppFontPicker({required this.settings});
  final ReadingPreferences settings;
  @override
  State<_AppFontPicker> createState() => _AppFontPickerState();
}

class _AppFontPickerState extends State<_AppFontPicker> {
  final _search = TextEditingController();
  bool _preview = true;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final settings = widget.settings;
    final query = _search.text.trim().toLowerCase();
    String name(AppTypeface face) => face == AppTypeface.reader
        ? s.communityPair(
            s.appearanceFollowReader,
            settings.fonts?.active?.name ?? settings.appFontFamily(face),
          )
        : settings.appFontFamily(face);
    final faces = [
      for (final face in AppTypeface.values)
        if (name(face).toLowerCase().contains(query)) face,
    ];
    return ListView(
      padding: Space.sheet,
      shrinkWrap: true,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                s.appearanceAppFont,
                style: theme.textTheme.titleLarge,
              ),
            ),
            IconButton(
              tooltip: s.fontPreview,
              isSelected: _preview,
              icon: const Icon(Icons.visibility_off_outlined),
              selectedIcon: const Icon(Icons.visibility_outlined),
              onPressed: () => setState(() => _preview = !_preview),
            ),
            const CloseButton(),
          ],
        ),
        Text(s.appearanceFontHint, style: theme.textTheme.bodyMedium),
        const SizedBox(height: Space.md),
        TextField(
          controller: _search,
          onTapOutside: (_) => FocusScope.of(context).unfocus(),
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: s.readerFontHint,
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: _search.text.isEmpty
                ? null
                : IconButton(
                    tooltip: s.clearSearch,
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => setState(_search.clear),
                  ),
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: Space.sm),
        if (faces.isEmpty)
          Text(s.noMatchesFound)
        else
          RadioGroup<AppTypeface>(
            groupValue: settings.appTypeface,
            onChanged: (face) {
              if (face != null) Navigator.pop(context, face);
            },
            child: Column(
              children: [
                for (final face in faces)
                  RadioListTile<AppTypeface>(
                    key: ValueKey('app-font-${face.name}'),
                    value: face,
                    contentPadding: EdgeInsets.zero,
                    title: Text(name(face)),
                    subtitle: !_preview
                        ? null
                        : Text(
                            s.readerFontExample,
                            style: theme.textTheme.bodyLarge?.copyWith(
                              fontFamily: settings.appFontFamily(face),
                              fontFamilyFallback: ReaderDesign.proseFallback,
                            ),
                          ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _PreferenceSegments<T> extends StatelessWidget {
  const _PreferenceSegments({
    this.groupKey,
    required this.options,
    required this.selected,
    required this.onChanged,
  });
  final Key? groupKey;
  final Map<T, String> options;
  final T selected;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.textScalerOf(context).scale(14);
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth < size * 21 ||
            options.values.any((label) => label.length > 10)) {
          return Wrap(
            key: groupKey,
            spacing: Space.sm,
            runSpacing: Space.xs,
            children: [
              for (final item in options.entries)
                ChoiceChip(
                  label: Text(item.value),
                  selected: selected == item.key,
                  onSelected: (active) {
                    if (active) onChanged(item.key);
                  },
                ),
            ],
          );
        }
        return SegmentedButton<T>(
          key: groupKey,
          segments: [
            for (final item in options.entries)
              ButtonSegment<T>(value: item.key, label: Text(item.value)),
          ],
          selected: {selected},
          onSelectionChanged: (choices) {
            if (choices.first != selected) onChanged(choices.first);
          },
        );
      },
    );
  }
}

class _FilterableAppearanceChoices extends StatefulWidget {
  const _FilterableAppearanceChoices({required this.settings});

  final ReadingPreferences settings;

  @override
  State<_FilterableAppearanceChoices> createState() =>
      _FilterableAppearanceChoicesState();
}

class _FilterableAppearanceChoicesState
    extends State<_FilterableAppearanceChoices> {
  Brightness? _filter;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final settings = widget.settings;
    final active = settings.pluginThemeKey == null
        ? null
        : PluginScope.enabledOf(context)
              .where(
                (plugin) =>
                    plugin.selectionKey == settings.pluginThemeKey &&
                    plugin.hasTheme,
              )
              .firstOrNull;
    Future<void> choose(Palette value) => settings.update(palette: value);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            s.readerOptionValue(
              s.theme,
              active?.name ?? paletteLabel(context, settings.palette),
            ),
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        const SizedBox(height: Space.sm),
        _PreferenceSegments<Brightness?>(
          groupKey: const Key('appearance-theme-filter'),
          selected: _filter,
          options: {
            null: s.optionsThemeFilterAll,
            Brightness.light: s.optionsThemeFilterLight,
            Brightness.dark: s.optionsThemeFilterDark,
          },
          onChanged: (value) => setState(() => _filter = value),
        ),
        const SizedBox(height: Space.sm),
        for (final brightness in Brightness.values.reversed)
          if (_filter == null || _filter == brightness)
            _PaletteCarousel(
              key: ValueKey(brightness),
              brightness: brightness,
              value: settings.palette,
              onChanged: choose,
            ),
        AppearanceChoices(
          showReference: false,
          brightnessFilter: _filter,
          value: settings.palette,
          onChanged: choose,
          pluginThemeKey: settings.pluginThemeKey,
          onPluginChanged: (key) => settings.update(pluginThemeKey: key),
        ),
      ],
    );
  }
}

class _PaletteCarousel extends StatelessWidget {
  const _PaletteCarousel({
    super.key,
    required this.brightness,
    required this.value,
    required this.onChanged,
  });
  final Brightness brightness;
  final Palette value;
  final Future<void> Function(Palette) onChanged;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final dark = brightness == Brightness.dark;
    final platform = MediaQuery.platformBrightnessOf(context);
    final fontSize = MediaQuery.textScalerOf(context).scale(14);
    final tileWidth = (fontSize * 8).clamp(120.0, 192.0).toDouble();
    final palettes = Palette.reference
        .where((choice) => ReaderDesign.isDark(choice, platform) == dark)
        .toList(growable: false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: Space.lg),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: Space.sm,
          children: [
            Semantics(
              header: true,
              child: Text(
                dark ? s.appearanceDarkThemes : s.appearanceLightThemes,
                style: theme.textTheme.titleSmall,
              ),
            ),
            Text(
              s.appearanceThemeCount(palettes.length),
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
        const SizedBox(height: Space.sm),
        SizedBox(
          height: 172 + fontSize * 3,
          child: ListView.builder(
            key: PageStorageKey(brightness),
            primary: false,
            scrollDirection: Axis.horizontal,
            itemCount: palettes.length,
            itemExtent: tileWidth + Space.md,
            itemBuilder: (context, index) {
              final choice = palettes[index];
              final name = paletteLabel(context, choice);
              final selected = value == choice;
              final swatch = ReaderDesign.swatch(choice, platform);
              return Semantics(
                key: ValueKey(choice),
                selected: selected,
                button: true,
                label: name,
                child: InkWell(
                  borderRadius: Space.control,
                  onTap: () => savePreference(context, () => onChanged(choice)),
                  child: ExcludeSemantics(
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(end: Space.md),
                      child: Column(
                        children: [
                          _ThemePhone(
                            dark: dark,
                            selected: selected,
                            surface: swatch.surface,
                            primary: swatch.primary,
                          ),
                          const SizedBox(height: Space.xs),
                          Text(
                            name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelMedium,
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// A decorative miniature. The parent provides its accessible name and action.
class _ThemePhone extends StatelessWidget {
  const _ThemePhone({
    required this.dark,
    required this.selected,
    required this.surface,
    required this.primary,
  });

  final bool dark;
  final bool selected;
  final Color surface;
  final Color primary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ink = dark ? Colors.white : Colors.black;
    final onPrimary =
        ThemeData.estimateBrightnessForColor(primary) == Brightness.dark
        ? Colors.white
        : Colors.black;
    final colors = theme.colorScheme;
    Widget line(double width) => Container(
      height: 5,
      width: width,
      decoration: BoxDecoration(
        color: ink.withValues(alpha: .48),
        borderRadius: BorderRadius.circular(4),
      ),
    );
    // The accessible name and scaled label live outside the decorative sample.
    return MediaQuery.withNoTextScaling(
      child: Container(
        height: 166,
        padding: const EdgeInsets.all(Space.sm),
        decoration: BoxDecoration(
          color: surface,
          borderRadius: Space.control,
          border: Border.all(
            color: selected ? colors.primary : colors.outlineVariant,
            width: selected ? 3 : 1,
          ),
        ),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    context.l10n.library,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(color: ink),
                  ),
                ),
                const SizedBox(width: Space.xs),
                Icon(Icons.search_rounded, color: ink, size: 15),
              ],
            ),
            const SizedBox(height: Space.sm),
            for (final width in const [44.0, 34.0])
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: Space.xs),
                  child: Row(
                    children: [
                      Expanded(
                        child: Container(
                          decoration: BoxDecoration(
                            color: primary.withValues(alpha: .24),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Center(
                            child: Icon(
                              Icons.menu_book_rounded,
                              size: 16,
                              color: primary,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: Space.sm),
                      SizedBox(
                        width: 52,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            line(width),
                            const SizedBox(height: Space.xs),
                            line(24),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: Space.xs),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Icon(Icons.collections_bookmark_outlined, size: 16, color: ink),
                Icon(Icons.history_rounded, size: 16, color: ink),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: primary,
                    shape: BoxShape.circle,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(Space.xs),
                    child: Icon(
                      selected ? Icons.check_rounded : Icons.add_rounded,
                      size: 18,
                      color: onPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _AccentRow extends StatelessWidget {
  const _AccentRow({
    super.key,
    required this.title,
    required this.inherited,
    required this.selected,
    required this.onSelect,
  });
  final String title;
  final Color inherited;
  final int? selected;
  final ValueChanged<int?> onSelect;

  @override
  Widget build(BuildContext context) {
    final color = selected ?? inherited.toARGB32();
    return ListTile(
      title: Text(title),
      subtitle: Text(_formatHexColor(color), textDirection: TextDirection.ltr),
      trailing: _ColorDot(color, diameter: 36),
      onTap: () async {
        // A dismissed sheet returns null. A selected default returns a record
        // with a null color so Back never resets a previously chosen accent.
        final result = await sheet<({int? color})>(
          context,
          _ColorPalettePicker(title: title, selected: selected, initial: color),
        );
        if (context.mounted && result != null && result.color != selected) {
          onSelect(result.color);
        }
      },
    );
  }
}

class _ColorDot extends StatelessWidget {
  const _ColorDot(this.color, {this.diameter = 18});
  final int color;
  final double diameter;

  @override
  Widget build(BuildContext context) => Container(
    width: diameter,
    height: diameter,
    decoration: BoxDecoration(
      color: Color(color),
      shape: BoxShape.circle,
      border: Border.all(color: Theme.of(context).colorScheme.outline),
    ),
  );
}

class _ColorPalettePicker extends StatefulWidget {
  const _ColorPalettePicker({
    required this.title,
    required this.selected,
    required this.initial,
  });
  final String title;
  final int? selected;
  final int initial;

  @override
  State<_ColorPalettePicker> createState() => _ColorPalettePickerState();
}

class _ColorPalettePickerState extends State<_ColorPalettePicker> {
  late final _controller = TextEditingController(
    text: _formatHexColor(widget.initial),
  );
  bool _invalid = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _choose(int? color) {
    if (ModalRoute.isCurrentOf(context) == true) {
      Navigator.pop<({int? color})>(context, (color: color));
    }
  }

  void _submit() {
    final color = _parseHexColor(_controller.text);
    if (color == null) {
      setState(() => _invalid = true);
    } else {
      _choose(color);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(widget.title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: Space.md),
          Wrap(
            spacing: Space.sm,
            runSpacing: Space.xs,
            children: [
              ChoiceChip(
                label: Text(s.optionsAccentDefault),
                selected: widget.selected == null,
                onSelected: (_) => _choose(null),
              ),
              for (final color in _accentPresets)
                ChoiceChip(
                  avatar: _ColorDot(color),
                  label: Text(
                    _formatHexColor(color),
                    textDirection: TextDirection.ltr,
                  ),
                  selected: widget.selected == color,
                  onSelected: (_) => _choose(color),
                ),
            ],
          ),
          const SizedBox(height: Space.md),
          TextField(
            controller: _controller,
            textDirection: TextDirection.ltr,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: s.optionsAccentCustomHex,
              hintText: s.optionsAccentHexHint,
              errorText: _invalid ? s.optionsAccentHexInvalid : null,
              errorMaxLines: 5,
              suffixIcon: ValueListenableBuilder<TextEditingValue>(
                valueListenable: _controller,
                builder: (_, input, _) {
                  final color = _parseHexColor(input.text);
                  return Center(
                    widthFactor: 1,
                    heightFactor: 1,
                    child: color == null
                        ? const Icon(Icons.colorize_rounded)
                        : _ColorDot(color, diameter: 24),
                  );
                },
              ),
            ),
            onChanged: (_) {
              if (_invalid) setState(() => _invalid = false);
            },
            onSubmitted: (_) => _submit(),
          ),
          const SizedBox(height: Space.lg),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: Space.sm,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(s.cancel),
              ),
              FilledButton(onPressed: _submit, child: Text(s.apply)),
            ],
          ),
        ],
      ),
    );
  }
}

class _ThemeManagementActions extends StatelessWidget {
  const _ThemeManagementActions({required this.settings});
  final ReadingPreferences settings;

  Future<void> _showSaveDialog(BuildContext context) async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _SaveThemeDialog(settings: settings),
    );
    if (name != null && context.mounted) {
      notify(context, context.l10n.optionsThemeSaved(name));
    }
  }

  Future<void> _showImportDialog(BuildContext context) async {
    final imported = await showDialog<bool>(
      context: context,
      builder: (_) => _ImportThemeDialog(settings: settings),
    );
    if (imported == true && context.mounted) {
      notify(context, context.l10n.optionsThemeImported);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final saved = settings.savedThemes;
    final outline = Theme.of(context).colorScheme.outlineVariant;
    final platform = MediaQuery.platformBrightnessOf(context);
    final pluginColors = {
      if (saved.isNotEmpty)
        for (final plugin in PluginScope.enabledOf(context))
          plugin.selectionKey: plugin.primaryFor(platform),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (saved.isNotEmpty) ...[
          Text(
            s.optionsSavedThemes,
            style: Theme.of(context).textTheme.labelLarge,
          ),
          const SizedBox(height: Space.sm),
          Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              for (final theme in saved)
                InputChip(
                  avatar: Container(
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      color: theme.customPrimaryColor == null
                          ? pluginColors[theme.pluginThemeKey] ??
                                ReaderDesign.swatch(
                                  theme.palette,
                                  platform,
                                ).primary
                          : Color(theme.customPrimaryColor!),
                      shape: BoxShape.circle,
                      border: Border.all(color: outline),
                    ),
                  ),
                  tooltip: theme.name,
                  label: Text(
                    theme.name,
                    textDirection: context.labelDirection(theme.name),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onPressed: () => savePreference(context, () async {
                    await settings.applySavedTheme(theme);
                    if (context.mounted) {
                      notify(
                        context,
                        context.l10n.optionsThemeApplied(theme.name),
                      );
                    }
                  }),
                  deleteButtonTooltipMessage: s.deleteCustomTheme,
                  onDeleted: () async {
                    final remove = await confirmReaderAction(
                      context,
                      s.deleteCustomTheme,
                      theme.name,
                      action: s.delete,
                    );
                    if (!context.mounted ||
                        !remove ||
                        !settings.savedThemes.contains(theme)) {
                      return;
                    }
                    await savePreference(context, () async {
                      await settings.deleteSavedTheme(theme.name);
                      if (context.mounted) {
                        notify(context, context.l10n.themeWasDeleted);
                      }
                    });
                  },
                ),
            ],
          ),
          const SizedBox(height: Space.md),
        ],
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.sm,
          children: [
            FilledButton.tonalIcon(
              onPressed: () => copyText(
                context,
                settings.exportThemeJson(),
                success: s.optionsThemeExported,
              ),
              icon: const Icon(Icons.upload_rounded),
              label: Text(s.optionsExportTheme),
            ),
            OutlinedButton.icon(
              onPressed: () => _showSaveDialog(context),
              icon: const Icon(Icons.bookmark_add_outlined),
              label: Text(s.optionsSaveTheme),
            ),
            OutlinedButton.icon(
              onPressed: saved.isEmpty
                  ? null
                  : () => copyText(
                      context,
                      settings.exportAllThemesJson(),
                      success: s.optionsThemesBackedUp,
                    ),
              icon: const Icon(Icons.collections_bookmark_outlined),
              label: Text(s.optionsBackupAllThemes),
            ),
            OutlinedButton.icon(
              onPressed: () => _showImportDialog(context),
              icon: const Icon(Icons.download_rounded),
              label: Text(s.optionsImportTheme),
            ),
          ],
        ),
      ],
    );
  }
}

class _SaveThemeDialog extends StatefulWidget {
  const _SaveThemeDialog({required this.settings});
  final ReadingPreferences settings;

  @override
  State<_SaveThemeDialog> createState() => _SaveThemeDialogState();
}

class _SaveThemeDialogState extends State<_SaveThemeDialog> {
  final _controller = TextEditingController();
  bool _saving = false;
  bool _failed = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final name = _controller.text.trim();
    if (_saving) return;
    if (name.isEmpty) {
      setState(() => _failed = true);
      return;
    }
    setState(() {
      _saving = true;
      _failed = false;
    });
    bool ok;
    try {
      ok = await widget.settings.saveCurrentTheme(name);
    } on Object {
      ok = false;
    }
    if (!mounted) return;
    if (ok && ModalRoute.isCurrentOf(context) == true) {
      Navigator.pop(context, name);
    } else {
      setState(() {
        _saving = false;
        _failed = !ok;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return AlertDialog(
      scrollable: true,
      title: Text(s.optionsSaveTheme),
      content: TextField(
        controller: _controller,
        autofocus: true,
        enabled: !_saving,
        maxLength: 48,
        decoration: InputDecoration(
          hintText: s.optionsSaveThemeHint,
          errorText: _failed ? s.appearanceSaveFailed : null,
          errorMaxLines: 6,
        ),
        onChanged: (_) {
          if (_failed) setState(() => _failed = false);
        },
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: Text(s.cancel),
        ),
        FilledButton(onPressed: _saving ? null : _submit, child: Text(s.save)),
      ],
    );
  }
}

class _ImportThemeDialog extends StatefulWidget {
  const _ImportThemeDialog({required this.settings});
  final ReadingPreferences settings;

  @override
  State<_ImportThemeDialog> createState() => _ImportThemeDialogState();
}

class _ImportThemeDialogState extends State<_ImportThemeDialog> {
  final _controller = TextEditingController();
  String? _errorText;
  bool _saving = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _errorText = null;
    });
    bool ok;
    var failed = false;
    try {
      ok = await widget.settings.importThemeJson(_controller.text);
    } on Object {
      ok = false;
      failed = true;
    }
    if (!mounted) return;
    if (ok && ModalRoute.isCurrentOf(context) == true) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _saving = false;
        _errorText = ok
            ? null
            : failed
            ? context.l10n.appearanceImportFailed
            : context.l10n.optionsThemeInvalid;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return AlertDialog(
      scrollable: true,
      title: Text(s.optionsImportTheme),
      content: TextField(
        controller: _controller,
        enabled: !_saving,
        autocorrect: false,
        enableSuggestions: false,
        minLines: 3,
        maxLines: 6,
        textDirection: TextDirection.ltr,
        decoration: InputDecoration(
          hintText: s.optionsImportThemeHint,
          errorText: _errorText,
          errorMaxLines: 6,
        ),
        onChanged: (_) {
          if (_errorText != null) setState(() => _errorText = null);
        },
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: Text(s.cancel),
        ),
        FilledButton(
          onPressed: _saving ? null : _submit,
          child: Text(s.optionsImportTheme),
        ),
      ],
    );
  }
}
