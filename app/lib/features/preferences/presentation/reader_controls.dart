import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';

String paletteLabel(BuildContext context, Palette choice) => switch (choice) {
  Palette.system => context.l10n.system,
  Palette.paper => 'Paper',
  Palette.night => context.l10n.dark,
  Palette.oled => 'OLED',
  Palette.ink => 'E-Ink',
};

Future<void> savePreference(
  BuildContext context,
  Future<void> Function() write,
) async {
  try {
    await write();
  } catch (_) {
    if (context.mounted) {
      notify(context, 'Could not save this preference. Try again.');
    }
  }
}

class AppearanceChoices extends StatelessWidget {
  const AppearanceChoices({
    super.key,
    required this.value,
    required this.onChanged,
  });
  final Palette value;
  final Future<void> Function(Palette) onChanged;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: Space.sm,
    runSpacing: Space.xs,
    children: [
      for (final choice in Palette.values)
        ChoiceChip(
          label: Text(paletteLabel(context, choice)),
          selected: choice == value,
          onSelected: (selected) {
            if (selected) savePreference(context, () => onChanged(choice));
          },
        ),
    ],
  );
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
  });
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
  double? _height;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final size = (_size ?? widget.size).clamp(14.0, 36.0);
    final height = (_height ?? widget.leading).clamp(1.2, 2.2);
    final label = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label.typography, style: theme.textTheme.titleMedium),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: const Text('Serif typeface'),
          subtitle: Text(widget.serif ? 'Lora' : 'Roboto'),
          value: widget.serif,
          onChanged: (v) =>
              savePreference(context, () => widget.onChanged(serif: v)),
        ),
        Text('${label.fontSize} · ${label.formatNumber(size.round())}'),
        Slider(
          min: 14,
          max: 36,
          divisions: 22,
          value: size,
          semanticFormatterCallback: (n) =>
              '${label.fontSize} ${label.formatNumber(n.round())}',
          onChanged: (n) => setState(() => _size = n),
          onChangeEnd: (n) {
            setState(() => _size = null);
            savePreference(context, () => widget.onChanged(size: n));
          },
        ),
        Text('${label.lineHeight} · ${height.toStringAsFixed(2)}'),
        Slider(
          min: 1.2,
          max: 2.2,
          divisions: 20,
          value: height,
          semanticFormatterCallback: (n) =>
              '${label.lineHeight} ${n.toStringAsFixed(2)}',
          onChanged: (n) => setState(() => _height = n),
          onChangeEnd: (n) {
            setState(() => _height = null);
            savePreference(context, () => widget.onChanged(leading: n));
          },
        ),
        const Divider(),
        Text(
          'The first light of the morning fell across the open page.',
          style: _size == null && _height == null
              ? widget.prose
              : widget.prose.copyWith(fontSize: size, height: height),
        ),
      ],
    );
  }
}
