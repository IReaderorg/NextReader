import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart';
import '../../../design/chapter_list.dart';
import '../../reader/presentation/reader_scrollbar.dart';
import 'text_windows.dart';

/// Show only blocks close to the current passage. A remote seek establishes
/// the center sliver immediately, instead of laying out all prior text.
class ListeningViewport extends StatefulWidget {
  const ListeningViewport({
    super.key,
    required this.content,
    required this.cursor,
    required this.padding,
  });
  final ChapterBody content;
  final int cursor;
  final EdgeInsets padding;

  @override
  State<ListeningViewport> createState() => _ListeningViewportState();
}

class _ListeningViewportState extends State<ListeningViewport> {
  final _scroll = ScrollController(keepScrollOffset: false);
  var _active = GlobalKey();
  late TextWindows _windows = TextWindows(widget.content.text);
  late int _target = _focusWindow;
  int _revision = 0;
  Record? _layout;
  Widget? _visible;
  late final _content = ValueNotifier<ChapterBody>(widget.content);

  int get _focusWindow {
    final focus = widget.content.focus;
    // A native cursor can still be in trimmed space across a window cut.
    // Only the window containing spoken text has a caret to reveal.
    final cursor = focus != null && focus.start < focus.end
        ? widget.cursor.clamp(focus.start, focus.end - 1)
        : widget.cursor;
    return _windows.indexOf(cursor);
  }

  @override
  void didUpdateWidget(ListeningViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    final chapter = widget.content.text != oldWidget.content.text;
    if (chapter) _windows = TextWindows(widget.content.text);
    final next = _focusWindow;
    final lostTarget = _windows.count > 1 &&
        (!oldWidget.content.followFocus ||
            widget.content.focus != oldWidget.content.focus) &&
        _active.currentContext == null;
    if (chapter || (widget.content.followFocus && widget.content.focus != null &&
        (next != _target || lostTarget))) {
      _anchor(next);
    }
    if ((_windows.count <= 1 && widget.content != oldWidget.content) ||
        widget.content.onTapOffset != oldWidget.content.onTapOffset ||
        widget.padding != oldWidget.padding) {
      _visible = null;
    }
    // Keep the slivers and scroll position stable for a new highlight in
    // the same block, including while browsing away from the playhead.
    _content.value = widget.content;
  }

  void _anchor(int index) {
    _target = index;
    _active = GlobalKey();
    _revision++;
    _visible = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = null;
  }

  @override
  void dispose() {
    _content.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: _viewport,
  );

  Widget _viewport(BuildContext context, BoxConstraints box) {
    final options = ReadingScope.maybeOf(context)?.readerOptions;
    final layout = (
      box.maxWidth,
      widget.padding,
      MediaQuery.textScalerOf(context),
      ChapterBody.styleOf(context),
      ChapterBody.spacingOf(context),
      ChapterBody.alignmentOf(context),
      ChapterBody.bionicOf(context),
      options?.paragraphIndent,
    );
    if (_layout != null && _layout != layout) {
      // Old scroll pixels can point to a different passage after rotation
      // or font changes. Only re-anchor when speech owns the viewport.
      if (widget.content.followFocus && widget.content.focus != null) {
        _anchor(_focusWindow);
      } else {
        _visible = null;
      }
    }
    _layout = layout;
    final content = _visible ??= _buildContent(context);
    if (options == null) return content;
    return ReaderScrollbar(
      controller: _scroll,
      options: options,
      child: content,
    );
  }

  Widget _buildContent(BuildContext context) {
    if (_windows.count <= 1) {
      return SingleChildScrollView(
        key: ValueKey(_revision),
        controller: _scroll,
        padding: widget.padding,
        child: widget.content,
      );
    }
    // Reuse the actual rendered subtree for every word within this block.
    final space = ChapterBody.spacingOf(context);
    return ChapterList(
      key: ValueKey(_revision),
      controller: _scroll,
      anchor: _target == 0 ? null : _target,
      anchorPosition: .25,
      count: _windows.count,
      padding: EdgeInsets.only(
        left: widget.padding.left,
        right: widget.padding.right,
      ),
      row: (context, index) {
        final range = _windows.range(index);
        final current = index == _target;
        final content = widget.content;
        final bounds = TextRange(start: range.start, end: range.end);
        // A lazy row owns at most one plain window. Releasing the row also
        // releases its selection callbacks and clipped text.
        late final plain = ChapterBody(
          text: content.text,
          onTapOffset: content.onTapOffset,
        ).window(bounds);
        return Padding(
          key: current ? _active : null,
          padding: EdgeInsets.only(
            top: index == 0 ? widget.padding.top : 0,
            bottom: index == _windows.count - 1
                ? widget.padding.bottom
                : content.text.codeUnitAt(range.end - 1) == 10
                ? space
                : 0,
          ),
          child: ValueListenableBuilder<ChapterBody>(
            valueListenable: _content,
            builder: (_, body, _) {
              final focus = body.focus;
              final marked = focus != null &&
                  focus.start < bounds.end && focus.end > bounds.start;
              if (!marked && body.spans == null &&
                  body.onAnnotate == null && body.onTranslate == null) {
                return plain;
              }
              return _window(body, bounds, current);
            },
          ),
        );
      },
    );
  }

  ChapterBody _window(
    ChapterBody content,
    TextRange range,
    bool current,
  ) {
    if (current || !content.followFocus) return content.window(range);
    // A clip may span a block boundary. Paint both sides but only let the
    // block that owns the actual cursor move the viewport.
    return ChapterBody(
      text: content.text,
      spans: content.spans,
      focus: content.focus,
      focusStyle: content.focusStyle,
      followFocus: false,
      onTapOffset: content.onTapOffset,
      onAnnotate: content.onAnnotate,
      onTranslate: content.onTranslate,
    ).window(range);
  }
}
