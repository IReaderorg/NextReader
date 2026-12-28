import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart' show HorizontalScrollStrip;
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../../preferences/presentation/reader_controls.dart';
import '../display.dart';
import '../domain/reader_options.dart';
import 'reader_backdrop.dart';

// Pairs from IReader's ReaderThemePreferences.
const _presets = <(int, int)>[
  (0xff000000, 0xffffffff),
  (0xffffffff, 0xff000000),
  (0xff262626, 0xffe9e9e9),
  (0xff405a61, 0xffffffff),
  (0xfff8f9fa, 0xff333333),
  (0xff96adfc, 0xff000000),
  (0xffdbe1f1, 0xff000000),
  (0xffeddd6e, 0xff000000),
  (0xffa8f29a, 0xff000000),
  (0xffe9d66b, 0xff000000),
  (0xffedd1b0, 0xff000000),
  (0xffb987dc, 0xff000000),
  (0xffe0a6aa, 0xff000000),
  (0xfff8fd89, 0xff000000),
];

String _hex(Color color) =>
    '#${color.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';

class ReaderColorChoice extends StatelessWidget {
  const ReaderColorChoice({
    super.key,
    required this.label,
    required this.value,
    required this.fallback,
    required this.onChanged,
    this.transparent = false,
  });
  final String label;
  final Color? value;
  final Color fallback;
  final ValueChanged<Color?> onChanged;
  final bool transparent;

  Widget _dot(BuildContext context, Color color) => Container(
    width: 28,
    height: 28,
    decoration: BoxDecoration(
      color: color,
      shape: BoxShape.circle,
      border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
    ),
  );

  Future<void> _edit(BuildContext context) async {
    final strings = context.l10n;
    final initial = _hex(value ?? fallback);
    String input = initial;
    await showDialog<void>(
      context: context,
      builder: (dialog) {
        void choose(Color? color) {
          Navigator.pop(dialog);
          if (context.mounted && color != value) onChanged(color);
        }

        return StatefulBuilder(
          builder: (context, refresh) {
            final clean = input.trim().replaceFirst(RegExp(r'^#'), '');
            final code = RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(clean)
                ? int.tryParse(clean, radix: 16)
                : null;
            return AlertDialog(
              scrollable: true,
              title: Text(label),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    initialValue: initial,
                    maxLength: 7,
                    autocorrect: false,
                    enableSuggestions: false,
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(
                      labelText: strings.readerColorCode,
                      suffixIcon: code == null
                          ? null
                          : Icon(Icons.circle, color: Color(0xff000000 | code)),
                    ),
                    onChanged: (text) => refresh(() => input = text),
                  ),
                  Wrap(
                    children: [
                      if (transparent)
                        IconButton(
                          key: const Key('reader-color-transparent'),
                          tooltip: strings.readerTransparent,
                          onPressed: () => choose(Colors.transparent),
                          icon: const Icon(Icons.block_rounded),
                        ),
                      for (final pair in _presets)
                        IconButton(
                          tooltip: _hex(Color(pair.$1)),
                          onPressed: () => choose(Color(pair.$1)),
                          icon: _dot(context, Color(pair.$1)),
                        ),
                    ],
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => choose(null),
                  child: Text(strings.reset),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: Text(strings.cancel),
                ),
                FilledButton(
                  onPressed: code == null
                      ? null
                      : () => choose(Color(0xff000000 | code)),
                  child: Text(strings.apply),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final selected = value ?? fallback;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(label),
      subtitle: Text(
        selected.a == 0 ? context.l10n.readerTransparent : _hex(selected),
        textDirection: selected.a == 0 ? null : TextDirection.ltr,
      ),
      trailing: _dot(context, selected),
      onTap: () => _edit(context),
    );
  }
}

class ReaderAppearanceControls extends StatelessWidget {
  const ReaderAppearanceControls({
    super.key,
    required this.settings,
    this.showBackdrop = true,
  });
  final ReadingPreferences settings;
  final bool showBackdrop;

  static const _headingKey = Key('reader-appearance-heading');
  static const _paperKey = Key('reader-paper-options');

  static List<String> searchLabels(BuildContext context, Widget item) {
    final s = context.l10n;
    return switch (item) {
      _ReaderBrightness() => [s.customBrightness, s.brightness],
      ReaderBackdropChoice() => [s.readerBackdropTitle],
      ReaderColorChoice(:final label) => [label],
      _ when item.key == _headingKey => [s.appearance],
      _ when item.key == _paperKey => [s.quotePaper],
      _ => const [],
    };
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: sections(context),
  );

  List<Widget> sections(BuildContext context) {
    final theme = Theme.of(context);
    final heading = theme.textTheme.titleMedium;
    final strings = context.l10n;
    final options = settings.readerOptions;
    void save(ReaderOptions next) =>
        savePreference(context, () => settings.saveReaderOptions(next));

    return [
      Wrap(
        key: _headingKey,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(strings.appearance, style: heading),
          if (options.ink != null || options.paper != null)
            TextButton(
              key: const Key('reader-paper-reset'),
              onPressed: () => save(
                settings.readerOptions.copyWith(
                  resetPaper: true,
                  resetInk: true,
                ),
              ),
              child: Text(strings.reset),
            ),
        ],
      ),
      const SizedBox(height: Space.sm),
      _ReaderBrightness(settings: settings, onChanged: save),
      const SizedBox(height: Space.sm),
      _paperChoices(context, save),
      if (showBackdrop) ReaderBackdropChoice(settings: settings),
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: Text(strings.readerTextShadow),
        subtitle: settings.supportsTextShadow
            ? null
            : Text(strings.readerShadowInk),
        value: options.textShadow,
        onChanged: (value) =>
            save(settings.readerOptions.copyWith(textShadow: value)),
      ),
      ReaderColorChoice(
        label: strings.backgroundColor,
        value: options.paper == null ? null : Color(options.paper!),
        fallback: theme.colorScheme.surface,
        onChanged: (color) => save(
          settings.readerOptions.copyWith(
            paper: color?.toARGB32(),
            resetPaper: color == null,
          ),
        ),
      ),
      ReaderColorChoice(
        label: strings.textColor,
        value: options.ink == null ? null : Color(options.ink!),
        fallback: theme.colorScheme.onSurface,
        onChanged: (color) => save(
          settings.readerOptions.copyWith(
            ink: color?.toARGB32(),
            resetInk: color == null,
          ),
        ),
      ),
      const SizedBox(height: Space.lg),
    ];
  }

  Widget _paperChoices(BuildContext context, ValueChanged<ReaderOptions> save) {
    final theme = Theme.of(context);
    final strings = context.l10n;
    final options = settings.readerOptions;
    final title = Text(strings.quotePaper, style: theme.textTheme.titleMedium);
    const diameter = 60.0;
    final choices = SizedBox(
      height: 80,
      child: HorizontalScrollStrip(
        builder: (context, controller) => ListView.separated(
          key: const PageStorageKey('reader-paper-choices'),
          controller: controller,
          primary: false,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(
            horizontal: Space.xs,
            vertical: 10,
          ),
          itemCount: _presets.length,
          separatorBuilder: (_, _) => const SizedBox(width: Space.sm),
          itemBuilder: (context, index) {
            final (paper, ink) = _presets[index];
            final selected = options.paper == paper && options.ink == ink;
            final label = strings.readerPaperPair(
              _hex(Color(paper)),
              _hex(Color(ink)),
            );
            return Semantics(
              selected: selected,
              inMutuallyExclusiveGroup: true,
              button: true,
              child: Tooltip(
                message: label,
                child: Material(
                  color: theme.colorScheme.surface,
                  shape: CircleBorder(
                    side: BorderSide(
                      color: selected
                          ? theme.colorScheme.primary
                          : theme.colorScheme.outlineVariant,
                      width: selected ? 2 : 1,
                    ),
                  ),
                  child: InkWell(
                    key: Key('reader-paper-$index'),
                    customBorder: const CircleBorder(),
                    onTap: () {
                      if (!selected) {
                        save(
                          settings.readerOptions.copyWith(
                            paper: paper,
                            ink: ink,
                          ),
                        );
                      }
                    },
                    child: SizedBox.square(
                      dimension: diameter,
                      child: Center(
                        child: Ink(
                          width: Space.target,
                          height: Space.target,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Color(paper),
                          ),
                          child: selected
                              ? Icon(Icons.check_rounded, color: Color(ink))
                              : ExcludeSemantics(
                                  child: Padding(
                                    padding: const EdgeInsets.all(Space.sm),
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Text(
                                        strings.readerTypeExample,
                                        style: theme.textTheme.titleMedium
                                            ?.copyWith(color: Color(ink)),
                                      ),
                                    ),
                                  ),
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
    return Column(
      key: _paperKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        title,
        const SizedBox(height: Space.xs),
        choices,
      ],
    );
  }
}

class _ReaderBrightness extends StatefulWidget {
  const _ReaderBrightness({required this.settings, required this.onChanged});
  final ReadingPreferences settings;
  final ValueChanged<ReaderOptions> onChanged;

  @override
  State<_ReaderBrightness> createState() => _ReaderBrightnessState();
}

class _ReaderBrightnessState extends State<_ReaderBrightness> {
  double? _preview;

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final available = DisplayRequest.supportsBrightness;
    final options = widget.settings.readerOptions;
    final enabled = available && options.windowBrightness != null;
    final level =
        _preview ??
        options.brightness
            .clamp(ReaderOptions.minBrightness, ReaderOptions.maxBrightness)
            .toDouble();
    return Column(
      children: [
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: Text(strings.customBrightness),
          subtitle: Text(
            available
                ? strings.readerBrightnessHint(
                    ReaderOptions.minBrightness,
                    ReaderOptions.maxBrightness,
                    ReaderOptions.minControlsBrightness,
                  )
                : strings.readerBrightnessUnsupported,
          ),
          value: enabled,
          onChanged: available
              ? (value) {
                  _preview = null;
                  widget.onChanged(
                    widget.settings.readerOptions.copyWith(
                      customBrightness: value,
                    ),
                  );
                }
              : null,
        ),
        if (available)
          Row(
            children: [
              const Icon(Icons.light_mode_rounded),
              Expanded(
                child: Slider(
                  key: const Key('reader-brightness'),
                  value: level,
                  min: ReaderOptions.minBrightness.toDouble(),
                  max: ReaderOptions.maxBrightness.toDouble(),
                  divisions:
                      ReaderOptions.maxBrightness - ReaderOptions.minBrightness,
                  label: strings.readerProgressPercent(level.round()),
                  semanticFormatterCallback: (value) =>
                      strings.readerOptionSemantics(
                        strings.brightness,
                        strings.readerProgressPercent(value.round()),
                      ),
                  onChanged: enabled
                      ? (value) => setState(() => _preview = value)
                      : null,
                  onChangeEnd: enabled
                      ? (value) {
                          if (!mounted ||
                              widget.settings.readerOptions.windowBrightness ==
                                  null) {
                            return;
                          }
                          setState(() => _preview = null);
                          widget.onChanged(
                            widget.settings.readerOptions.copyWith(
                              brightness: value.round(),
                            ),
                          );
                        }
                      : null,
                ),
              ),
              const Icon(Icons.brightness_7_rounded),
            ],
          ),
      ],
    );
  }
}

class ReaderAlignmentControl extends StatelessWidget {
  const ReaderAlignmentControl({
    super.key,
    required this.options,
    required this.onChanged,
  });
  final ReaderOptions options;
  final ValueChanged<ReaderOptions> onChanged;

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final heading = Theme.of(context).textTheme.titleMedium;
    final alignments = {
      ProseAlignment.left: (
        Icons.format_align_left_rounded,
        strings.textAlignLeft,
      ),
      ProseAlignment.center: (
        Icons.format_align_center_rounded,
        strings.textAlignCenter,
      ),
      ProseAlignment.right: (
        Icons.format_align_right_rounded,
        strings.textAlignRight,
      ),
      ProseAlignment.justify: (
        Icons.format_align_justify_rounded,
        strings.textAlignJustify,
      ),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(strings.textAlignment, style: heading),
        Wrap(
          spacing: Space.sm,
          children: [
            for (final item in alignments.entries)
              IconButton.filledTonal(
                tooltip: item.value.$2,
                icon: Icon(item.value.$1),
                isSelected: options.alignment == item.key,
                onPressed: () =>
                    onChanged(options.copyWith(alignment: item.key)),
              ),
          ],
        ),
      ],
    );
  }
}
