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
  // The reader can toggle its bars without rebuilding the same prose.
  // ChapterBody still listens to typography, selection and accessibility.
  ChapterBody? _content;
  ColorScheme? _colors;
  bool _photo = false;
  TextRange? _focus, _spanFocus;
  bool _failed = false;
  Stream<TextRange?>? _spoken;

  @override
  void initState() {
    super.initState();
    _changes.addListener(_refresh);
    _bindSpeech();
    _reset();
  }

  @override
  void didUpdateWidget(NotebookBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.spoken != oldWidget.spoken) _bindSpeech();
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

  void _bindSpeech() {
    // The waiting frame already shows the chapter without narration. Keep
    // this stream stable across note updates and deliver stops after speech.
    _spoken = widget.spoken?.skipWhile((range) => range == null);
  }

  void _reset() {
    _generation++;
    _marks = const [];
    _content = null;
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
          notify(context, context.l10n.noteChanged);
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
      if (!_failed && _marks.isEmpty && valid.isEmpty) return;
      setState(() {
        _marks = valid;
        _content = null;
        _failed = false;
      });
    } catch (_) {
      if (mounted && revision == _generation) setState(() => _failed = true);
    }
  }

  Future<void> _annotate(TextRange range) async {
    if (widget.text != widget.original) {
      notify(context, context.l10n.noteOriginal);
      return;
    }
    if (!validRange(widget.text, range.start, range.end) ||
        range.end - range.start > 8192) {
      notify(context, context.l10n.noteShorter);
      return;
    }
    final quote = widget.text.substring(range.start, range.end);
    if (quote.trim().isEmpty || !_within(quote, 8192)) {
      notify(context, context.l10n.notePassageLimit);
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
    stream: _spoken,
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
    final photo = ReaderPaper.hasPhoto(context);
    if (_colors != colors || _spanFocus != focus || _photo != photo) {
      _spanFocus = focus;
      _colors = colors;
      _photo = photo;
      _content = null;
    }
    final content = _content ??= ChapterBody(
      text: widget.text,
      spans: _marks.isEmpty && focus == null
          ? null
          : highlightedSpans(
              widget.text,
              _marks,
              focus,
              colors,
              overPhoto: photo,
            ),
      focus: focus,
      onAnnotate: _annotate,
      onTranslate: (passage) {
        final revision = _generation;
        unawaited(
          showPassageTranslation(
            context,
            bookId: widget.bookId,
            passage: passage,
            current: () => mounted && revision == _generation,
          ),
        );
      },
    );
    final body = widget.compose?.call(content) ?? content;
    if (!_failed) return body;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ReaderTouchSurface.action(
          child: TextButton.icon(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => _load(++_generation),
            label: Text(context.l10n.noteRetry),
          ),
        ),
        if (widget.compose == null) body else Flexible(child: body),
      ],
    );
  }
}

/// Translate text only, with no chapter index to overwrite a saved chapter.
Future<void> showPassageTranslation(
  BuildContext context, {
  required int bookId,
  required String passage,
  required bool Function() current,
}) async {
  if (passage.isEmpty || !current()) return;
  final approved = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.l10n.readerTranslatePassage),
      scrollable: true,
      content: Text(passage),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(context.l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(context.l10n.translate),
        ),
      ],
    ),
  );
  if (!context.mounted ||
      approved != true ||
      !current() ||
      ModalRoute.of(context)?.isCurrent != true) {
    return;
  }
  final result = await showChapterTranslation(
    context,
    bookId: bookId,
    title: context.l10n.readerTranslatePassage,
    text: passage,
  );
  if (!context.mounted ||
      result == null ||
      !current() ||
      ModalRoute.of(context)?.isCurrent != true) {
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.l10n.translation),
      scrollable: true,
      content: SelectableText(result),
      actions: [
        TextButton(
          onPressed: () => copyText(context, result),
          child: Text(context.l10n.copy),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(MaterialLocalizations.of(context).closeButtonLabel),
        ),
      ],
    ),
  );
}
