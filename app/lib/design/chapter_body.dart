import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, RenderEditable, RenderObject;
import 'package:material_ui/material_ui.dart';

import '../settings.dart';

class ReadingScope extends InheritedNotifier<ReadingPreferences> {
  const ReadingScope({
    super.key,
    required ReadingPreferences preferences,
    required super.child,
  }) : super(notifier: preferences);

  static ReadingPreferences? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ReadingScope>()?.notifier;
}

/// Plain live chapters and annotated library chapters share typography,
/// selection, platform menus, and exact offset navigation.
class ChapterBody extends StatefulWidget {
  const ChapterBody({
    super.key,
    required this.text,
    this.spans,
    this.focus,
    this.onAnnotate,
  });
  final String text;
  final List<TextSpan>? spans;
  final TextRange? focus;
  final ValueChanged<TextRange>? onAnnotate;

  @override
  State<ChapterBody> createState() => _ChapterBodyState();
}

class _ChapterBodyState extends State<ChapterBody> {
  @override
  void initState() {
    super.initState();
    _reveal();
  }

  @override
  void didUpdateWidget(ChapterBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focus != widget.focus || oldWidget.text != widget.text) {
      _reveal();
    }
  }

  void _reveal() {
    final focus = widget.focus;
    if (focus == null ||
        !focus.isValid ||
        focus.isCollapsed ||
        focus.end > widget.text.length) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.focus != focus) return;
      final root = context.findRenderObject();
      final position = Scrollable.maybeOf(
        context,
        axis: Axis.vertical,
      )?.position;
      if (root == null || position == null || !position.hasContentDimensions) {
        return;
      }
      final viewport = RenderAbstractViewport.maybeOf(root);
      if (viewport == null) return;
      // SelectableText owns the RenderEditable. Its caret geometry accounts
      // for font fallback, soft wrapping, text scaling and bidirectional text.
      RenderEditable? editable;
      void visit(RenderObject child) {
        if (child is RenderEditable) {
          editable = child;
        } else if (editable == null) {
          child.visitChildren(visit);
        }
      }

      root.visitChildren(visit);
      final render = editable;
      if (render == null || !render.hasSize) return;
      final rect = render.getLocalRectForCaret(
        TextPosition(offset: focus.start),
      );
      final offset = viewport
          .getOffsetToReveal(render, .25, rect: rect, axis: Axis.vertical)
          .offset;
      if (offset.isFinite) {
        position.jumpTo(
          offset.clamp(position.minScrollExtent, position.maxScrollExtent),
        );
      }
    });
  }

  Widget _menu(BuildContext context, EditableTextState state) {
    final annotate = widget.onAnnotate;
    final selection = state.textEditingValue.selection;
    if (annotate == null || !selection.isValid || selection.isCollapsed) {
      return AdaptiveTextSelectionToolbar.editableText(
        editableTextState: state,
      );
    }
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: state.contextMenuAnchors,
      buttonItems: [
        ...state.contextMenuButtonItems,
        ContextMenuButtonItem(
          label: 'Add note',
          onPressed: () {
            state.hideToolbar();
            annotate(TextRange(start: selection.start, end: selection.end));
          },
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final style =
        ReadingScope.maybeOf(context)?.prose ??
        Theme.of(context).textTheme.bodyLarge;
    final spans = widget.spans;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: spans == null
            ? SelectableText(
                widget.text,
                style: style,
                contextMenuBuilder: _menu,
              )
            : SelectableText.rich(
                TextSpan(children: spans),
                style: style,
                contextMenuBuilder: _menu,
              ),
      ),
    );
  }
}
