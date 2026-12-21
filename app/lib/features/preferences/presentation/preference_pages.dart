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
import '../../sources/presentation/source_visibility_tile.dart';
import '../../security/presentation/security_controls.dart';
import '../../library/presentation/collections_sheet.dart';
import 'library_display.dart';
import 'leaderboard_refresh_tile.dart';
import 'reader_controls.dart';

/// Build inside each route so changing language, theme or preferences also
/// refreshes pages already in the navigation stack.
Future<void> openPreferencePage(
  BuildContext context,
  ReadingPreferences settings, {
  required String Function(AppStrings) title,
  required List<Widget> Function(BuildContext) content,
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
            child: ListenableBuilder(
              listenable: settings,
              builder: (context, _) => ListView(
                padding: const EdgeInsets.fromLTRB(
                  Space.lg,
                  Space.sm,
                  Space.lg,
                  Space.xl,
                ),
                children: content(context),
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

Future<void> showAppearancePreferences(
  BuildContext context,
  ReadingPreferences settings,
) => openPreferencePage(
  context,
  settings,
  title: (s) => s.appearance,
  content: (context) {
    final strings = context.l10n;
    return [
      SectionHeader(strings.theme),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.lg),
        child: _FilterableAppearanceChoices(
          value: settings.palette,
          onChanged: (value) => settings.update(palette: value),
        ),
      ),
      const SizedBox(height: Space.sm),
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
          SwitchListTile.adaptive(
            title: Text(strings.optionsTrueBlack),
            subtitle: Text(strings.optionsTrueBlackHint),
            value: settings.trueBlackMode,
            onChanged: (v) => savePreference(
              context,
              () => settings.update(trueBlackMode: v),
            ),
          ),
        ],
      ),
      const SizedBox(height: Space.lg),
      SectionHeader(strings.appearanceAppFont),
      SettingsGroup(
        children: [
          for (final face in AppTypeface.values)
            ListTile(
              key: ValueKey('app-font-${face.name}'),
              selected: settings.appTypeface == face,
              title: Text(
                face == AppTypeface.reader
                    ? strings.appearanceFollowReader
                    : settings.appFontFamily(face),
                style: TextStyle(fontFamily: settings.appFontFamily(face)),
              ),
              subtitle: face == AppTypeface.reader
                  ? Text(
                      settings.fonts?.active?.name ?? settings.appFontFamily(face),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    )
                  : null,
              trailing: settings.appTypeface == face
                  ? const Icon(Icons.check_rounded)
                  : null,
              onTap: () => savePreference(
                context,
                () => settings.update(appTypeface: face),
              ),
            ),
        ],
      ),
      const SizedBox(height: Space.lg),
      SectionHeader(strings.optionsAccentColor),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.lg),
        child: _ColorPalettePicker(
          key: const Key('appearance-primary-color'),
          selected: settings.customPrimaryColor,
          onSelect: (color) => savePreference(
            context,
            () => color == null
                ? settings.update(clearCustomPrimary: true)
                : settings.update(customPrimaryColor: color),
          ),
        ),
      ),
      const SizedBox(height: Space.lg),
      SectionHeader(strings.optionsSecondaryColor),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.lg),
        child: _ColorPalettePicker(
          key: const Key('appearance-secondary-color'),
          selected: settings.customSecondaryColor,
          onSelect: (color) => savePreference(
            context,
            () => color == null
                ? settings.update(clearCustomSecondary: true)
                : settings.update(customSecondaryColor: color),
          ),
        ),
      ),
      const SizedBox(height: Space.lg),
      SectionHeader(strings.appearanceToolbar),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.lg),
        child: _ColorPalettePicker(
          key: const Key('appearance-toolbar-color'),
          selected: settings.customToolbarColor,
          onSelect: (color) => savePreference(
            context,
            () => color == null
                ? settings.update(clearCustomToolbar: true)
                : settings.update(customToolbarColor: color),
          ),
        ),
      ),
      const SizedBox(height: Space.lg),
      SectionHeader(strings.optionsThemeManagement),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.lg),
        child: _ThemeManagementActions(settings: settings),
      ),
      const SizedBox(height: Space.lg),
      SettingsGroup(
        children: [
          ActionTile(
            icon: Icons.language_rounded,
            title: strings.appLanguage,
            subtitle: strings.languageName(settings.languageTag),
            onTap: () => showLanguagePicker(
              context,
              selected: settings.languageTag,
              onSelected: (tag) => savePreference(
                context,
                () => settings.update(languageTag: tag),
              ),
            ),
          ),
        ],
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
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.lg),
        child: SegmentedButton<RelativeTimeMode>(
          segments: [
            ButtonSegment(
              value: RelativeTimeMode.off,
              label: Text(strings.optionsRelativeTimeOff),
            ),
            ButtonSegment(
              value: RelativeTimeMode.short,
              label: Text(strings.optionsRelativeTimeShort),
            ),
            ButtonSegment(
              value: RelativeTimeMode.long,
              label: Text(strings.optionsRelativeTimeLong),
            ),
          ],
          selected: {settings.relativeTime},
          onSelectionChanged: (selection) => savePreference(
            context,
            () => settings.update(relativeTime: selection.first),
          ),
        ),
      ),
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
  content: (context) {
    final strings = context.l10n;
    String qualityLabel(ThumbnailQuality q) => switch (q) {
      ThumbnailQuality.low => strings.optionsThumbnailLow,
      ThumbnailQuality.medium => strings.optionsThumbnailMedium,
      ThumbnailQuality.high => strings.optionsThumbnailHigh,
      ThumbnailQuality.ultra => strings.optionsThumbnailUltra,
    };
    return [
      SettingsGroup(
        children: [
          SwitchListTile.adaptive(
            title: Text(strings.optionsMaxPerformance),
            subtitle: Text(strings.optionsMaxPerformanceHint),
            value: settings.maxPerformanceMode,
            onChanged: (v) => savePreference(
              context,
              () => settings.update(maxPerformanceMode: v),
            ),
          ),
          SwitchListTile.adaptive(
            title: Text(strings.optionsDisableHaptics),
            subtitle: Text(strings.optionsDisableHapticsHint),
            value: settings.disableHapticFeedback,
            onChanged: (v) => savePreference(
              context,
              () => settings.update(disableHapticFeedback: v),
            ),
          ),
          SwitchListTile.adaptive(
            title: Text(strings.optionsDisableLoadingAnimations),
            subtitle: Text(strings.optionsDisableLoadingAnimationsHint),
            value: settings.disableLoadingAnimations,
            onChanged: (v) => savePreference(
              context,
              () => settings.update(disableLoadingAnimations: v),
            ),
          ),
        ],
      ),
      const SizedBox(height: Space.lg),
      SectionHeader(strings.optionsThumbnailQuality),
      Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Space.lg,
          vertical: Space.xs,
        ),
        child: Text(
          strings.optionsThumbnailQualityHint,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ),
      SettingsGroup(
        children: [
          for (final quality in ThumbnailQuality.values)
            ListTile(
              title: Text(qualityLabel(quality)),
              trailing: settings.thumbnailQuality == quality
                  ? Icon(
                      Icons.check_rounded,
                      color: Theme.of(context).colorScheme.primary,
                    )
                  : null,
              selected: settings.thumbnailQuality == quality,
              onTap: () => savePreference(
                context,
                () => settings.update(thumbnailQuality: quality),
              ),
            ),
        ],
      ),
    ];
  },
);

Future<void> showReaderPreferences(
  BuildContext context,
  ReadingPreferences settings,
) => openPreferencePage(
  context,
  settings,
  title: (s) => s.reader,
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
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.lg),
        child: ReaderNavigationControls(settings: settings),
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
  content: (context) {
    final shelf = ShelfView.decode(settings.shelfView);
    final strings = context.l10n;
    return [
      SectionHeader(strings.layout),
      SettingsGroup(
        children: [
          LibraryDisplayControls(
            layout: settings.layout,
            columns: settings.columns,
            onLayoutChanged: (v) =>
                savePreference(context, () => settings.update(layout: v)),
            onColumnsChanged: (v) =>
                savePreference(context, () => settings.update(columns: v)),
          ),
        ],
      ),
      const SizedBox(height: Space.lg),
      SettingsGroup(
        children: [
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
            onChanged: (v) => savePreference(
              context,
              () => settings.update(showLastUpdateTime: v),
            ),
          ),
          SwitchListTile.adaptive(
            secondary: const Icon(Icons.play_circle_outline_rounded),
            title: Text(strings.optionsLibraryFab),
            subtitle: Text(strings.optionsLibraryFabHint),
            value: settings.showLibraryFab,
            onChanged: (v) => savePreference(
              context,
              () => settings.update(showLibraryFab: v),
            ),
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
          ActionTile(
            icon: Icons.manage_search_rounded,
            title: strings.similarSettings,
            subtitle: strings.similarLocalHint,
            onTap: () => showSimilarPreferences(context, settings),
          ),
          SwitchListTile.adaptive(
            secondary: const Icon(Icons.exit_to_app_rounded),
            title: Text(strings.optionsConfirmExit),
            subtitle: Text(strings.optionsConfirmExitHint),
            value: settings.confirmExit,
            onChanged: (v) =>
                savePreference(context, () => settings.update(confirmExit: v)),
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
      await savePreference(context, () => widget.settings.saveSimilarTitles(value));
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
      onTap: !enabled ? null : () async {
        final selected = await sheet<T>(
          context,
          Builder(builder: (sheetContext) => ListView(
            shrinkWrap: true,
            padding: Space.sheet,
            children: [
              SectionHeader(label),
              for (final item in choices.entries)
                ListTile(
                  title: Text(item.value),
                  selected: item.key == value,
                  trailing: item.key == value ? const Icon(Icons.check_rounded) : null,
                  onTap: () => Navigator.pop(sheetContext, item.key),
                ),
            ],
          )),
        );
        if (mounted && selected != null) await _save(change(selected));
      },
    );
    return SettingsGroup(children: [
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
        onChanged: enabled ? (v) => _save(options.copyWith(exploreOnly: v)) : null,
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
        {for (final n in const [5, 10, 15]) n: labels.formatNumber(n)},
        (v) => options.copyWith(limit: v),
      ),
    ]);
  }
}

Future<void> showPrivacyPreferences(
  BuildContext context,
  ReadingPreferences settings,
) => openPreferencePage(
  context,
  settings,
  title: (s) => s.securityPrivacy,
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
          if (context
                  .getInheritedWidgetOfExactType<DownloadScope>()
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

int? _parseHexColor(String input) {
  final trimmed = input.trim().replaceFirst('#', '');
  if (!RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(trimmed)) return null;
  final rgb = int.tryParse(trimmed, radix: 16);
  if (rgb == null) return null;
  return 0xFF000000 | rgb;
}

String _formatHexColor(int color) =>
    '#${(color & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

class _FilterableAppearanceChoices extends StatefulWidget {
  const _FilterableAppearanceChoices({
    required this.value,
    required this.onChanged,
  });

  final Palette value;
  final Future<void> Function(Palette) onChanged;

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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SegmentedButton<Brightness?>(
          key: const Key('appearance-theme-filter'),
          segments: [
            ButtonSegment(value: null, label: Text(s.optionsThemeFilterAll)),
            ButtonSegment(
              value: Brightness.light,
              label: Text(s.optionsThemeFilterLight),
            ),
            ButtonSegment(
              value: Brightness.dark,
              label: Text(s.optionsThemeFilterDark),
            ),
          ],
          selected: {_filter},
          onSelectionChanged: (selection) =>
              setState(() => _filter = selection.first),
        ),
        const SizedBox(height: Space.sm),
        AppearanceChoices(
          value: widget.value,
          onChanged: widget.onChanged,
          brightnessFilter: _filter,
        ),
      ],
    );
  }
}

class _ColorPalettePicker extends StatelessWidget {
  const _ColorPalettePicker({
    super.key,
    required this.selected,
    required this.onSelect,
  });

  final int? selected;
  final ValueChanged<int?> onSelect;

  Future<void> _showHexDialog(BuildContext context) async {
    final chosen = await showDialog<int>(
      context: context,
      builder: (_) => _HexColorDialog(initialColor: selected),
    );
    if (chosen != null && context.mounted) {
      onSelect(chosen);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final outline = Theme.of(context).colorScheme.outlineVariant;
    Widget dot(int color) => Container(
      width: 18,
      height: 18,
      decoration: BoxDecoration(
        color: Color(color),
        shape: BoxShape.circle,
        border: Border.all(color: outline),
      ),
    );
    return Wrap(
      spacing: Space.sm,
      runSpacing: Space.sm,
      children: [
        ChoiceChip(
          label: Text(s.optionsAccentDefault),
          selected: selected == null,
          onSelected: (on) {
            if (on) onSelect(null);
          },
        ),
        for (final color in _accentPresets)
          ChoiceChip(
            avatar: dot(color),
            label: Text(_formatHexColor(color)),
            selected: selected == color,
            onSelected: (on) {
              if (on) onSelect(color);
            },
          ),
        ActionChip(
          avatar: selected != null && !_accentPresets.contains(selected)
              ? dot(selected!)
              : const Icon(Icons.colorize_rounded, size: 16),
          label: Text(
            selected != null && !_accentPresets.contains(selected)
                ? _formatHexColor(selected!)
                : s.optionsAccentCustomHex,
          ),
          onPressed: () => _showHexDialog(context),
        ),
      ],
    );
  }
}

class _HexColorDialog extends StatefulWidget {
  const _HexColorDialog({required this.initialColor});
  final int? initialColor;

  @override
  State<_HexColorDialog> createState() => _HexColorDialogState();
}

class _HexColorDialogState extends State<_HexColorDialog> {
  late final _controller = TextEditingController(
    text: widget.initialColor == null
        ? ''
        : _formatHexColor(widget.initialColor!),
  );
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final parsed = _parseHexColor(_controller.text);
    if (parsed == null) {
      setState(() => _errorText = context.l10n.optionsAccentHexInvalid);
      return;
    }
    Navigator.pop(context, parsed);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return AlertDialog(
      title: Text(s.optionsAccentCustomHex),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textDirection: TextDirection.ltr,
        decoration: InputDecoration(
          hintText: s.optionsAccentHexHint,
          errorText: _errorText,
          errorMaxLines: 2,
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.cancel),
        ),
        FilledButton(onPressed: _submit, child: Text(s.apply)),
      ],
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
                      color: Color(
                        theme.customPrimaryColor ??
                            ReaderDesign.swatch(
                              theme.palette,
                              platform,
                            ).primary.toARGB32(),
                      ),
                      shape: BoxShape.circle,
                      border: Border.all(color: outline),
                    ),
                  ),
                  label: Text(theme.name),
                  onPressed: () async {
                    await settings.applySavedTheme(theme);
                    if (context.mounted) {
                      notify(context, s.optionsThemeApplied(theme.name));
                    }
                  },
                  onDeleted: () => settings.deleteSavedTheme(theme.name),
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

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final name = _controller.text.trim();
    if (name.isEmpty || _saving) return;
    setState(() => _saving = true);
    final ok = await widget.settings.saveCurrentTheme(name);
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context, name);
    } else {
      setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return AlertDialog(
      title: Text(s.optionsSaveTheme),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: 48,
        decoration: InputDecoration(hintText: s.optionsSaveThemeHint),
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
    final ok = await widget.settings.importThemeJson(_controller.text);
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _saving = false;
        _errorText = context.l10n.optionsThemeInvalid;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return AlertDialog(
      title: Text(s.optionsImportTheme),
      content: TextField(
        controller: _controller,
        minLines: 3,
        maxLines: 6,
        textDirection: TextDirection.ltr,
        decoration: InputDecoration(
          hintText: s.optionsImportThemeHint,
          errorText: _errorText,
          errorMaxLines: 2,
        ),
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
