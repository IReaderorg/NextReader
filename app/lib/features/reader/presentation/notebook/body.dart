part of 'notebook.dart';

class NotebookBody extends StatefulWidget {
  const NotebookBody({
    super.key,
    required this.notebook,
    required this.bookId,
    required this.index,
    required this.text,
    required this.original,
    this.target,
    this.spoken,
    this.compose,
  });
  final Notebook notebook;
  final int bookId;
  final int index;
  final String text;
  final String original;
  final NotebookTarget? target;
  final Stream<TextRange?>? spoken;
  final Widget Function(ChapterBody content)? compose;

  @override
  State<NotebookBody> createState() => _NotebookBodyState();
}

class _NotebookBodyState extends State<NotebookBody> {
  int _generation = 0;
  List<Note> _marks = const [];
  List<TextSpan>? _spans;
  ColorScheme? _colors;
  TextRange? _focus, _spanFocus;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _changes.addListener(_refresh);
    _reset();
  }

  @override
  void didUpdateWidget(NotebookBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.notebook != oldWidget.notebook ||
        widget.bookId != oldWidget.bookId ||
        widget.index != oldWidget.index ||
        widget.text != oldWidget.text ||
        widget.original != oldWidget.original ||
        widget.target != oldWidget.target) {
      _reset();
    }
  }

  @override
  void dispose() {
    _changes.removeListener(_refresh);
    super.dispose();
  }

  void _reset() {
    _generation++;
    _marks = const [];
    _spans = null;
    _focus = null;
    _failed = false;
    if (widget.text != widget.original) return;
    _focus = widget.target?.resolve(
      widget.text,
      bookId: widget.bookId,
      index: widget.index,
    );
    if (widget.target != null && _focus == null) {
      final current = _generation;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && current == _generation) {
          notify(
            context,
            'This passage changed. Search again in the original chapter.',
          );
        }
      });
    }
    unawaited(_load(_generation));
  }

  void _refresh() {
    final event = _changes.value;
    if (event.bookId == widget.bookId &&
        event.index == widget.index &&
        widget.text == widget.original) {
      unawaited(_load(++_generation));
    }
  }

  Future<void> _load(int revision) async {
    try {
      final notes = <Note>[];
      while (notes.length < 1000) {
        final page = await widget.notebook.notes(
          widget.bookId,
          index: widget.index,
          offset: notes.length,
          limit: 250,
        );
        if (!mounted || revision != _generation) return;
        notes.addAll(page);
        if (page.length < 250) break;
      }
      final valid = validHighlights(
        widget.text,
        notes,
        bookId: widget.bookId,
        index: widget.index,
      );
      if (!mounted || revision != _generation) return;
      setState(() {
        _marks = valid;
        _spans = null;
        _failed = false;
      });
    } catch (_) {
      if (mounted && revision == _generation) setState(() => _failed = true);
    }
  }

  Future<void> _annotate(TextRange range) async {
    if (widget.text != widget.original) {
      notify(
        context,
        'Choose “${context.l10n.showOriginal}” from the reader menu to highlight this chapter.',
      );
      return;
    }
    if (!validRange(widget.text, range.start, range.end) ||
        range.end - range.start > 8192) {
      notify(context, 'Select a shorter passage to highlight.');
      return;
    }
    final quote = widget.text.substring(range.start, range.end);
    if (quote.trim().isEmpty || !_within(quote, 8192)) {
      notify(context, 'Select a passage of up to 8 KiB.');
      return;
    }
    await _edit(
      context,
      widget.notebook,
      bookId: widget.bookId,
      index: widget.index,
      start: range.start,
      end: range.end,
      quote: quote,
    );
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<TextRange?>(
    stream: widget.spoken,
    builder: (context, snapshot) {
      // A new stream can retain the last snapshot until its first event.
      // Never reuse a spoken range across chapters, translations or stops.
      final range = snapshot.connectionState == ConnectionState.active
          ? snapshot.data
          : null;
      final focus =
          range != null && validRange(widget.text, range.start, range.end)
          ? range
          : _focus;
      return _body(context, focus);
    },
  );

  Widget _body(BuildContext context, TextRange? focus) {
    final colors = Theme.of(context).colorScheme;
    if (_colors != colors || _spanFocus != focus) {
      _spanFocus = focus;
      _colors = colors;
      _spans = null;
    }
    if (_marks.isNotEmpty || focus != null) {
      _spans ??= highlightedSpans(widget.text, _marks, focus, colors);
    }
    final content = ChapterBody(
      text: widget.text,
      spans: _spans,
      focus: focus,
      onAnnotate: _annotate,
    );
    final body = widget.compose?.call(content) ?? content;
    if (!_failed) return body;
    return Column(
      children: [
        TextButton.icon(
          icon: const Icon(Icons.refresh_rounded),
          onPressed: () => _load(++_generation),
          label: const Text('Retry loading highlights'),
        ),
        if (widget.compose == null) body else Expanded(child: body),
      ],
    );
  }
}
