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
  final _active = GlobalKey();
  late TextWindows _windows = TextWindows(widget.content.text);
  late int _target = _windows.indexOf(widget.cursor);
  int _revision = 0;
  Widget? _visible;
  final _plain = <int, ChapterBody>{};

  @override
  void didUpdateWidget(ListeningViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    final chapter = widget.content.text != oldWidget.content.text;
    if (chapter) _windows = TextWindows(widget.content.text);
    if (chapter || widget.content.onTapOffset != oldWidget.content.onTapOffset) {
      _plain.clear();
    }
    final next = _windows.indexOf(widget.cursor);
    final lostTarget =
        (!oldWidget.content.followFocus ||
            widget.content.focus != oldWidget.content.focus) &&
        _active.currentContext == null;
    if (chapter ||
        (widget.content.followFocus && (next != _target || lostTarget))) {
      _target = next;
      _revision++;
      _visible = null;
    }
    if (widget.content != oldWidget.content ||
        widget.padding != oldWidget.padding) {
      _visible = null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = null;
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final content = _visible ??= _buildContent(context);
    final options = ReadingScope.maybeOf(context)?.readerOptions;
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
        final window = _window(content, index, bounds, current);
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
          child: window,
        );
      },
    );
  }

  ChapterBody _window(
    ChapterBody content,
    int index,
    TextRange range,
    bool current,
  ) {
    final focus = content.focus;
    final marked = focus != null &&
        focus.start < range.end &&
        focus.end > range.start;
    if (!marked && content.spans == null &&
        content.onAnnotate == null && content.onTranslate == null) {
      // Reusing a neighboring, unmarked window also preserves its selection
      // while word callbacks change the active passage.
      final cached = _plain[index];
      if (cached != null) return cached;
      if (_plain.length >= 4) _plain.remove(_plain.keys.first);
      return _plain[index] = ChapterBody(
        text: content.text,
        onTapOffset: content.onTapOffset,
      ).window(range);
    }
    if (current || !content.followFocus) return content.window(range);
    // A clip may span a block boundary. Paint both sides but only let the
    // block that owns the actual cursor move the viewport.
    return ChapterBody(
      text: content.text,
      spans: content.spans,
      focus: focus,
      focusStyle: content.focusStyle,
      followFocus: false,
      onTapOffset: content.onTapOffset,
      onAnnotate: content.onAnnotate,
      onTranslate: content.onTranslate,
    ).window(range);
  }
}
