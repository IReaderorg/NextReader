import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ChapterBody, ParagraphIndent;
import '../../../design/controls.dart';
import '../../../design/reading_bottom_bar.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../plugins/plugin_scope.dart';
import '../../reader/domain/bilingual.dart' show ReaderPreset;
import '../../reader/domain/reader_fonts.dart';
import '../../reader/domain/reader_options.dart';
import '../../reader/presentation/reader_font_choice.dart';

// Registered font family names double as search and preview data.
const serifReaderFamily = 'Lora';
const sansReaderFamily = 'Roboto';

String paletteLabel(BuildContext context, Palette choice) => switch (choice) {
  Palette.system => context.l10n.system,
  Palette.paper => context.l10n.quotePaper,
  Palette.night => context.l10n.dark,
  Palette.oled => context.l10n.readerOled,
  Palette.ink => context.l10n.readerInk,
  Palette.gold => context.l10n.readerGold,
  Palette.goldDark => context.l10n.readerGoldDark,
  Palette.sepia => context.l10n.quoteSepia,
  Palette.midnight => context.l10n.readerMidnight,
  Palette.greenApple => context.l10n.readerGreenApple,
  Palette.strawberry => context.l10n.readerStrawberry,
  Palette.tako => context.l10n.readerTako,
  Palette.lavender => context.l10n.readerLavender,
  Palette.tealTurquoise => context.l10n.readerTealTurquoise,
  Palette.yotsuba => context.l10n.readerYotsuba,
  Palette.yinYang => context.l10n.readerYinYang,
  Palette.yinYangDark => context.l10n.readerYinYangDark,
  Palette.tidalWave => context.l10n.readerTidalWave,
  Palette.nord => context.l10n.readerNord,
  Palette.catppuccin => context.l10n.readerCatppuccin,
  Palette.tachiyomiLight => context.l10n.referenceTachiyomiLight,
  Palette.tachiyomiDark => context.l10n.referenceTachiyomiDark,
  Palette.blueLight => context.l10n.referenceBlueLight,
  Palette.blueDark => context.l10n.referenceBlueDark,
  Palette.midnightLight => context.l10n.referenceMidnightLight,
  Palette.midnightDark => context.l10n.referenceMidnightDark,
  Palette.greenAppleLight => context.l10n.referenceGreenAppleLight,
  Palette.greenAppleDark => context.l10n.referenceGreenAppleDark,
  Palette.strawberriesLight => context.l10n.referenceStrawberriesLight,
  Palette.strawberriesDark => context.l10n.referenceStrawberriesDark,
  Palette.takoLight => context.l10n.referenceTakoLight,
  Palette.takoDark => context.l10n.referenceTakoDark,
  Palette.oceanBlueLight => context.l10n.referenceOceanBlueLight,
  Palette.oceanBlueDark => context.l10n.referenceOceanBlueDark,
  Palette.sunsetOrangeLight => context.l10n.referenceSunsetOrangeLight,
  Palette.sunsetOrangeDark => context.l10n.referenceSunsetOrangeDark,
  Palette.lavenderPurpleLight => context.l10n.referenceLavenderPurpleLight,
  Palette.lavenderPurpleDark => context.l10n.referenceLavenderPurpleDark,
  Palette.forestGreenLight => context.l10n.referenceForestGreenLight,
  Palette.forestGreenDark => context.l10n.referenceForestGreenDark,
  Palette.monochromeMinimalLight => context.l10n.referenceMonochromeLight,
  Palette.monochromeMinimalDark => context.l10n.referenceMonochromeDark,
  Palette.cherryBlossomLight => context.l10n.referenceCherryBlossomLight,
  Palette.cherryBlossomDark => context.l10n.referenceCherryBlossomDark,
  Palette.midnightSkyLight => context.l10n.referenceMidnightSkyLight,
  Palette.midnightSkyDark => context.l10n.referenceMidnightSkyDark,
  Palette.autumnHarvestLight => context.l10n.referenceAutumnHarvestLight,
  Palette.autumnHarvestDark => context.l10n.referenceAutumnHarvestDark,
  Palette.emeraldForestLight => context.l10n.referenceEmeraldForestLight,
  Palette.emeraldForestDark => context.l10n.referenceEmeraldForestDark,
  Palette.roseGoldLight => context.l10n.referenceRoseGoldLight,
  Palette.roseGoldDark => context.l10n.referenceRoseGoldDark,
  Palette.webnovelRoyalLight => context.l10n.referenceWebnovelRoyalLight,
  Palette.webnovelRoyalDark => context.l10n.referenceWebnovelRoyalDark,
  Palette.crimsonPhoenixLight => context.l10n.referenceCrimsonPhoenixLight,
  Palette.crimsonPhoenixDark => context.l10n.referenceCrimsonPhoenixDark,
  Palette.azureCultivatorLight => context.l10n.referenceAzureCultivatorLight,
  Palette.azureCultivatorDark => context.l10n.referenceAzureCultivatorDark,
  Palette.goldenEmpireLight => context.l10n.referenceGoldenEmpireLight,
  Palette.goldenEmpireDark => context.l10n.referenceGoldenEmpireDark,
};

Future<void> savePreference(
  BuildContext context,
  Future<void> Function() write,
) async {
  try {
    await write();
  } catch (_) {
    if (context.mounted) {
      notify(context, context.l10n.readerOptionFailed);
    }
  }
}

class AppearanceChoices extends StatelessWidget {
  const AppearanceChoices({
    super.key,
    required this.value,
    required this.onChanged,
    this.pluginThemeKey,
    this.onPluginChanged,
    this.showReference = true,
    this.brightnessFilter,
  });
  final Palette value;
  final Future<void> Function(Palette) onChanged;
  final String? pluginThemeKey;
  final Future<void> Function(String)? onPluginChanged;
  final bool showReference;
  final Brightness? brightnessFilter;

  @override
  Widget build(BuildContext context) {
    final choosePlugin = onPluginChanged;
    final plugins = PluginScope.enabledOf(context)
        .where((p) => p.hasTheme)
        .toList(growable: false);
    final active = plugins.any((p) => p.selectionKey == pluginThemeKey);
    final brightness =
        brightnessFilter ?? MediaQuery.platformBrightnessOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (plugins.isNotEmpty && choosePlugin != null)
          _ThemeStrip(
            title: context.l10n.pluginThemes,
            storageKey: const PageStorageKey('theme-plugins'),
            count: plugins.length,
            chip: (_, index) {
              final item = plugins[index];
              final colors = brightness == Brightness.dark
                  ? item.dark!
                  : item.light!;
              return (
                key: ValueKey(item.selectionKey),
                name: item.name,
                primary: colors.primary,
                surface: colors.surfaceContainerLowest,
                selected: item.selectionKey == pluginThemeKey,
                select: () => choosePlugin(item.selectionKey),
              );
            },
          ),
        for (final reference in [false, if (showReference) true])
          PaletteChips(
            reference: reference,
            value: active ? null : value,
            brightnessFilter: brightnessFilter,
            onChanged: onChanged,
          ),
      ],
    );
  }
}

class PaletteChips extends StatelessWidget {
  const PaletteChips({
    super.key,
    required this.value,
    required this.onChanged,
    required this.reference,
    this.brightnessFilter,
  });

  final Palette? value;
  final Future<void> Function(Palette) onChanged;
  final bool reference;
  final Brightness? brightnessFilter;

  @override
  Widget build(BuildContext context) {
    final platform = MediaQuery.platformBrightnessOf(context);
    final choices = reference ? Palette.reference : Palette.classics;
    final items = brightnessFilter == null
        ? choices
        : choices
              .where(
                (choice) =>
                    ReaderDesign.isDark(choice, platform) ==
                    (brightnessFilter == Brightness.dark),
              )
              .toList(growable: false);
    return _ThemeStrip(
      title: reference
          ? context.l10n.referenceReaderThemes
          : context.l10n.referenceClassicThemes,
      storageKey: PageStorageKey(('theme-chips', reference, brightnessFilter)),
      count: items.length,
      chip: (context, index) {
        final choice = items[index];
        final swatch = ReaderDesign.swatch(choice, platform);
        return (
          key: ValueKey(choice),
          name: paletteLabel(context, choice),
          primary: swatch.primary,
          surface: swatch.surface,
          selected: choice == value,
          select: () => onChanged(choice),
        );
      },
    );
  }
}

typedef _ThemeChip = ({
  Key key,
  String name,
  Color primary,
  Color surface,
  bool selected,
  Future<void> Function() select,
});

class _ThemeStrip extends StatelessWidget {
  const _ThemeStrip({
    required this.title,
    required this.storageKey,
    required this.count,
    required this.chip,
  });

  final String title;
  final Key storageKey;
  final int count;
  final _ThemeChip Function(BuildContext context, int index) chip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: Space.sm),
        Text(title, style: theme.textTheme.titleMedium),
        SizedBox(
          height: 52 + MediaQuery.textScalerOf(context).scale(14),
          child: HorizontalScrollStrip(
            builder: (context, controller) => ListView.separated(
              key: storageKey,
              controller: controller,
              primary: false,
              scrollDirection: Axis.horizontal,
              itemCount: count,
              separatorBuilder: (_, _) => const SizedBox(width: Space.sm),
              itemBuilder: (context, index) {
                final item = chip(context, index);
                return Center(
                  child: ChoiceChip(
                    key: item.key,
                    avatar: DecoratedBox(
                      decoration: BoxDecoration(
                        color: item.surface,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: theme.colorScheme.outlineVariant,
                        ),
                      ),
                      child: Icon(Icons.circle, size: 12, color: item.primary),
                    ),
                    label: Text(item.name),
                    selected: item.selected,
                    // Re-selecting System also clears a disabled plugin's key.
                    onSelected: (_) => savePreference(context, item.select),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// The reader's quick sheet and the full preferences route use the same
/// controls. A drag previews locally and commits once on release.
class ReaderTypeControls extends StatefulWidget {
  const ReaderTypeControls({
    super.key,
    required this.serif,
    required this.size,
    required this.leading,
    required this.prose,
    required this.onChanged,
    this.fontPicker,
    this.options,
    this.fonts,
    this.saveOptions,
  });
  final Widget? fontPicker;
  final ReaderOptions? options;
  final ReaderFonts? fonts;
  final Future<void> Function(ReaderOptions)? saveOptions;
  final bool serif;
  final double size;
  final double leading;
  final TextStyle prose;
  final Future<void> Function({double? size, double? leading, bool? serif})
  onChanged;
  @override
  State<ReaderTypeControls> createState() => _ReaderTypeControlsState();
}

class _ReaderTypeControlsState extends State<ReaderTypeControls> {
  final _size = ValueNotifier<double?>(null);
  final _height = ValueNotifier<double?>(null);
  final _weight = ValueNotifier<double?>(null);
  final _tracking = ValueNotifier<double?>(null);
  final _gap = ValueNotifier<double?>(null);
  final _indent = ValueNotifier<double?>(null);
  late final _sample = Listenable.merge([
    _size,
    _height,
    _weight,
    _tracking,
    _gap,
    _indent,
  ]);
  ReaderOptions? _beforeReset;

  @override
  void didUpdateWidget(ReaderTypeControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    final options = widget.options;
    if (widget.fonts != oldWidget.fonts ||
        options == null ||
        options.weight != 400 ||
        options.paragraphGap != null ||
        options.paragraphIndent != 8 ||
        options.letterSpacing != 0) {
      _beforeReset = null;
    }
  }

  @override
  void dispose() {
    _size.dispose();
    _height.dispose();
    _weight.dispose();
    _tracking.dispose();
    _gap.dispose();
    _indent.dispose();
    super.dispose();
  }

  double get _fontSize => ReaderPreset.boundedSize(_size.value ?? widget.size);

  Widget _sizing(
    BuildContext context,
    double? draft,
    Widget? picker, {
    required bool includeLineHeight,
  }) {
    final theme = Theme.of(context);
    final size = _fontSize;
    final minLine = size > ReaderPreset.minLine ? size : ReaderPreset.minLine;
    final maxLine = size > ReaderPreset.maxLine ? size : ReaderPreset.maxLine;
    final label = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: Space.sm,
          children: [
            Text(
              label.fontSize,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton.filledTonal(
                  tooltip: label.readerDecreaseSize,
                  icon: const Icon(Icons.remove_rounded),
                  onPressed: size <= ReaderPreset.minSize || draft != null
                      ? null
                      : () => savePreference(
                          context,
                          () => widget.onChanged(
                            size: ReaderPreset.boundedSize(size - 1),
                          ),
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Space.sm),
                  child: Text(
                    label.formatNumber(size.round()),
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                IconButton.filledTonal(
                  tooltip: label.readerIncreaseSize,
                  icon: const Icon(Icons.add_rounded),
                  onPressed: size >= ReaderPreset.maxSize || draft != null
                      ? null
                      : () => savePreference(
                          context,
                          () => widget.onChanged(
                            size: ReaderPreset.boundedSize(size + 1),
                          ),
                        ),
                ),
              ],
            ),
          ],
        ),
        SliderTheme(
          data: readingSliderTheme(context),
          child: Slider(
            key: const Key('reader-font-size'),
            min: ReaderPreset.minSize,
            max: ReaderPreset.maxSize,
            divisions: (ReaderPreset.maxSize - ReaderPreset.minSize).round(),
            value: size,
            semanticFormatterCallback: (n) => label.readerOptionSemantics(
              label.fontSize,
              label.formatNumber(n.round()),
            ),
            onChanged: (n) => _size.value = n,
            onChangeEnd: (n) {
              _size.value = null;
              if (n != widget.size) {
                savePreference(context, () => widget.onChanged(size: n));
              }
            },
          ),
        ),
        ?picker,
        if (includeLineHeight)
          ReaderOptionSlider(
            sliderKey: const Key('reader-line-height'),
            label: label.lineHeight,
            min: minLine,
            max: maxLine,
            value: ReaderPreset.boundedLine(size * widget.leading, size),
            preview: _height,
            onCommit: (n) => savePreference(
              context,
              () => widget.onChanged(leading: n / size),
            ),
          ),
      ],
    );
  }

  Widget _preview(BuildContext context, Widget? child) {
    final size = _fontSize;
    final line = ReaderPreset.boundedLine(
      _height.value ?? size * widget.leading,
      size,
    );
    final options = widget.options;
    final style = widget.prose.copyWith(
      fontSize: size,
      height: _size.value == null && _height.value == null
          ? widget.prose.height
          : line.round() / size,
      fontWeight: _weight.value == null
          ? null
          : FontWeight(_weight.value!.round()),
      letterSpacing: _tracking.value == null ? null : _tracking.value! * .25,
    );
    final s = context.l10n;
    final text = [s.readerPageExample, s.readerFontExample].join('\n');
    final indent = ParagraphIndent(
      text,
      _indent.value?.round() ?? options?.paragraphIndent ?? 0,
      null,
    );
    final scaler = MediaQuery.textScalerOf(context);
    final spans = indent.apply(
      ChapterBody.layoutSpans(
        text,
        style,
        scaler,
        _gap.value ?? options?.spacing(size) ?? 0,
        bionic: options?.bionic ?? false,
      ),
    );
    return Text.rich(
      TextSpan(text: spans == null ? text : null, children: spans),
      semanticsLabel: text,
      textDirection: ChapterBody(text: text).directionOf(context),
      textAlign: switch (options?.alignment) {
        ProseAlignment.left => TextAlign.left,
        ProseAlignment.center => TextAlign.center,
        ProseAlignment.right => TextAlign.right,
        ProseAlignment.justify => TextAlign.justify,
        null => TextAlign.start,
      },
      maxLines: scaler.scale(size) > 48 ? 3 : 8,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }

  @override
  Widget build(BuildContext context) {
    final label = context.l10n;
    final collapse = CollapsibleSettingsScope.shouldCollapse(context);
    void save(ReaderOptions options) =>
        savePreference(context, () => widget.saveOptions!(options));
    Widget paragraphSpacing(double value) => ReaderOptionSlider(
      sliderKey: const Key('reader-paragraph-space'),
      label: label.paragraphSpacing,
      value: value,
      max: 24,
      preview: _gap,
      onCommit: (n) => save(widget.options!.copyWith(paragraphGap: n.round())),
    );
    final picker =
        widget.fontPicker ??
        Column(
          children: [
            if (widget.fonts?.active == null)
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: Text(label.readerSerif),
                subtitle: Text(
                  widget.serif ? serifReaderFamily : sansReaderFamily,
                ),
                value: widget.serif,
                onChanged: (v) =>
                    savePreference(context, () => widget.onChanged(serif: v)),
              ),
            if (widget.fonts case final fonts?) ReaderFontChoice(fonts: fonts),
          ],
        );
    final fineTuning = <Widget>[
      if (collapse)
        ValueListenableBuilder<double?>(
          valueListenable: _size,
          builder: (context, _, _) {
            final size = _fontSize;
            final minLine = size > ReaderPreset.minLine
                ? size
                : ReaderPreset.minLine;
            final maxLine = size > ReaderPreset.maxLine
                ? size
                : ReaderPreset.maxLine;
            return ReaderOptionSlider(
              sliderKey: const Key('reader-line-height'),
              label: label.lineHeight,
              min: minLine,
              max: maxLine,
              value: ReaderPreset.boundedLine(size * widget.leading, size),
              preview: _height,
              onCommit: (n) => savePreference(
                context,
                () => widget.onChanged(leading: n / size),
              ),
            );
          },
        ),
      if (widget.options case final options?
          when widget.saveOptions != null) ...[
        ReaderOptionSlider(
          sliderKey: const Key('reader-font-weight'),
          label: label.fontWeight,
          value: options.weight.toDouble(),
          min: 1,
          max: 900,
          preview: _weight,
          onCommit: (n) => save(widget.options!.copyWith(weight: n.round())),
        ),
        if (options.paragraphGap != null)
          paragraphSpacing(options.paragraphGap!.toDouble())
        else
          ValueListenableBuilder<double?>(
            valueListenable: _size,
            builder: (context, _, _) =>
                paragraphSpacing(options.spacing(_fontSize)),
          ),
        ReaderOptionSlider(
          sliderKey: const Key('reader-paragraph-indent'),
          label: label.paragraphIndent,
          value: options.paragraphIndent.toDouble(),
          max: 100,
          divisions: 50,
          preview: _indent,
          onCommit: (n) =>
              save(widget.options!.copyWith(paragraphIndent: n.round())),
        ),
        ReaderOptionSlider(
          sliderKey: const Key('reader-letter-spacing'),
          label: label.optionsLetterSpacing,
          value: options.letterSpacing.toDouble(),
          min: -2,
          max: 8,
          preview: _tracking,
          format: (n) =>
              label.readerSpacingPixels((n * .25).toStringAsFixed(2)),
          onCommit: (n) =>
              save(widget.options!.copyWith(letterSpacing: n.round())),
        ),
        ReaderOptionSlider(
          sliderKey: const Key('reader-reading-speed'),
          label: label.optionsReadingSpeed,
          value: options.readingSpeedWpm.toDouble(),
          min: 100,
          max: 600,
          divisions: 20,
          format: label.optionsWpmValue,
          onCommit: (n) =>
              save(widget.options!.copyWith(readingSpeedWpm: n.round())),
        ),
        if (options.weight != 400 ||
            options.paragraphGap != null ||
            options.paragraphIndent != 8 ||
            options.letterSpacing != 0)
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
              key: const Key('reader-type-reset'),
              onPressed: () {
                _beforeReset = options;
                save(options.copyWith(resetType: true));
              },
              child: Text(label.reset),
            ),
          )
        else if (_beforeReset case final previous?)
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton.icon(
              icon: const Icon(Icons.undo_rounded),
              label: Text(label.undo),
              onPressed: () => save(
                options.copyWith(
                  weight: previous.weight,
                  paragraphGap: previous.paragraphGap,
                  paragraphIndent: previous.paragraphIndent,
                  letterSpacing: previous.letterSpacing,
                ),
              ),
            ),
          ),
      ],
    ];
    if (collapse) {
      final options = widget.options;
      final size = _fontSize;
      final line = ReaderPreset.boundedLine(
        size * widget.leading,
        size,
      ).round();
      final summary = [
        label.readerOptionValue(label.lineHeight, label.formatNumber(line)),
        if (options != null) ...[
          label.readerOptionValue(
            label.fontWeight,
            label.formatNumber(options.weight),
          ),
          label.readerOptionValue(
            label.paragraphSpacing,
            label.formatNumber(
              (options.paragraphGap?.toDouble() ?? options.spacing(size))
                  .round(),
            ),
          ),
        ],
      ].join(' · ');
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ReadingControlTray(
            padding: const EdgeInsets.fromLTRB(
              Space.md,
              Space.sm,
              Space.md,
              Space.md,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ValueListenableBuilder<double?>(
                  valueListenable: _size,
                  builder: (context, draft, child) =>
                      _sizing(context, draft, child, includeLineHeight: false),
                  child: picker,
                ),
                const SizedBox(height: Space.sm),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainerLow,
                    borderRadius: Space.control,
                    border: Border.all(
                      color: readingOverlayBorderColor(context, alpha: .25),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(Space.md),
                    child: ListenableBuilder(
                      listenable: _sample,
                      builder: _preview,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (fineTuning.isNotEmpty) ...[
            const SizedBox(height: Space.sm),
            CollapsibleSettingsCard(
              storageId: 'reader-section-typography',
              icon: Icons.format_line_spacing_rounded,
              title: label.typography,
              subtitle: summary,
              children: fineTuning,
            ),
          ],
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ValueListenableBuilder<double?>(
          valueListenable: _size,
          builder: (context, draft, child) =>
              _sizing(context, draft, child, includeLineHeight: true),
          child: picker,
        ),
        ...fineTuning,
        const Divider(),
        ListenableBuilder(listenable: _sample, builder: _preview),
      ],
    );
  }
}

/// Keep each drag local. Only controls that affect the live type sample
/// forward a draft value, and the settings owner sees one commit on release.
class ReaderOptionSlider extends StatefulWidget {
  const ReaderOptionSlider({
    super.key,
    this.sliderKey,
    required this.label,
    required this.value,
    required this.max,
    required this.onCommit,
    this.min = 0,
    this.divisions,
    this.icon,
    this.format,
    this.preview,
  });

  final Key? sliderKey;
  final String label;
  final double value, min, max;
  final int? divisions;
  final IconData? icon;
  final String Function(int)? format;
  final ValueNotifier<double?>? preview;
  final ValueChanged<double> onCommit;

  @override
  State<ReaderOptionSlider> createState() => _ReaderOptionSliderState();
}

class _ReaderOptionSliderState extends State<ReaderOptionSlider> {
  double? _draft;

  void _update(double? value) {
    if (_draft == value) return;
    setState(() => _draft = value);
    widget.preview?.value = value;
  }

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final value = (_draft ?? widget.value)
        .clamp(widget.min, widget.max)
        .toDouble();
    String display(double n) =>
        widget.format?.call(n.round()) ?? labels.formatNumber(n.round());
    final displayed = display(value);
    final divisions = widget.max > widget.min
        ? widget.divisions ?? (widget.max - widget.min).ceil()
        : null;
    final slider = SliderTheme(
      data: readingSliderTheme(context),
      child: Slider(
        key: widget.sliderKey,
        value: value,
        min: widget.min,
        max: widget.max,
        divisions: divisions,
        label: widget.icon == null ? null : displayed,
        semanticFormatterCallback: (n) =>
            labels.readerOptionSemantics(widget.label, display(n)),
        onChanged: divisions == null ? null : _update,
        onChangeEnd: (n) {
          _update(null);
          if (n != widget.value) widget.onCommit(n);
        },
      ),
    );
    final icon = widget.icon;
    if (icon != null) {
      return Row(
        children: [
          Tooltip(message: widget.label, child: Icon(icon)),
          Expanded(child: slider),
          Text(displayed),
        ],
      );
    }
    final step = divisions == null
        ? 0.0
        : (widget.max - widget.min) / divisions;
    void adjust(double delta) {
      widget.onCommit((value + delta).clamp(widget.min, widget.max).toDouble());
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(labels.readerOptionValue(widget.label, displayed)),
        if (widget.preview == null)
          slider
        else
          Row(
            children: [
              IconButton(
                tooltip: labels.readingFlowDecrease(widget.label),
                onPressed: value <= widget.min || _draft != null
                    ? null
                    : () => adjust(-step),
                icon: const Icon(Icons.remove_rounded),
              ),
              Expanded(child: slider),
              IconButton(
                tooltip: labels.readingFlowIncrease(widget.label),
                onPressed: value >= widget.max || _draft != null
                    ? null
                    : () => adjust(step),
                icon: const Icon(Icons.add_rounded),
              ),
            ],
          ),
      ],
    );
  }
}
