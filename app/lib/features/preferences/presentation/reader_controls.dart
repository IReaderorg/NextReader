import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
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
        .where((p) => p.light != null && p.dark != null)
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
          height: 48 + MediaQuery.textScalerOf(context).scale(14),
          child: ListView.separated(
            key: storageKey,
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
    this.options,
    this.fonts,
    this.saveOptions,
  });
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
  double? _size, _indent;
  double? _height, _gap, _weight, _letterSpacing, _wpm;

  Widget _adjustment(ReaderOptions options, bool weight, double size) {
    final labels = context.l10n;
    final name = weight ? labels.fontWeight : labels.paragraphSpacing;
    final value = weight
        ? _weight ?? options.weight.toDouble()
        : _gap ?? options.spacing(size);
    void preview(double? n) => setState(() {
      if (weight) {
        _weight = n;
      } else {
        _gap = n;
      }
    });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          labels.readerOptionValue(name, labels.formatNumber(value.round())),
        ),
        Slider(
          key: Key(weight ? 'reader-font-weight' : 'reader-paragraph-space'),
          min: weight ? 1 : 0,
          max: weight ? 900 : 24,
          divisions: weight ? 899 : 24,
          value: value,
          semanticFormatterCallback: (n) => labels.readerOptionSemantics(
            name,
            labels.formatNumber(n.round()),
          ),
          onChanged: preview,
          onChangeEnd: (n) {
            preview(null);
            savePreference(
              context,
              () => widget.saveOptions!(
                options.copyWith(
                  weight: weight ? n.round() : null,
                  paragraphGap: weight ? null : n.round(),
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final size = ReaderPreset.boundedSize(_size ?? widget.size);
    final minLine = size > ReaderPreset.minLine ? size : ReaderPreset.minLine;
    final maxLine = size > ReaderPreset.maxLine ? size : ReaderPreset.maxLine;
    final line = ReaderPreset.boundedLine(
      _height ?? size * widget.leading,
      size,
    );
    final height = line / size;
    final label = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: Space.sm,
          children: [
            Text(label.fontSize, style: theme.textTheme.labelLarge),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton.filled(
                  tooltip: label.readerDecreaseSize,
                  icon: const Icon(Icons.remove_rounded),
                  onPressed: size <= ReaderPreset.minSize || _size != null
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
                  child: Text(label.formatNumber(size.round())),
                ),
                IconButton.filled(
                  tooltip: label.readerIncreaseSize,
                  icon: const Icon(Icons.add_rounded),
                  onPressed: size >= ReaderPreset.maxSize || _size != null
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
        if (widget.fonts?.active == null)
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: Text(label.readerSerif),
            subtitle: Text(widget.serif ? serifReaderFamily : sansReaderFamily),
            value: widget.serif,
            onChanged: (v) =>
                savePreference(context, () => widget.onChanged(serif: v)),
          ),
        if (widget.fonts case final fonts?) ReaderFontChoice(fonts: fonts),
        Text(
          label.readerOptionValue(
            label.fontSize,
            label.formatNumber(size.round()),
          ),
        ),
        Slider(
          key: const Key('reader-font-size'),
          min: ReaderPreset.minSize,
          max: ReaderPreset.maxSize,
          divisions: (ReaderPreset.maxSize - ReaderPreset.minSize).round(),
          value: size,
          semanticFormatterCallback: (n) => label.readerOptionSemantics(
            label.fontSize,
            label.formatNumber(n.round()),
          ),
          onChanged: (n) => setState(() => _size = n),
          onChangeEnd: (n) {
            setState(() => _size = null);
            savePreference(context, () => widget.onChanged(size: n));
          },
        ),
        Text(
          label.readerOptionValue(
            label.lineHeight,
            label.formatNumber(line.round()),
          ),
        ),
        Slider(
          key: const Key('reader-line-height'),
          min: minLine,
          max: maxLine,
          divisions: maxLine > minLine ? (maxLine - minLine).ceil() : null,
          value: line,
          semanticFormatterCallback: (n) => label.readerOptionSemantics(
            label.lineHeight,
            label.formatNumber(n.round()),
          ),
          onChanged: (n) => setState(() => _height = n),
          onChangeEnd: (n) {
            setState(() => _height = null);
            savePreference(context, () => widget.onChanged(leading: n / size));
          },
        ),
        if (widget.options case final options?
            when widget.saveOptions != null) ...[
          _adjustment(options, true, size),
          _adjustment(options, false, size),
          Text(
            context.l10n.readerOptionValue(
              context.l10n.paragraphIndent,
              context.l10n.formatNumber(
                _indent?.round() ?? options.paragraphIndent,
              ),
            ),
          ),
          Slider(
            key: const Key('reader-paragraph-indent'),
            max: 100,
            divisions: 50,
            value: _indent ?? options.paragraphIndent.toDouble(),
            semanticFormatterCallback: (n) =>
                context.l10n.readerOptionSemantics(
                  context.l10n.paragraphIndent,
                  context.l10n.formatNumber(n.round()),
                ),
            onChanged: (n) => setState(() => _indent = n),
            onChangeEnd: (n) {
              setState(() => _indent = null);
              savePreference(
                context,
                () => widget.saveOptions!(
                  options.copyWith(paragraphIndent: n.round()),
                ),
              );
            },
          ),
          Text(
            label.readerOptionValue(
              label.optionsLetterSpacing,
              '${((_letterSpacing ?? options.letterSpacing) * 0.25).toStringAsFixed(2)} px',
            ),
          ),
          Slider(
            key: const Key('reader-letter-spacing'),
            min: -2,
            max: 8,
            divisions: 10,
            value: (_letterSpacing ?? options.letterSpacing).toDouble(),
            semanticFormatterCallback: (n) => label.readerOptionSemantics(
              label.optionsLetterSpacing,
              '${(n * 0.25).toStringAsFixed(2)} px',
            ),
            onChanged: (n) => setState(() => _letterSpacing = n),
            onChangeEnd: (n) {
              setState(() => _letterSpacing = null);
              savePreference(
                context,
                () => widget.saveOptions!(
                  options.copyWith(letterSpacing: n.round()),
                ),
              );
            },
          ),
          Text(
            label.readerOptionValue(
              label.optionsReadingSpeed,
              label.optionsWpmValue((_wpm ?? options.readingSpeedWpm).round()),
            ),
          ),
          Slider(
            key: const Key('reader-reading-speed'),
            min: 100,
            max: 600,
            divisions: 20,
            value: (_wpm ?? options.readingSpeedWpm).toDouble(),
            semanticFormatterCallback: (n) => label.readerOptionSemantics(
              label.optionsReadingSpeed,
              label.optionsWpmValue(n.round()),
            ),
            onChanged: (n) => setState(() => _wpm = n),
            onChangeEnd: (n) {
              setState(() => _wpm = null);
              savePreference(
                context,
                () => widget.saveOptions!(
                  options.copyWith(readingSpeedWpm: n.round()),
                ),
              );
            },
          ),
          if (options.weight != 400 ||
              options.paragraphGap != null ||
              options.paragraphIndent != 8 ||
              options.letterSpacing != 0)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(
                key: const Key('reader-type-reset'),
                onPressed: () => savePreference(
                  context,
                  () => widget.saveOptions!(options.copyWith(resetType: true)),
                ),
                child: Text(label.reset),
              ),
            ),
        ],
        const Divider(),
        Text(
          label.readerPageExample,
          maxLines: size > 48 ? 2 : null,
          overflow: size > 48 ? TextOverflow.ellipsis : null,
          style:
              _size == null &&
                  _height == null &&
                  _weight == null &&
                  _letterSpacing == null
              ? widget.prose
              : widget.prose.copyWith(
                  fontSize: size,
                  height: height,
                  fontWeight: _weight == null
                      ? null
                      : FontWeight(_weight!.round()),
                  letterSpacing: _letterSpacing == null
                      ? null
                      : _letterSpacing! * 0.25,
                ),
        ),
      ],
    );
  }
}
