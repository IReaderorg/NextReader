import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/services.dart'
    show
        HardwareKeyboard,
        KeyDownEvent,
        KeyEvent,
        KeyRepeatEvent,
        LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart'
    show
        ActionTile,
        HorizontalScrollStrip,
        MetadataLabel,
        SettingsGroup,
        notify;
import 'package:nextreader/design/navigation.dart' show SectionHeader;
import 'package:nextreader/design/reader_tabs.dart';
import 'package:nextreader/design/reading_bottom_bar.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../../preferences/presentation/reader_controls.dart';
import '../../translation/translation.dart';
import '../domain/bilingual.dart';
import '../domain/reader_font.dart';
import 'reader_appearance_controls.dart';
import 'reader_backdrop.dart' show ReaderBackdropChoice;
import 'reader_font_choice.dart';
import 'font_browser.dart';
import 'reader_navigation_controls.dart';

part 'reader_setting_finder.dart';

/// Persistent reading choices. Chapter commands live in the reader action sheet.
class PreferencesSheet extends StatefulWidget {
  const PreferencesSheet({
    super.key,
    required this.settings,
    this.navigation,
    this.bookId,
    this.bookTitle,
    this.isTranslationVisible,
    this.displayTranslation,
  });
  final int? bookId;
  final String? bookTitle;
  final bool Function()? isTranslationVisible;
  final ValueChanged<bool>? displayTranslation;
  final ReadingPreferences settings;
  final List<Widget> Function(BuildContext, ReadingPreferences)? navigation;

  @override
  State<PreferencesSheet> createState() => _PreferencesSheetState();
}

class _PreferencesSheetState extends State<PreferencesSheet> {
  static const _pages = 4;
  final _sheetFocus = FocusNode(skipTraversal: true);
  final _fontSearch = TextEditingController();
  String? _presetFamily;
  int _fontRequest = 0;
  late bool _reduced;
  late final List<ValueNotifier<Record>> _sections;
  final _lists = List.generate(3, (_) => _SettingList());
  bool _finding = false;

  bool get _reduceMotion =>
      widget.settings.readerOptions.reducedMotion ||
      widget.settings.palette == Palette.ink;

  // Keep the tab controller, open font browser and translation editor intact
  // when a change only affects a different page.
  Record _selection(int tab) {
    final settings = widget.settings;
    final options = settings.readerOptions;
    final fonts = settings.fonts;
    final type = (settings.serif, fonts?.busy, fonts?.selected, fonts?.active);
    return switch (tab) {
      0 => (
        type,
        settings.size,
        settings.leading,
        settings.appTypeface,
        settings.palette,
        settings.sideMargin,
        options,
      ),
      1 => (
        (
          settings.autoSaveTranslations,
          settings.applyGlossaryToTranslations,
          widget.isTranslationVisible?.call() ?? settings.showTranslatedContent,
          settings.bilingualMode,
          settings.bilingualLayout,
          settings.autoTranslateNext,
          settings.queueNextTranslation,
          settings.readTranslatedAloud,
        ),
        (
          settings.palette,
          options.immersiveMode,
          options.bionic,
          options.selectable,
          options.paragraphTranslation,
          options.showReadingTime,
          options.reducedMotion,
          settings.showPageNumber,
          settings.showCurrentTime,
          settings.keepScreenOn,
          settings.preloadNextChapter,
          settings.preloadOnWifi,
        ),
      ),
      2 => (
        settings.palette,
        settings.pluginThemeKey,
        options.paper,
        options.ink,
        options.textShadow,
        options.brightness,
        options.customBrightness,
        settings.backdrop?.access,
      ),
      _ => (type, _fontRequest),
    };
  }

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_dismissSheet);
    _reduced = _reduceMotion;
    _sections = List.generate(
      _pages,
      (tab) => ValueNotifier<Record>(_selection(tab)),
    );
    widget.settings.addListener(_changed);
  }

  @override
  void didUpdateWidget(PreferencesSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settings == widget.settings) return;
    oldWidget.settings.removeListener(_changed);
    widget.settings.addListener(_changed);
    _presetFamily = null;
    _fontRequest++;
    _fontSearch.clear();
    _reduced = _reduceMotion;
    _changed();
  }

  void _changed() {
    if (!mounted) return;
    for (var tab = 0; tab < _pages; tab++) {
      _sections[tab].value = _selection(tab);
    }
    final reduced = _reduceMotion;
    if (_reduced != reduced) setState(() => _reduced = reduced);
  }

  void _openFonts(BuildContext context, String? family) {
    if (family != null || _presetFamily != null) {
      _presetFamily = family;
      _fontRequest++;
      _sections[3].value = _selection(3);
    }
    DefaultTabController.of(context).animateTo(3);
  }

  // On web, clicking a font stepper can return focus to the Flutter view.
  // Handle Escape only while this sheet is the top route, even in that gap.
  KeyEventResult _dismissSheet(KeyEvent event) {
    const escape = SingleActivator(LogicalKeyboardKey.escape);
    if (!escape.accepts(event, HardwareKeyboard.instance)) {
      return KeyEventResult.ignored;
    }
    final route = ModalRoute.of(context);
    if (route is! ModalBottomSheetRoute || !route.isCurrent) {
      return KeyEventResult.ignored;
    }
    final input = FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<EditableText>();
    if (input?.controller.value.composing.isCollapsed == false) {
      return KeyEventResult.skipRemainingHandlers;
    }
    if (event is KeyDownEvent) Navigator.maybePop(context);
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_dismissSheet);
    widget.settings.removeListener(_changed);
    for (final section in _sections) {
      section.dispose();
    }
    for (final list in _lists) {
      list.dispose();
    }
    _fontSearch.dispose();
    _sheetFocus.dispose();
    super.dispose();
  }

  List<String> _tabNames(AppStrings strings) => [
    strings.reader,
    strings.general,
    strings.readerColors,
    strings.readerFonts,
  ];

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
    final fonts = settings.fonts;
    final suggested =
        family != serifReaderFamily &&
            family != sansReaderFamily &&
            fonts?.catalog != null &&
            fonts?.active == null
        ? family
        : null;
    final active =
        fonts?.active?.name ??
        (settings.serif ? serifReaderFamily : sansReaderFamily);
    return [
      SectionHeader(
        strings.readerPresets,
        color: colors.primary,
        padding: const EdgeInsets.symmetric(vertical: Space.sm),
      ),
      SizedBox(
        height: Space.sm * 2 + 4 * scale,
        child: LayoutBuilder(
          builder: (context, box) {
            // Leave a glimpse of the next preset while giving the description
            // most of the sheet width on phones, including at large type.
            final width = (box.maxWidth * (scale > 20 ? .9 : .76))
                .clamp(0.0, 20 * scale)
                .toDouble();
            return HorizontalScrollStrip(
              builder: (context, controller) => ListView.separated(
                controller: controller,
                scrollDirection: Axis.horizontal,
                itemCount: presets.length,
                separatorBuilder: (_, _) => const SizedBox(width: Space.sm),
                itemBuilder: (context, i) {
                  final preset = presets[i];
                  final selected = identical(preset, selectedPreset);
                  final ink = selected
                      ? colors.onSecondaryContainer
                      : colors.onSurface;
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
                    width: width,
                    child: Semantics(
                      button: true,
                      selected: selected,
                      child: Material(
                        color: selected
                            ? colors.secondaryContainer
                            : colors.surfaceContainerLow,
                        shape: RoundedRectangleBorder(
                          borderRadius: Space.control,
                          side: BorderSide(
                            color: selected
                                ? colors.primary.withValues(alpha: .35)
                                : readingOverlayBorderColor(
                                    context,
                                    alpha: .32,
                                  ),
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          key: Key('reader-preset-${preset.id.name}'),
                          onTap: () => savePreference(
                            context,
                            () => settings.applyPreset(preset),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: Space.md,
                              vertical: Space.sm,
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Flexible(
                                      child: Text(
                                        name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.labelLarge
                                            ?.copyWith(
                                              color: ink,
                                              fontWeight: FontWeight.w600,
                                            ),
                                      ),
                                    ),
                                    if (selected) ...[
                                      const SizedBox(width: Space.xs),
                                      Icon(
                                        Icons.check_rounded,
                                        size: 16,
                                        color: ink,
                                      ),
                                    ],
                                  ],
                                ),
                                const SizedBox(height: Space.xs),
                                Flexible(
                                  child: Text(
                                    description,
                                    textAlign: TextAlign.center,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: selected
                                          ? ink
                                          : colors.onSurfaceVariant,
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
            );
          },
        ),
      ),
      const SizedBox(height: Space.sm),
      if (settings.fonts?.active != null) ...[
        Text(strings.readerPresetFontKept, style: theme.textTheme.bodySmall),
        const SizedBox(height: Space.sm),
      ],
      _KeepSettings(
        child: ReaderTypeControls(
          key: ObjectKey(settings),
          serif: settings.serif,
          fonts: fonts,
          size: settings.size,
          leading: settings.leading,
          prose: settings.prose,
          onChanged: settings.update,
          options: settings.readerOptions,
          saveOptions: settings.saveReaderOptions,
          fontPicker: ListTile(
            key: Key(
              suggested != null ? 'reader-preset-font' : 'reader-font-choice',
            ),
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              suggested != null
                  ? Icons.font_download_outlined
                  : Icons.text_fields_rounded,
            ),
            title: Text(
              suggested == null ? strings.font : strings.presetFont(suggested),
            ),
            subtitle: suggested != null
                ? Text(strings.presetFontHint)
                : MetadataLabel(active, maxLines: 2),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => _openFonts(context, suggested),
          ),
        ),
      ),
      if (widget.navigation != null) ...[
        const SizedBox(height: Space.sm),
        ...widget.navigation!(context, settings),
      ],
    ];
  }

  Widget _bilingualChoices(BuildContext context) {
    final settings = widget.settings;
    final strings = context.l10n;
    final choices = {
      BilingualLayout.interleaved: strings.optionsBilingualInterleaved,
      BilingualLayout.sideBySide: strings.optionsBilingualSideBySide,
    };
    void choose(BilingualLayout layout) {
      if (settings.bilingualLayout == layout) return;
      savePreference(context, () => settings.update(bilingualLayout: layout));
    }

    return LayoutBuilder(
      builder: (context, bounds) {
        const key = Key('reader-bilingual-layout');
        final size = MediaQuery.textScalerOf(context).scale(14);
        if (bounds.maxWidth < 22 * size ||
            choices.values.any((label) => label.length > 16)) {
          return Wrap(
            key: key,
            spacing: Space.sm,
            children: [
              for (final choice in choices.entries)
                ChoiceChip(
                  label: Text(choice.value),
                  selected: settings.bilingualLayout == choice.key,
                  onSelected: (_) => choose(choice.key),
                ),
            ],
          );
        }
        return SegmentedButton<BilingualLayout>(
          key: key,
          segments: [
            for (final choice in choices.entries)
              ButtonSegment(value: choice.key, label: Text(choice.value)),
          ],
          selected: {settings.bilingualLayout},
          onSelectionChanged: (selection) => choose(selection.first),
        );
      },
    );
  }

  List<Widget> _generalTab(BuildContext context) {
    final settings = widget.settings;
    final strings = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final advancedTranslation = <Widget>[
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
        contentPadding: EdgeInsets.zero,
        title: Text(strings.translationAutoNext),
        subtitle: Text(strings.translationAutoNextHint),
        value: settings.autoTranslateNext,
        onChanged: (v) => savePreference(
          context,
          () => settings.update(autoTranslateNext: v),
        ),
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
      ActionTile(
        icon: Icons.translate_rounded,
        title: strings.translationManage,
        onTap: () => showTranslationSettings(
          context,
          bookId: widget.bookId,
          bookTitle: widget.bookTitle,
        ),
      ),
      if (widget.bookId != null && widget.bookTitle != null)
        for (final glossary in [true, false])
          ActionTile(
            icon: glossary
                ? Icons.menu_book_rounded
                : Icons.find_replace_rounded,
            title: glossary ? strings.glossary : strings.manageTextReplacements,
            onTap: () => showReadingRuleEditor(
              context,
              bookId: widget.bookId!,
              bookTitle: widget.bookTitle!,
              glossary: glossary,
            ),
          ),
    ];
    final displayControls = <Widget>[
      if (widget.navigation != null)
        ...ReaderNavigationControls.displayOptions(context, settings),
      ...settings.displayControls(context, padding: EdgeInsets.zero),
    ];
    return [
      SectionHeader(
        strings.translationSettingsTitle,
        color: colors.primary,
        padding: const EdgeInsets.symmetric(vertical: Space.sm),
      ),
      ReadingControlTray(
        padding: const EdgeInsets.symmetric(
          horizontal: Space.md,
          vertical: Space.xs,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _KeepSettings(child: readerTranslationControls()),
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
              onChanged: (v) => savePreference(
                context,
                () => settings.update(bilingualMode: v),
              ),
            ),
            if (settings.bilingualMode) ...[
              const SizedBox(height: Space.xs),
              Text(
                strings.optionsBilingualLayout,
                style: theme.textTheme.labelLarge,
              ),
              const SizedBox(height: Space.xs),
              _bilingualChoices(context),
              const SizedBox(height: Space.sm),
            ],
          ],
        ),
      ),
      const SizedBox(height: Space.sm),
      CollapsibleSettingsCard(
        storageId: 'reader-section-translation-advanced',
        icon: Icons.translate_rounded,
        title: strings.advanced,
        subtitle: strings.translationManage,
        searchLabels: [
          strings.advanced,
          strings.chapterLanguageSave,
          strings.chapterLanguageGlossary,
          strings.translationAutoNext,
          strings.autoTranslateNextChapter,
          strings.readTranslatedText,
          strings.translationManage,
          if (widget.bookId != null && widget.bookTitle != null) ...[
            strings.glossary,
            strings.manageTextReplacements,
          ],
        ],
        children: advancedTranslation,
      ),
      const SizedBox(height: Space.sm),
      CollapsibleSettingsCard(
        storageId: 'reader-section-display',
        icon: Icons.display_settings_rounded,
        title: strings.displaySettings,
        searchLabels: [
          strings.displaySettings,
          for (final item in displayControls) ..._labels(context, item),
        ],
        children: displayControls,
      ),
    ];
  }

  List<Widget> _colorsTab(BuildContext context) {
    final settings = widget.settings;
    final theme = Theme.of(context);
    return [
      for (final row in ReaderAppearanceControls(
        settings: settings,
      ).sections(context))
        if (row is ReaderBackdropChoice) _KeepSettings(child: row) else row,
      SectionHeader(
        context.l10n.theme,
        color: theme.colorScheme.primary,
        padding: const EdgeInsets.symmetric(vertical: Space.sm),
      ),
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
      if (query.isEmpty != next.isEmpty ||
          builtins.any(
            (f) => matches(f.family, next) != matches(f.family, query),
          )) {
        refresh(() {});
      }
    }

    final fonts = settings.fonts;
    final activeCustom = fonts?.active;
    final activeFamily =
        activeCustom?.family ??
        (settings.serif ? serifReaderFamily : sansReaderFamily);
    final showCurrent =
        activeCustom != null ||
        !filteredBuiltins.any((font) => font.serif == settings.serif);
    Widget name(String label, String family, {Color? color}) => MetadataLabel(
      label,
      maxLines: 2,
      style: theme.textTheme.titleSmall?.copyWith(
        color: color,
        fontFamily: family,
        fontWeight: FontWeight.w600,
      ),
    );
    Widget sample(String family, {Color? color}) => Text(
      context.l10n.readerFontExample,
      style: theme.textTheme.bodySmall?.copyWith(
        fontFamily: family,
        color: color,
      ),
    );

    Future<void> select(String family, bool serif) async {
      if (fonts?.busy ?? false) return;
      final face = fonts?.selected;
      if (face == null && settings.serif == serif) return;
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
      if (!context.mounted || !identical(widget.settings, settings)) return;
      await savePreference(context, () => settings.update(serif: serif));
    }

    Widget builtIn(String family, bool serif) {
      final selected = activeCustom == null && settings.serif == serif;
      final ink = selected ? colors.onSecondaryContainer : null;
      return ListTile(
        selected: selected,
        selectedTileColor: colors.secondaryContainer,
        selectedColor: ink,
        title: name(family, family, color: ink),
        subtitle: sample(family, color: ink),
        trailing: selected ? Icon(Icons.check_rounded, color: ink) : null,
        enabled: !(fonts?.busy ?? false),
        onTap: fonts?.busy == true ? null : () => select(family, serif),
      );
    }

    return [
      TextField(
        controller: _fontSearch,
        onTapOutside: (_) => FocusScope.of(context).unfocus(),
        decoration: InputDecoration(
          prefixIcon: const Icon(Icons.search_rounded),
          hintText: context.l10n.readerFontHint,
          suffixIcon: query.isEmpty
              ? null
              : IconButton(
                  tooltip: context.l10n.clearSearch,
                  onPressed: () => refresh(_fontSearch.clear),
                  icon: const Icon(Icons.close_rounded),
                ),
          isDense: true,
        ),
        onChanged: search,
      ),
      const SizedBox(height: Space.md),
      if (showCurrent) ...[
        SectionHeader(
          context.l10n.readingFlowActiveFont,
          color: colors.primary,
          padding: const EdgeInsets.symmetric(vertical: Space.sm),
        ),
        ListTile(
          title: name(activeCustom?.name ?? activeFamily, activeFamily),
          subtitle: sample(activeFamily),
          trailing: Icon(Icons.check_rounded, color: colors.primary),
        ),
      ],
      SectionHeader(
        context.l10n.readerPopularFonts,
        color: colors.primary,
        count: filteredBuiltins.length,
        padding: const EdgeInsets.symmetric(vertical: Space.sm),
      ),
      if (filteredBuiltins.isEmpty)
        Text(context.l10n.noMatchesFound)
      else
        SettingsGroup(
          children: [
            for (final font in filteredBuiltins)
              builtIn(font.family, font.serif),
          ],
        ),
      if (fonts != null && fonts.catalog == null) ...[
        const SizedBox(height: Space.xl),
        ReaderFontChoice(fonts: fonts),
      ],
    ];
  }

  List<Widget> _rows(BuildContext context, int tab) => switch (tab) {
    0 => _readerTab(context),
    1 => _generalTab(context),
    _ => _colorsTab(context),
  };

  Widget _page(BuildContext context, int tab, StateSetter refresh) {
    final fonts = widget.settings.fonts;
    final page = ListView(
      key: PageStorageKey(('reader-settings', tab)),
      controller: tab == 3 ? null : _lists[tab].scroll,
      primary: false,
      padding: const EdgeInsets.fromLTRB(Space.page, 0, Space.page, Space.xl),
      children: tab == 3
          ? _fontsTab(context, refresh)
          : _lists[tab].attach(_rows(context, tab)),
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
  Widget build(BuildContext context) {
    final reduced = _reduced || MediaQuery.disableAnimationsOf(context);
    return DefaultTabController(
      length: _pages,
      animationDuration: reduced
          ? Duration.zero
          : const Duration(milliseconds: 140),
      child: Builder(builder: (context) => _sheet(context, reduced)),
    );
  }

  Widget _sheet(BuildContext context, bool reduced) => CollapsibleSettingsScope(
    collapseSecondary: true,
    child: CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
            _findSetting(context),
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): () =>
            _findSetting(context),
      },
      child: Focus(
        focusNode: _sheetFocus,
        autofocus: true,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.xs),
              child: Row(
                children: [
                  Expanded(
                    child: ReaderTabs(
                      fill: true,
                      tabs: [
                        for (final name in _tabNames(context.l10n))
                          Tab(text: name),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: context.l10n.searchSettings,
                    icon: const Icon(Icons.search_rounded),
                    onPressed: () => _findSetting(context),
                  ),
                  const CloseButton(),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: TabBarView(
                physics: reduced ? const NeverScrollableScrollPhysics() : null,
                children: [
                  for (var tab = 0; tab < _pages; tab++)
                    _KeepSettings(
                      child: ListenableBuilder(
                        listenable: _sections[tab],
                        builder: (context, _) => StatefulBuilder(
                          builder: (context, refresh) =>
                              _page(context, tab, refresh),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
