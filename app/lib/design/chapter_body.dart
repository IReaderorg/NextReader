import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, RenderEditable, RenderObject;
import 'package:material_ui/material_ui.dart';

import '../features/reader/domain/reader_options.dart';
import '../settings.dart';

class ReaderPaper extends StatelessWidget {
  const ReaderPaper({super.key, required this.settings, required this.child});
  final ReadingPreferences settings;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final options = settings.readerOptions;
    if (options.paper == null && options.ink == null) return child;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final paper = options.paper == null
        ? colors.surface
        : Color(options.paper!);
    final requested = options.ink == null
        ? colors.onSurface
        : Color(options.ink!);
    final light = paper.computeLuminance();
    final dark = requested.computeLuminance();
    final ratio = light > dark
        ? (light + .05) / (dark + .05)
        : (dark + .05) / (light + .05);
    final ink = ratio >= 1.5
        ? requested
        : light > .18
        ? Colors.black
        : Colors.white;
    return ColoredBox(
      color: paper,
      child: Theme(
        data: theme.copyWith(
          textTheme: theme.textTheme.apply(bodyColor: ink, displayColor: ink),
        ),
        child: DefaultTextStyle.merge(
          style: TextStyle(color: ink),
          child: child,
        ),
      ),
    );
  }
}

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
    this.focusStyle,
    this.onAnnotate,
    this.onTapOffset,
  });
  final String text;
  final List<TextSpan>? spans;
  final TextRange? focus;

  /// Used when there are no explicit annotation spans. Clip the range to the
  /// visible window before allocating marked text for very long chapters.
  final TextStyle? focusStyle;
  final ValueChanged<TextRange>? onAnnotate;
  final ValueChanged<int>? onTapOffset;

  /// A page uses chapter-relative UTF-16 offsets, including for note creation.
  /// The terminal line break belongs to this page but must not add an extra
  /// empty visual line below the bottom margin.
  ChapterBody window(TextRange range) {
    final start = range.start;
    var end = range.end;
    if (end > start && text.codeUnitAt(end - 1) == 10) {
      end--;
      if (end > start && text.codeUnitAt(end - 1) == 13) end--;
    }
    final pieces = <TextSpan>[];
    var offset = 0;
    if (spans != null) {
      for (final span in spans!) {
        final value = span.text ?? '';
        final limit = offset + value.length;
        if (offset < end && limit > start) {
          pieces.add(
            TextSpan(
              style: span.style,
              text: value.substring(
                (start - offset).clamp(0, value.length),
                (end - offset).clamp(0, value.length),
              ),
            ),
          );
        }
        offset = limit;
        if (offset >= end) break;
      }
    }
    final target = focus;
    final annotate = onAnnotate;
    final tap = onTapOffset;
    return ChapterBody(
      text: text.substring(start, end),
      spans: spans == null ? null : pieces,
      focusStyle: focusStyle,
      focus: target != null && target.start < end && target.end > start
          ? TextRange(
              start: target.start.clamp(start, end) - start,
              end: target.end.clamp(start, end) - start,
            )
          : null,
      onTapOffset: tap == null ? null : (offset) => tap(offset + start),
      onAnnotate: annotate == null
          ? null
          : (selection) {
              if (selection.isValid &&
                  selection.isNormalized &&
                  selection.end <= end - start) {
                annotate(
                  TextRange(
                    start: selection.start + start,
                    end: selection.end + start,
                  ),
                );
              }
            },
    );
  }

  List<TextSpan>? get _visibleMarks {
    final target = focus;
    if (spans != null ||
        focusStyle == null ||
        target == null ||
        !target.isValid ||
        !target.isNormalized ||
        target.isCollapsed ||
        target.end > text.length) {
      return spans;
    }
    return [
      if (target.start > 0) TextSpan(text: text.substring(0, target.start)),
      TextSpan(text: target.textInside(text), style: focusStyle),
      if (target.end < text.length) TextSpan(text: text.substring(target.end)),
    ];
  }

  static double spacingOf(BuildContext context) =>
      ReadingScope.maybeOf(context)?.paragraphSpace ?? 0;

  /// Space existing paragraphs without inserting selectable padding characters.
  /// Pagination and the editable renderer must shape identical spans.
  static List<TextSpan>? layoutSpans(
    String text,
    TextStyle style,
    TextScaler scaler,
    double spacing, {
    List<TextSpan>? marks,
  }) {
    if (spacing <= 0 || !text.contains('\n')) return marks;
    final height =
        (style.height ?? 1) + spacing / scaler.scale(style.fontSize ?? 14);
    final pieces = <TextSpan>[];
    var offset = 0;
    for (final span in marks ?? [TextSpan(text: text)]) {
      final value = span.text ?? '';
      var from = 0;
      while (from < value.length) {
        final at = offset + from;
        if (at > 0 &&
            text.codeUnitAt(at - 1) == 10 &&
            text.codeUnitAt(at) != 10 &&
            text.codeUnitAt(at) != 13) {
          // A newline itself has no font metrics. Use the first complete
          // grapheme on the next line to reserve its extra leading.
          final grapheme = CharacterRange.at(value, from, from + 1);
          final end = value.length - grapheme.stringAfterLength;
          pieces.add(
            TextSpan(
              text: value.substring(from, end),
              style: (span.style ?? const TextStyle()).copyWith(height: height),
            ),
          );
          from = end;
        }
        final newline = value.indexOf('\n', from);
        final end = newline < 0 ? value.length : newline + 1;
        if (end > from) {
          pieces.add(
            TextSpan(text: value.substring(from, end), style: span.style),
          );
        }
        from = end;
        if (pieces.length > 16384) return marks;
      }
      offset += value.length;
    }
    return pieces;
  }

  static TextStyle styleOf(BuildContext context) {
    final style =
        ReadingScope.maybeOf(context)?.prose ??
        Theme.of(context).textTheme.bodyLarge;
    return DefaultTextStyle.of(context).style.merge(style);
  }

  static TextAlign alignmentOf(BuildContext context) =>
      switch (ReadingScope.maybeOf(context)?.readerOptions.alignment) {
        ProseAlignment.left => TextAlign.left,
        ProseAlignment.center => TextAlign.center,
        ProseAlignment.right => TextAlign.right,
        ProseAlignment.justify => TextAlign.justify,
        null => TextAlign.start,
      };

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

  Offset? _down;
  RenderEditable? _editable(RenderObject root) {
    RenderEditable? editable;
    void visit(RenderObject child) {
      if (child is RenderEditable) {
        editable = child;
      } else if (editable == null) {
        child.visitChildren(visit);
      }
    }

    root.visitChildren(visit);

    return editable;
  }

  void _tap() {
    final point = _down;
    _down = null;
    final root = context.findRenderObject();
    if (root == null || point == null) return;
    final field = _editable(root);
    if (field == null || !field.hasSize) return;
    final offset = field.getPositionForPoint(point).offset;
    widget.onTapOffset?.call(offset.clamp(0, widget.text.length));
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
      final render = _editable(root);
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
    final style = ChapterBody.styleOf(context);
    final alignment = ChapterBody.alignmentOf(context);
    final spans = ChapterBody.layoutSpans(
      widget.text,
      style,
      MediaQuery.textScalerOf(context),
      ChapterBody.spacingOf(context),
      marks: widget._visibleMarks,
    );
    final child = Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: spans == null
            ? SelectableText(
                widget.text,
                style: style,
                textAlign: alignment,
                onTap: widget.onTapOffset == null ? null : _tap,
                contextMenuBuilder: _menu,
              )
            : SelectableText.rich(
                TextSpan(children: spans),
                style: style,
                textAlign: alignment,
                onTap: widget.onTapOffset == null ? null : _tap,
                contextMenuBuilder: _menu,
              ),
      ),
    );
    return widget.onTapOffset == null
        ? child
        : Listener(
            onPointerDown: (event) => _down = event.position,
            child: child,
          );
  }
}
