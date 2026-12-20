import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'design/theme.dart';
import 'features/preferences/presentation/reader_controls.dart';
import 'features/reader/display.dart';
import 'features/reader/domain/bilingual.dart';
import 'features/reader/domain/reader_options.dart';
import 'features/reader/fonts.dart';
import 'features/reader/presentation/reader_appearance_controls.dart';
import 'features/reader/presentation/reader_font_choice.dart';
import 'features/translation/translation.dart';

enum ShelfLayout { compact, comfortable, cover, list }

class ReadingPreferences extends ChangeNotifier {
  ReadingPreferences(
    this._store, {
    ReaderFontRepository? fontRepository,
    bool restoreFont = true,
  }) {
    final repository =
        fontRepository ?? (_store == null ? null : readerFontRepository);
    fonts = repository == null
        ? null
        : ReaderFonts(
            files: repository,
            record: _store?.get(_fontKey),
            persist: _saveFont,
            changed: () {
              if (hasListeners) notifyListeners();
            },
          );
    if (restoreFont) unawaited(fonts?.restore());
  }

  /// A player can change layout without taking ownership of file selection.
  ReadingPreferences.preview(ReadingPreferences parent)
    : _store = null,
      fonts = parent.fonts;

  static const _fontKey = 'readerFont.v1';
  late final ReaderFonts? fonts;

  Future<void> _saveFont(String? value) async {
    final store = _store;
    if (store == null) return;
    final saved = value == null
        ? await store.remove(_fontKey)
        : await store.setString(_fontKey, value);
    if (!saved) throw StateError('Could not save the selected font.');
  }

  final SharedPreferences? _store;

  final _sessionViews = <int, String>{};

  String? chapterView(int bookId) {
    final stored = _store?.get('chapterView.v1.$bookId');
    return stored is String ? stored : _sessionViews[bookId];
  }

  Future<void> saveChapterView(int bookId, String value) async {
    final store = _store;
    if (store == null) {
      _sessionViews[bookId] = value;
    } else if (!await store.setString('chapterView.v1.$bookId', value)) {
      throw StateError('Could not save the chapter view.');
    }
  }

  late ShelfLayout browseLayout = ShelfLayout.values.firstWhere(
    (v) => v.name == _store?.get('browseLayout.v1'),
    orElse: () => ShelfLayout.compact,
  );

  Future<void> saveBrowseLayout(ShelfLayout value) async {
    final store = _store;
    if (store != null &&
        !await store.setString('browseLayout.v1', value.name)) {
      throw StateError('Could not save the browsing layout.');
    }
    browseLayout = value;
    notifyListeners();
  }

  Palette get palette => Palette.values.firstWhere(
    (p) => p.name == _store?.getString('palette'),
    orElse: () => _palette,
  );
  Palette _palette = Palette.system;
  late double size = _store?.getDouble('size') ?? 20;
  late double leading = _store?.getDouble('leading') ?? 1.55;
  static const _readerKey = 'readerOptions.v1';
  late ReaderOptions _readerOptions = ReaderOptions.restore(
    _store?.get(_readerKey),
  );
  ReaderOptions get readerOptions => _readerOptions;
  double get sideMargin =>
      readerOptions.margin?.toDouble() ?? size.clamp(12, 32);
  double get verticalMargin =>
      readerOptions.verticalMargin?.toDouble() ??
      (size * .8).roundToDouble().clamp(8, 24);

  Future<void> saveReaderOptions(ReaderOptions options) async {
    final previous = readerOptions;
    _readerOptions = options;
    notifyListeners();
    try {
      final store = _store;
      if (store != null &&
          !await store.setString(_readerKey, options.encode())) {
        throw StateError('Could not save reading controls.');
      }
    } catch (_) {
      if (identical(_readerOptions, options)) {
        _readerOptions = previous;
        notifyListeners();
      }
      rethrow;
    }
  }

  double get paragraphSpace => readerOptions.spacing(size);
  late String languageTag = _store?.getString('languageTag') ?? '';
  late String shelfView = _store?.getString('shelfView.v1') ?? '';
  late bool trackReading = _store?.getBool('trackReading') ?? true;
  late bool showPageNumber = _store?.getBool('showPageNumber') ?? true;
  late bool showCurrentTime = _store?.getBool('showCurrentTime') ?? false;
  late bool keepScreenOn = _store?.getBool('keepScreenOn') ?? false;
  late bool incognito = _store?.getBool('incognito') ?? false;
  late bool serif = _store?.getBool('serif') ?? true;
  late bool bilingualMode = _store?.getBool('bilingualMode') ?? false;
  late bool autoTranslateNext = _store?.getBool('autoTranslateNext') ?? false;
  late ShelfLayout layout = ShelfLayout.values.firstWhere(
    (v) => v.name == _store?.getString('layout'),
    orElse: () => _store?.getBool('grid') == false
        ? ShelfLayout.list
        : ShelfLayout.compact,
  );
  bool get grid => layout != ShelfLayout.list;
  late int columns = (_store?.getInt('columns') ?? 0).clamp(0, 8);

  Future<void> update({
    Palette? palette,
    String? languageTag,
    String? shelfView,
    double? size,
    double? leading,
    bool? serif,
    bool? trackReading,
    bool? showPageNumber,
    bool? showCurrentTime,
    bool? keepScreenOn,
    bool? incognito,
    bool? bilingualMode,
    bool? autoTranslateNext,
    bool? grid,
    ShelfLayout? layout,
    int? columns,
  }) async {
    final store = _store;
    final writes = <Future<bool>>[];
    if (shelfView != null) {
      this.shelfView = shelfView;
      if (store != null) writes.add(store.setString('shelfView.v1', shelfView));
    }
    if (languageTag != null) {
      this.languageTag = languageTag;
      if (store != null) {
        writes.add(store.setString('languageTag', languageTag));
      }
    }
    if (palette != null) {
      _palette = palette;
      if (store != null) writes.add(store.setString('palette', palette.name));
    }
    if (size != null) {
      this.size = size;
      if (store != null) writes.add(store.setDouble('size', size));
    }
    if (leading != null) {
      this.leading = leading;
      if (store != null) writes.add(store.setDouble('leading', leading));
    }
    if (trackReading != null) {
      this.trackReading = trackReading;
      if (store != null) {
        writes.add(store.setBool('trackReading', trackReading));
      }
    }
    if (showPageNumber != null) {
      this.showPageNumber = showPageNumber;
      if (store != null) {
        writes.add(store.setBool('showPageNumber', showPageNumber));
      }
    }
    if (showCurrentTime != null) {
      this.showCurrentTime = showCurrentTime;
      if (store != null) {
        writes.add(store.setBool('showCurrentTime', showCurrentTime));
      }
    }
    if (keepScreenOn != null) {
      this.keepScreenOn = keepScreenOn;
      if (store != null) {
        writes.add(store.setBool('keepScreenOn', keepScreenOn));
      }
    }
    if (incognito != null) {
      this.incognito = incognito;
      if (store != null) writes.add(store.setBool('incognito', incognito));
    }
    if (serif != null) {
      this.serif = serif;
      if (store != null) writes.add(store.setBool('serif', serif));
    }
    if (bilingualMode != null) {
      this.bilingualMode = bilingualMode;
      if (store != null) {
        writes.add(store.setBool('bilingualMode', bilingualMode));
      }
    }
    if (autoTranslateNext != null) {
      this.autoTranslateNext = autoTranslateNext;
      if (store != null) {
        writes.add(store.setBool('autoTranslateNext', autoTranslateNext));
      }
    }
    if (grid != null) layout = grid ? ShelfLayout.compact : ShelfLayout.list;
    if (layout != null) {
      this.layout = layout;
      if (store != null) writes.add(store.setString('layout', layout.name));
    }
    if (columns != null) {
      this.columns = columns.clamp(0, 8);
      if (store != null) writes.add(store.setInt('columns', this.columns));
    }
    notifyListeners();
    await Future.wait(writes);
  }

  Palette _presetPalette(ReaderPreset preset) {
    if (preset.eInk) return Palette.ink;
    if (preset.oled) return Palette.oled;
    final current = palette;
    return current == Palette.ink || current == Palette.oled
        ? Palette.system
        : current;
  }

  bool matchesPreset(ReaderPreset preset) =>
      fonts?.active == null &&
      serif == preset.serif &&
      size == preset.fontSize &&
      (leading - preset.lineHeight).abs() < .000001 &&
      sideMargin == preset.margin &&
      palette == _presetPalette(preset) &&
      (!(preset.eInk || preset.oled) ||
          (readerOptions.ink == null && readerOptions.paper == null));

  Future<void> applyPreset(ReaderPreset preset) async {
    final target = _presetPalette(preset);
    final resetColors = preset.eInk || preset.oled;
    await update(
      size: preset.fontSize,
      leading: preset.lineHeight,
      serif: preset.serif,
      palette: target == palette ? null : target,
    );
    // The E-Ink theme already disables animations through MediaQuery. Preserve
    // the reader's own motion preference for the next theme.
    await saveReaderOptions(
      readerOptions.copyWith(
        margin: preset.margin,
        resetInk: resetColors,
        resetPaper: resetColors,
      ),
    );
  }
}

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
      final face = fonts?.active;
      if (fonts != null && face != null) {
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

  Widget _page(BuildContext context, int tab, StateSetter refresh) => ListView(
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

extension ReaderDisplayControls on ReadingPreferences {
  List<Widget> displayControls(
    BuildContext context, {
    EdgeInsetsGeometry? padding,
  }) {
    final labels = context.l10n;
    final hint = switch (DisplayRequest.support) {
      ScreenWakeSupport.available => null,
      ScreenWakeSupport.insecure => labels.readerWakeSecure,
      ScreenWakeSupport.unsupported => labels.readerWakeUnsupported,
    };
    Widget toggle(
      String label,
      bool value,
      Future<void> Function(bool) change, {
      String? unavailable,
    }) => SwitchListTile.adaptive(
      contentPadding: padding,
      title: Text(label),
      subtitle: unavailable == null ? null : Text(unavailable),
      value: unavailable == null && value,
      onChanged: unavailable == null
          ? (value) => savePreference(context, () => change(value))
          : null,
    );
    return [
      toggle(labels.showPageNumber, showPageNumber, (value) {
        return update(showPageNumber: value);
      }),
      toggle(labels.showCurrentTime, showCurrentTime, (value) {
        return update(showCurrentTime: value);
      }),
      toggle(
        labels.keepScreenOn,
        keepScreenOn,
        (value) => update(keepScreenOn: value),
        unavailable: hint,
      ),
    ];
  }
}

extension ReaderTypography on ReadingPreferences {
  ReaderTypeControls get typeControls => ReaderTypeControls(
    serif: serif,
    size: size,
    leading: leading,
    prose: prose,
    onChanged: update,
    options: readerOptions,
    fonts: fonts,
    saveOptions: saveReaderOptions,
  );

  TextStyle get prose => TextStyle(
    fontFamily: fonts?.active?.family ?? (serif ? serifReaderFamily : null),
    fontFamilyFallback: ReaderDesign.fontFallback,
    fontSize: size,
    height: (size * leading).round() / size,
    fontWeight: FontWeight(readerOptions.weight),
    letterSpacing: 0,
  );
}
