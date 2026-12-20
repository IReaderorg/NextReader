import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

/// Local bulk selection shares the existing long-press action. Descendant
/// buttons (resume, transfer) and text fields retain their own key handling.
class SelectionShortcut extends StatefulWidget {
  const SelectionShortcut({
    super.key,
    required this.selected,
    required this.onSelect,
    required this.builder,
  });

  final bool selected;
  final VoidCallback? onSelect;
  final Widget Function(FocusNode row) builder;

  @override
  State<SelectionShortcut> createState() => _SelectionShortcutState();
}

class _SelectionShortcutState extends State<SelectionShortcut> {
  static const _toggle = SingleActivator(LogicalKeyboardKey.space, shift: true);
  final _row = FocusNode();

  @override
  void dispose() {
    _row.dispose();
    super.dispose();
  }

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    final select = widget.onSelect;
    if (select == null ||
        !_row.hasPrimaryFocus ||
        !_toggle.accepts(event, HardwareKeyboard.instance)) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) select();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    includeSemantics: false,
    onKeyEvent: _key,
    child: Semantics(
      onLongPressHint: widget.onSelect == null
          ? null
          : widget.selected
          ? context.l10n.selectionRemoveItem
          : context.l10n.selectionAddItem,
      child: widget.builder(_row),
    ),
  );
}
