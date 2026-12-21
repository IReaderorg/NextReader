import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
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
    this.brightnessFilter,
  });
  final Palette value;
  final Future<void> Function(Palette) onChanged;
  final Brightness? brightnessFilter;

  @override
  Widget build(BuildContext context) {
    final platform = MediaQuery.platformBrightnessOf(context);
    final outline = Theme.of(context).colorScheme.outlineVariant;
    final items = brightnessFilter == null
        ? Palette.values
        : Palette.values.where(
            (choice) =>
                ReaderDesign.isDark(choice, platform) ==
                (brightnessFilter == Brightness.dark),
          );
    return Wrap(
      spacing: Space.sm,
      runSpacing: Space.sm,
      children: [
        for (final choice in items)
          Builder(
            builder: (context) {
              final swatch = ReaderDesign.swatch(choice, platform);
              return ChoiceChip(
                avatar: Container(
                  width: 18,
                  height: 18,
                  decoration: BoxDecoration(
                    color: swatch.surface,
                    shape: BoxShape.circle,
                    border: Border.all(color: outline),
                  ),
                  alignment: Alignment.center,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: swatch.primary,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
                label: Text(paletteLabel(context, choice)),
                selected: choice == value,
                onSelected: (selected) {
                  if (selected) {
                    savePreference(context, () => onChanged(choice));
                  }
                },
              );
            },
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
  double? _size;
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
    final size = (_size ?? widget.size).clamp(14.0, 36.0);
    final height = (_height ?? widget.leading).clamp(1.2, 2.2);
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
                  onPressed: size <= 14 || _size != null ? null : () =>
                      savePreference(context, () => widget.onChanged(
                        size: (size - 1).clamp(14.0, 36.0).toDouble(),
                      )),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Space.sm),
                  child: Text(label.formatNumber(size.round())),
                ),
                IconButton.filled(
                  tooltip: label.readerIncreaseSize,
                  icon: const Icon(Icons.add_rounded),
                  onPressed: size >= 36 || _size != null ? null : () =>
                      savePreference(context, () => widget.onChanged(
                        size: (size + 1).clamp(14.0, 36.0).toDouble(),
                      )),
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
          min: 14,
          max: 36,
          divisions: 22,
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
            label.readerLineHeight(height),
          ),
        ),
        Slider(
          min: 1.2,
          max: 2.2,
          divisions: 20,
          value: height,
          semanticFormatterCallback: (n) => label.readerOptionSemantics(
            label.lineHeight,
            label.readerLineHeight(n),
          ),
          onChanged: (n) => setState(() => _height = n),
          onChangeEnd: (n) {
            setState(() => _height = null);
            savePreference(context, () => widget.onChanged(leading: n));
          },
        ),
        if (widget.options case final options?
            when widget.saveOptions != null) ...[
          _adjustment(options, true, size),
          _adjustment(options, false, size),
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
