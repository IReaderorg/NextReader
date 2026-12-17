import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';

extension ShelfLayoutText on ShelfLayout {
  String title(AppStrings strings) => switch (this) {
    ShelfLayout.compact => strings.compactLayout,
    ShelfLayout.comfortable => strings.comfortableLayout,
    ShelfLayout.cover => strings.coverOnlyLayout,
    ShelfLayout.list => strings.listLayout,
  };
}

/// The library sheet stages changes until Apply. The full settings page
/// persists the same events directly. A slider drag emits one change.
class LibraryDisplayControls extends StatefulWidget {
  const LibraryDisplayControls({
    super.key,
    required this.layout,
    required this.columns,
    required this.onLayoutChanged,
    required this.onColumnsChanged,
  });
  final ShelfLayout layout;
  final int columns;
  final ValueChanged<ShelfLayout> onLayoutChanged;
  final ValueChanged<int> onColumnsChanged;

  @override
  State<LibraryDisplayControls> createState() => _LibraryDisplayControlsState();
}

class _LibraryDisplayControlsState extends State<LibraryDisplayControls> {
  int? _preview;
  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final columns = _preview ?? widget.columns;
    String count(int n) => n == 0 ? strings.auto : strings.formatNumber(n);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RadioGroup<ShelfLayout>(
          groupValue: widget.layout,
          onChanged: (value) {
            if (value != null && value != widget.layout) {
              widget.onLayoutChanged(value);
            }
          },
          child: Column(
            children: [
              for (final layout in ShelfLayout.values)
                RadioListTile<ShelfLayout>(
                  title: Text(layout.title(strings)),
                  value: layout,
                  selected: layout == widget.layout,
                ),
            ],
          ),
        ),
        if (widget.layout != ShelfLayout.list)
          Padding(
            padding: Space.gutter,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('${strings.columns} · ${count(columns)}'),
                Slider(
                  min: 0,
                  max: 8,
                  divisions: 8,
                  value: columns.toDouble(),
                  semanticFormatterCallback: (v) =>
                      '${strings.columns} ${count(v.round())}',
                  onChanged: (v) => setState(() => _preview = v.round()),
                  onChangeEnd: (v) {
                    setState(() => _preview = null);
                    widget.onColumnsChanged(v.round());
                  },
                ),
              ],
            ),
          ),
      ],
    );
  }
}
