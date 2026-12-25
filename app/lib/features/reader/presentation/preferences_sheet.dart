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
  const PreferencesSheet({
    super.key,
    required this.settings,
    this.navigation,
    this.bookId,
    this.bookTitle,
    this.copyQuote,
    this.translateNext,
    this.translateNow,
    this.isTranslationVisible,
    this.displayTranslation,
    this.openBookWebsite,
  });
  final int? bookId;
  final String? bookTitle;
  final VoidCallback? copyQuote;
  final VoidCallback? translateNext;
  final VoidCallback? translateNow;
  final bool Function()? isTranslationVisible;
  final ValueChanged<bool>? displayTranslation;
  final VoidCallback? openBookWebsite;
  final ReadingPreferences settings;
  final List<Widget> Function(BuildContext, ReadingPreferences)? navigation;

  @override
  State<PreferencesSheet> createState() => _PreferencesSheetState();
}

class _PreferencesSheetState extends State<PreferencesSheet> {
  static const _pages = 4;
  final _fontSearch = TextEditingController();
  String? _presetFamily;
  int _fontRequest = 0;

  @override
  void dispose() {
    _fontSearch.dispose();
    super.dispose();
  }

  Widget _tabBar(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final strings = context.l10n;
    final labels = [
      strings.reader,
      strings.general,
      strings.readerColors,
      strings.readerFonts,
    ];
    return LayoutBuilder(
      builder: (context, box) {
        final scroll =
            box.maxWidth < 320 ||
            MediaQuery.textScalerOf(context).scale(14) > 17 ||
            labels.any((label) => label.length > 10);
        return TabBar(
          isScrollable: scroll,
          tabAlignment: scroll ? TabAlignment.start : TabAlignment.fill,
          labelPadding: EdgeInsets.symmetric(
            horizontal: scroll ? Space.md : Space.xs,
          ),
          labelColor: colors.onSurface,
          unselectedLabelColor: colors.onSurfaceVariant,
          indicatorColor: colors.primary,
          indicatorSize: TabBarIndicatorSize.label,
          indicatorWeight: 3,
          tabs: [for (final label in labels) Tab(text: label)],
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
    final presets = MediaQuery.sizeOf(context).shortestSide >= Space.tablet
        ? ReaderPreset.tablet
        : ReaderPreset.all;
    final selectedPreset = presets.where(settings.matchesPreset).firstOrNull;
    final family = selectedPreset?.fontName;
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
          itemCount: presets.length,
          separatorBuilder: (_, _) => const SizedBox(width: Space.sm),
          itemBuilder: (context, i) {
            final preset = presets[i];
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
              ReaderPresetId.novel => (
                strings.presetNovel,
                strings.presetNovelDetail,
              ),
              ReaderPresetId.manga => (
                strings.presetManga,
                strings.presetMangaDetail,
              ),
              ReaderPresetId.minimal => (
                strings.presetMinimal,
                strings.presetMinimalDetail,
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
      if (family != null &&
          family != serifReaderFamily &&
          family != sansReaderFamily &&
          settings.fonts?.catalog != null &&
          settings.fonts?.active == null)
        ListTile(
          key: const Key('reader-preset-font'),
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.font_download_outlined),
          title: Text(strings.presetFont(family)),
          subtitle: Text(strings.presetFontHint),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () {
            setState(() {
              _presetFamily = family;
              _fontRequest++;
            });
            DefaultTabController.of(context).animateTo(3);
          },
        ),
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
      readerTranslationControls(),
      SwitchListTile.adaptive(
        key: const Key('reader-save-translations'),
        contentPadding: EdgeInsets.zero,
        title: Text(strings.chapterLanguageSave),
        subtitle: Text(strings.chapterLanguageSaveHint),
        value: settings.autoSaveTranslations,
        onChanged: (enabled) => savePreference(
          context,
          () => settings.update(autoSaveTranslations: enabled),
        ),
      ),
      SwitchListTile.adaptive(
        key: const Key('reader-use-glossary'),
        contentPadding: EdgeInsets.zero,
        title: Text(strings.chapterLanguageGlossary),
        value: settings.applyGlossaryToTranslations,
        onChanged: (enabled) => savePreference(
          context,
          () => settings.update(applyGlossaryToTranslations: enabled),
        ),
      ),
      SwitchListTile.adaptive(
        key: const Key('reader-show-translation'),
        contentPadding: EdgeInsets.zero,
        title: Text(strings.chapterLanguageShow),
        subtitle: Text(strings.chapterLanguageShowHint),
        value:
            widget.isTranslationVisible?.call() ??
            settings.showTranslatedContent,
        onChanged: (enabled) {
          widget.displayTranslation?.call(enabled);
          savePreference(
            context,
            () => settings.update(showTranslatedContent: enabled),
          );
        },
      ),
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
      SwitchListTile.adaptive(
        key: const Key('reader-queue-following'),
        contentPadding: EdgeInsets.zero,
        title: Text(strings.autoTranslateNextChapter),
        subtitle: Text(strings.chapterLanguageNextHint),
        value: settings.queueNextTranslation,
        onChanged: (enabled) => savePreference(
          context,
          () => settings.update(queueNextTranslation: enabled),
        ),
      ),
      if (widget.translateNow != null)
        FilledButton.tonalIcon(
          icon: const Icon(Icons.translate),
          label: Text(strings.chapterLanguageNow),
          onPressed: () {
            final translate = widget.translateNow!;
            Navigator.pop(context);
            translate();
          },
        ),
      if (widget.translateNext != null)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.translate_rounded),
          title: Text(strings.readerTranslateNext),
          onTap: () {
            final translate = widget.translateNext!;
            Navigator.pop(context);
            translate();
          },
        ),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: OutlinedButton.icon(
          onPressed: () => showTranslationSettings(
            context,
            bookId: widget.bookId,
            bookTitle: widget.bookTitle,
          ),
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
      if (widget.openBookWebsite != null)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.public_rounded),
          title: Text(strings.bookWebsite),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: widget.openBookWebsite,
        ),
      ...settings.displayControls(context, padding: EdgeInsets.zero),
      if (widget.bookId != null && widget.bookTitle != null)
        for (final glossary in [true, false])
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              glossary ? Icons.menu_book_rounded : Icons.find_replace_rounded,
            ),
            title: Text(
              glossary ? strings.glossary : strings.manageTextReplacements,
            ),
            onTap: () => showReadingRuleEditor(
              context,
              bookId: widget.bookId!,
              bookTitle: widget.bookTitle!,
              glossary: glossary,
            ),
          ),
      SwitchListTile.adaptive(
        key: const Key('reader-read-translated'),
        contentPadding: EdgeInsets.zero,
        title: Text(strings.readTranslatedText),
        subtitle: Text(strings.useTranslatedTextForText),
        value: settings.readTranslatedAloud,
        onChanged: (enabled) => savePreference(
          context,
          () => settings.update(readTranslatedAloud: enabled),
        ),
      ),
      if (widget.copyQuote != null)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.copy_rounded),
          title: Text(strings.quoteCopy),
          onTap: widget.copyQuote,
        ),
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
        pluginThemeKey: settings.pluginThemeKey,
        onPluginChanged: (key) => settings.update(pluginThemeKey: key),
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
      return FontBrowser(
        key: ValueKey(_fontRequest),
        fonts: fonts,
        catalog: fonts.catalog!,
        builtins: page,
        initialFamily: _presetFamily,
      );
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
            Builder(builder: _tabBar),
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
