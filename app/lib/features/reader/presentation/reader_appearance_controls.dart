import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../../preferences/presentation/reader_controls.dart';
import '../domain/reader_options.dart';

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

  Widget _dot(Color color) => Container(
    width: 28,
    height: 28,
    decoration: BoxDecoration(
      color: color,
      shape: BoxShape.circle,
      border: Border.all(color: const Color(0x65808080)),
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
          onChanged(color);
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
                          icon: _dot(Color(pair.$1)),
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
      trailing: _dot(selected),
      onTap: () => _edit(context),
    );
  }
}

class ReaderAppearanceControls extends StatelessWidget {
  const ReaderAppearanceControls({super.key, required this.settings});
  final ReadingPreferences settings;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final heading = theme.textTheme.titleMedium;
    final strings = context.l10n;
    final options = settings.readerOptions;
    void save(ReaderOptions next) =>
        savePreference(context, () => settings.saveReaderOptions(next));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(strings.appearance, style: heading),
            if (options.ink != null || options.paper != null)
              TextButton(
                key: const Key('reader-paper-reset'),
                onPressed: () =>
                    save(options.copyWith(resetPaper: true, resetInk: true)),
                child: Text(strings.reset),
              ),
          ],
        ),
        const SizedBox(height: Space.sm),
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.sm,
          children: [
            for (final (index, pair) in _presets.indexed)
              Semantics(
                selected: options.paper == pair.$1 && options.ink == pair.$2,
                button: true,
                child: Tooltip(
                  message: strings.readerPaperPair(
                    _hex(Color(pair.$1)),
                    _hex(Color(pair.$2)),
                  ),
                  child: Material(
                    color: Color(pair.$1),
                    shape: RoundedRectangleBorder(
                      borderRadius: Space.control,
                      side: BorderSide(color: theme.colorScheme.outline),
                    ),
                    child: InkWell(
                      key: Key('reader-paper-$index'),
                      borderRadius: Space.control,
                      onTap: () =>
                          save(options.copyWith(paper: pair.$1, ink: pair.$2)),
                      child: SizedBox.square(
                        dimension: Space.target,
                        child: Center(
                          child:
                              options.paper == pair.$1 && options.ink == pair.$2
                              ? Icon(Icons.check_rounded, color: Color(pair.$2))
                              : ExcludeSemantics(
                                  child: FittedBox(
                                    child: Text(
                                      strings.readerTypeExample,
                                      style: settings.prose.copyWith(
                                        color: Color(pair.$2),
                                        fontSize: 18,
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
          ],
        ),
        ReaderColorChoice(
          label: strings.backgroundColor,
          value: options.paper == null ? null : Color(options.paper!),
          fallback: theme.colorScheme.surface,
          onChanged: (color) => save(
            options.copyWith(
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
            options.copyWith(ink: color?.toARGB32(), resetInk: color == null),
          ),
        ),
        ReaderAlignmentControl(options: options, onChanged: save),
        const SizedBox(height: Space.lg),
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
