import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart' show notify;
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../../preferences/presentation/reader_controls.dart';
import '../../translation/translation.dart';
import '../domain/bilingual.dart';
import '../domain/reader_font.dart';
import 'reader_appearance_controls.dart';
import 'reader_font_choice.dart';
import 'font_browser.dart';

/// IReader 4-tab Reader Settings bottom sheet (`Reader | General | Colors | Fonts`)
/// with horizontal Reading Presets, Bilingual translation toggles, circular
/// background color swatches, and searchable live-preview Fonts list.
class PreferencesSheet extends StatefulWidget {
  const PreferencesSheet({super.key, required this.settings, this.navigation});
  final ReadingPreferences settings;
  final List<Widget> Function(BuildContext, ReadingPreferences)? navigation;

  @override
  State<PreferencesSheet> createState() => _PreferencesSheetState();
}

class _PreferencesSheetState extends State<PreferencesSheet> {
  static const _pages = 4;
  final _fontSearch = TextEditingController();

  @override
  void dispose() {
    _fontSearch.dispose();
    super.dispose();
  }

  Widget _tabBar(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    final strings = context.l10n;
    final labels = [
      strings.reader,
      strings.general,
      strings.readerColors,
      strings.readerFonts,
    ];
    final tabs = DefaultTabController.of(context);
    Widget segment(int index) {
      final selected = tabs.index == index;
      return Expanded(
        child: Semantics(
          button: true,
          selected: selected,
          child: InkWell(
            borderRadius: Space.pill,
            onTap: () => tabs.animateTo(index),
            child: Container(
              alignment: Alignment.center,
              constraints: const BoxConstraints(minHeight: Space.target),
              padding: const EdgeInsets.symmetric(
                vertical: Space.sm,
                horizontal: Space.xs,
              ),
              child: Text(
                labels[index],
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? colors.primary : colors.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget strip(int start, int count) {
      final selected = tabs.index - start;
      return DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest.withValues(alpha: .72),
          borderRadius: Space.pill,
        ),
        child: Padding(
          padding: const EdgeInsets.all(Space.xs),
          child: Stack(
            children: [
              if (selected >= 0 && selected < count)
                Positioned.fill(
                  child: AnimatedAlign(
                    alignment: AlignmentDirectional(
                      2 * selected / (count - 1) - 1,
                      0,
                    ),
                    duration: tabs.animationDuration,
                    curve: Curves.ease,
                    child: FractionallySizedBox(
                      widthFactor: 1 / count,
                      heightFactor: 1,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.surface,
                          borderRadius: Space.pill,
                        ),
                      ),
                    ),
                  ),
                ),
              Material(
                type: MaterialType.transparency,
                child: Row(
                  children: [
                    for (var i = start; i < start + count; i++) segment(i),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    // Follow the reference panel's 74 dp per label at the current text scale.
    final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
    return LayoutBuilder(
      builder: (context, bounds) {
        final count = bounds.maxWidth < 74 * _pages * scale ? 2 : _pages;
        return ListenableBuilder(
          listenable: tabs,
          builder: (context, _) => Column(
            mainAxisSize: MainAxisSize.min,
            spacing: Space.xs,
            children: [
              for (var start = 0; start < labels.length; start += count)
                strip(start, count),
            ],
          ),
        );
      },
    );
  }

  List<Widget> _readerTab(BuildContext context) {
    final settings = widget.settings;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final strings = context.l10n;
    final scale = MediaQuery.textScalerOf(context).scale(16);
    return [
      Text(
        strings.readerPresets,
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w600,
        ),
      ),
      const SizedBox(height: Space.sm),
      SizedBox(
        height: 28 + 4 * scale,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: ReaderPreset.all.length,
          separatorBuilder: (_, _) => const SizedBox(width: Space.sm),
          itemBuilder: (context, i) {
            final preset = ReaderPreset.all[i];
            final selected = settings.matchesPreset(preset);
            final (name, description) = switch (preset.id) {
              ReaderPresetId.standard => (
                strings.readerPresetDefault,
                strings.readerDefaultDetail,
              ),
              ReaderPresetId.comfortable => (
                strings.readerPresetComfort,
                strings.readerComfortDetail,
              ),
              ReaderPresetId.compact => (
                strings.readerPresetCompact,
                strings.readerCompactDetail,
              ),
              ReaderPresetId.eInk => (
                strings.readerInk,
                strings.readerInkDetail,
              ),
              ReaderPresetId.nightFocus => (
                strings.readerPresetNight,
                strings.readerNightDetail,
              ),
            };
            return SizedBox(
              width: 96 + 5 * scale,
              child: Semantics(
                button: true,
                selected: selected,
                child: Material(
                  color: selected
                      ? colors.primaryContainer.withValues(alpha: .62)
                      : colors.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(16),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    key: Key('reader-preset-${preset.id.name}'),
                    onTap: () => savePreference(
                      context,
                      () => settings.applyPreset(preset),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              ExcludeSemantics(
                                child: Text(
                                  strings.readerTypeExample,
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontFamily: preset.serif
                                        ? serifReaderFamily
                                        : null,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelLarge?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (selected)
                                Icon(
                                  Icons.check_rounded,
                                  size: 16,
                                  color: colors.primary,
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Expanded(
                            child: Text(
                              description,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
      const SizedBox(height: Space.sm),
      if (settings.fonts?.active != null) ...[
        Text(strings.readerPresetFontKept, style: theme.textTheme.bodySmall),
        const SizedBox(height: Space.sm),
      ],
      settings.typeControls,
      if (widget.navigation != null) ...[
        const SizedBox(height: Space.sm),
        ...widget.navigation!(context, settings),
      ],
    ];
  }

  List<Widget> _generalTab(BuildContext context) {
    final settings = widget.settings;
    final strings = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return [
      Text(
        strings.translationSettingsTitle,
        style: theme.textTheme.titleSmall?.copyWith(
          color: colors.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
      const SizedBox(height: Space.sm),
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: Text(strings.bilingualMode),
        subtitle: Text(strings.translationBilingualHint),
        value: settings.bilingualMode,
        onChanged: (v) => settings.update(bilingualMode: v),
      ),
      if (settings.bilingualMode) ...[
        const SizedBox(height: Space.xs),
        Text(strings.optionsBilingualLayout, style: theme.textTheme.labelLarge),
        const SizedBox(height: Space.xs),
        SegmentedButton<BilingualLayout>(
          key: const Key('reader-bilingual-layout'),
          segments: [
            ButtonSegment(
              value: BilingualLayout.interleaved,
              label: Text(strings.optionsBilingualInterleaved),
            ),
            ButtonSegment(
              value: BilingualLayout.sideBySide,
              label: Text(strings.optionsBilingualSideBySide),
            ),
          ],
          selected: {settings.bilingualLayout},
          onSelectionChanged: (selection) => savePreference(
            context,
            () => settings.update(bilingualLayout: selection.first),
          ),
        ),
        const SizedBox(height: Space.sm),
      ],
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: Text(strings.translationAutoNext),
        subtitle: Text(strings.translationAutoNextHint),
        value: settings.autoTranslateNext,
        onChanged: (v) => settings.update(autoTranslateNext: v),
      ),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: OutlinedButton.icon(
          onPressed: () => showTranslationSettings(context),
          icon: const Icon(Icons.translate_rounded, size: 18),
          label: Text(strings.translationManage),
        ),
      ),
      const Divider(height: 28),
      Text(
        strings.displaySettings,
        style: theme.textTheme.titleSmall?.copyWith(
          color: colors.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
      const SizedBox(height: Space.xs),
      ...settings.displayControls(context, padding: EdgeInsets.zero),
    ];
  }

  List<Widget> _colorsTab(BuildContext context) {
    final settings = widget.settings;
    final theme = Theme.of(context);
    return [
      ReaderAppearanceControls(settings: settings),
      const Divider(height: 28),
      Text(context.l10n.theme, style: theme.textTheme.titleSmall),
      const SizedBox(height: Space.sm),
      AppearanceChoices(
        value: settings.palette,
        onChanged: (v) => settings.update(palette: v),
      ),
    ];
  }

  List<Widget> _fontsTab(BuildContext context, StateSetter refresh) {
    final settings = widget.settings;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final query = _fontSearch.text.trim().toLowerCase();
    const builtins = [
      (family: serifReaderFamily, serif: true),
      (family: sansReaderFamily, serif: false),
    ];
    bool matches(String family, String filter) =>
        family.toLowerCase().contains(filter);
    final filteredBuiltins = [
      for (final f in builtins)
        if (matches(f.family, query)) f,
    ];
    void search(String value) {
      final next = value.trim().toLowerCase();
      if (builtins.any(
        (f) => matches(f.family, next) != matches(f.family, query),
      )) {
        refresh(() {});
      }
    }

    final fonts = settings.fonts;
    final activeCustom = fonts?.active;

    Future<void> select(String family, bool serif) async {
      if (fonts?.busy ?? false) return;
      final face = fonts?.selected;
      if (fonts != null && face != null && face.saved) {
        try {
          await fonts.remove();
        } on ReaderFontFailure {
          if (context.mounted) notify(context, context.l10n.fontApplyError);
          return;
        }
      } else if (fonts != null && face != null) {
        final removed = await ReaderFontChoice.confirmRemoval(
          context,
          fonts,
          face,
          replacement: family,
        );
        if (!removed || fonts.selected != null) return;
      }
      if (!context.mounted) return;
      await savePreference(context, () => settings.update(serif: serif));
    }

    return [
      TextField(
        controller: _fontSearch,
        onTapOutside: (_) => FocusScope.of(context).unfocus(),
        decoration: InputDecoration(
          prefixIcon: const Icon(Icons.search_rounded),
          hintText: context.l10n.readerFontHint,
          isDense: true,
        ),
        onChanged: search,
      ),
      const SizedBox(height: Space.md),
      Row(
        children: [
          Expanded(
            child: Text(
              context.l10n.readerPopularFonts,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Text(
            context.l10n.formatNumber(filteredBuiltins.length),
            style: theme.textTheme.labelMedium?.copyWith(
              color: colors.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
      const SizedBox(height: Space.sm),
      for (final font in filteredBuiltins)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Material(
            color: activeCustom == null && settings.serif == font.serif
                ? colors.primaryContainer.withValues(alpha: .55)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              selected: activeCustom == null && settings.serif == font.serif,
              title: Text(
                font.family,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontFamily: font.family,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                context.l10n.readerFontExample,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontFamily: font.family,
                ),
              ),
              trailing: activeCustom == null && settings.serif == font.serif
                  ? Icon(Icons.check_rounded, color: colors.primary)
                  : null,
              enabled: !(fonts?.busy ?? false),
              onTap: fonts?.busy == true
                  ? null
                  : () => select(font.family, font.serif),
            ),
          ),
        ),
      if (fonts != null) ...[
        const Divider(height: 24),
        ReaderFontChoice(fonts: fonts),
      ],
    ];
  }

  Widget _page(BuildContext context, int tab, StateSetter refresh) {
    final fonts = widget.settings.fonts;
    final page = ListView(
      key: PageStorageKey(('reader-settings', tab)),
      primary: false,
      padding: const EdgeInsets.fromLTRB(Space.page, 0, Space.page, Space.xl),
      children: [
        ...switch (tab) {
          0 => _readerTab(context),
          1 => _generalTab(context),
          2 => _colorsTab(context),
          _ => _fontsTab(context, refresh),
        },
        const SizedBox(height: Space.lg),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.l10n.done),
        ),
      ],
    );
    if (tab == 3 && fonts != null && fonts.catalog != null) {
      return FontBrowser(fonts: fonts, catalog: fonts.catalog!, builtins: page);
    }
    return page;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.settings,
    builder: (context, _) {
      final reduced =
          widget.settings.readerOptions.reducedMotion ||
          widget.settings.palette == Palette.ink ||
          MediaQuery.disableAnimationsOf(context);
      return DefaultTabController(
        length: _pages,
        animationDuration: reduced
            ? Duration.zero
            : const Duration(milliseconds: 140),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.md,
                Space.sm,
                Space.md,
                Space.md,
              ),
              child: Builder(builder: _tabBar),
            ),
            Expanded(
              child: TabBarView(
                physics: reduced ? const NeverScrollableScrollPhysics() : null,
                children: [
                  for (var tab = 0; tab < _pages; tab++)
                    StatefulBuilder(
                      builder: (context, refresh) =>
                          _page(context, tab, refresh),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}
