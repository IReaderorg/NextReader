part of 'notebook.dart';

class NotebookBody extends StatefulWidget {
  const NotebookBody({
    super.key,
    required this.notebook,
    required this.bookId,
    required this.index,
    required this.text,
    required this.original,
    this.mixedEdition = false,
    this.allowPreparedHighlights = false,
    this.highlightOffsets,
    this.target,
    this.findMatch,
    this.findInset = 0,
    this.readFromHere,
    this.spoken,
    this.onQuote,
    this.onListen,
    this.onFind,
    this.onGlossary,
    this.onTextTool,
    this.compose,
  });
  final Notebook notebook;
  final int bookId;
  final int index;
  final String text;
  final String original;
  final bool mixedEdition;
  final bool allowPreparedHighlights;
  final PreparedOffsets? highlightOffsets;
  final NotebookTarget? target;

  /// Temporary UTF-16 match in the displayed edition, never an annotation.
  final TextRange? findMatch;
  final double findInset;

  /// Explicit return from listening, in UTF-16 offsets of [text].
  /// The reader clears this when live speech or notebook navigation resumes.
  final TextRange? readFromHere;
  final Stream<TextRange?>? spoken;
  final ValueChanged<String>? onQuote;
  final ValueChanged<TextRange>? onListen;
  final ValueChanged<TextRange>? onFind;
  final ValueChanged<String>? onGlossary;
  final ValueChanged<String>? onTextTool;
  final Widget Function(ChapterBody content)? compose;

  @override
  State<NotebookBody> createState() => _NotebookBodyState();
}

class _NotebookBodyState extends State<NotebookBody> {
  int _generation = 0;
  int _chapter = 0;
  ChapterHighlights _marks = ChapterHighlights();
  bool _loading = false;
  bool _editing = false;
  TextRange? _spokenRange, _validSpeech;
  TextRange? _returnRange;
  TextRange? _match;
  ({Record geometry, TextStyle style})? _revealLayout;
  Timer? _resize;
  bool _rearming = false;
  bool _followFocus = true;
  // The reader can toggle its bars without rebuilding the same prose.
  // ChapterBody still listens to typography, selection and accessibility.
  ChapterBody? _content;
  (Object?, int?)? _selectionSession;
  ColorScheme? _colors;
  bool _photo = false;
  TextRange? _focus, _spanFocus;
  bool _failed = false;
  Stream<TextRange?>? _spoken;

  bool get _original =>
      !widget.mixedEdition &&
      !widget.allowPreparedHighlights &&
      widget.text == widget.original;

  bool get _canLoadHighlights =>
      _original ||
      (!widget.mixedEdition &&
          widget.allowPreparedHighlights &&
          widget.text != widget.original &&
          widget.notebook is ChapterHighlightReader &&
          widget.highlightOffsets?.isNotEmpty == true);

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
    final editionChanged = widget.mixedEdition != oldWidget.mixedEdition;
    if (editionChanged || widget.spoken != oldWidget.spoken) _bindSpeech();
    if (widget.notebook != oldWidget.notebook ||
        editionChanged ||
        widget.allowPreparedHighlights != oldWidget.allowPreparedHighlights ||
        (widget.allowPreparedHighlights &&
            !identical(widget.highlightOffsets, oldWidget.highlightOffsets)) ||
        widget.bookId != oldWidget.bookId ||
        widget.index != oldWidget.index ||
        widget.text != oldWidget.text ||
        widget.original != oldWidget.original) {
      _reset();
    } else {
      if (widget.target != oldWidget.target) _target();
      if (widget.readFromHere != oldWidget.readFromHere) _updateReturn();
      if (widget.findMatch != oldWidget.findMatch) _updateMatch();
    }
  }

  @override
  void dispose() {
    _resize?.cancel();
    _changes.removeListener(_refresh);
    super.dispose();
  }

  void _bindSpeech() {
    // The waiting frame already shows the chapter without narration. Keep
    // this stream stable across note updates and deliver stops after speech.
    _spoken = widget.mixedEdition
        ? null
        : widget.spoken?.skipWhile((range) => range == null).distinct();
  }

  void _reset() {
    _generation++;
    _chapter++;
    _marks = ChapterHighlights();
    _content = null;
    _spokenRange = _validSpeech = null;
    _followFocus = true;
    _returnRange = null;
    _match = null;
    _resetReveal();
    _failed = false;
    _target();
    _updateReturn();
    _updateMatch();
    if (_canLoadHighlights) unawaited(_load());
  }

  void _updateMatch() {
    final range = widget.findMatch;
    final next =
        range != null && validRange(widget.text, range.start, range.end)
        ? range
        : null;
    if (_match == next) return;
    _resetReveal();
    _match = next;
    // Keep an underlying note or narration highlighted when search closes.
    // Only a new destination should move the reader again.
    _followFocus = next != null;
    if (next != null &&
        _content?.focus == next &&
        _content?.followFocus == true) {
      // A new search can land on the same range as a previously followed
      // note after the reader has manually moved elsewhere.
      _rearm(() => _match == next);
    }
    _content = null;
  }

  void _rearm(bool Function() current) {
    _rearming = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_rearming) return;
      setState(() {
        _rearming = false;
        if (!current() || ModalRoute.isCurrentOf(context) == false) {
          _followFocus = false;
        }
      });
    });
  }

  void _resetReveal() {
    _resize?.cancel();
    _resize = null;
    _rearming = false;
    _revealLayout = null;
  }

  void _trackLayout(
    BuildContext context,
    TextRange? focus,
    bool Function() current,
  ) {
    if (focus == null || !_followFocus || (_match == null && focus != _focus)) {
      _resetReveal();
      return;
    }
    final settings = ReadingScope.maybeOf(context);
    final options = settings?.readerOptions;
    if (options?.mode == ReadingMode.paged) {
      _resize?.cancel();
      _revealLayout = null;
      return;
    }
    final style = ChapterBody.styleOf(context);
    final geometry = (
      MediaQuery.sizeOf(context),
      MediaQuery.textScalerOf(context),
      widget.findInset,
      ChapterBody.spacingOf(context),
      ChapterBody.alignmentOf(context),
      options?.paragraphIndent,
      options?.bionic,
      options?.rightMargin,
      settings?.sideMargin,
      settings?.verticalMargin,
    );
    // A color transition must not pull a manually scrolled reader back
    // to the previous search or notebook hit.
    final previous = _revealLayout;
    if (previous != null &&
        previous.geometry == geometry &&
        previous.style.compareTo(style) != RenderComparison.layout) {
      return;
    }
    _revealLayout = (geometry: geometry, style: style);
    if (previous == null) return;
    // Re-arm the shared caret reveal once after an IME or resize settles.
    // Keep the editable mounted so selection and note spans stay intact.
    _resize?.cancel();
    _resize = Timer(const Duration(milliseconds: 100), () {
      if (!current() ||
          _spanFocus != focus ||
          ModalRoute.isCurrentOf(context) == false) {
        return;
      }
      final scroll = Scrollable.maybeOf(context, axis: Axis.vertical);
      if (scroll?.position.isScrollingNotifier.value == true) return;
      setState(() => _rearm(current));
    });
  }

  void _updateReturn() {
    final previous = _returnRange;
    final range = widget.mixedEdition ? null : widget.readFromHere;
    _returnRange =
        range != null && validRange(widget.text, range.start, range.end)
        ? range
        : null;
    if (previous == _returnRange) return;
    // Releasing the explicit caret may uncover an older, broader speech
    // highlight. Display that mark without jumping back to its start.
    if (_match == null) _followFocus = _returnRange != null;
    _content = null;
  }

  void _target() {
    if (_match == null) _followFocus = true;
    final target = widget.target;
    _focus = null;
    if (target == null || target.isBookmark || !_original) {
      return;
    }
    _focus = target.resolve(
      widget.text,
      bookId: widget.bookId,
      index: widget.index,
    );
    if (_focus == null) {
      final current = _chapter;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            current == _chapter &&
            widget.target == target &&
            ModalRoute.isCurrentOf(context) == true) {
          notify(context, context.l10n.noteChanged);
        }
      });
    }
  }

  void _refresh() {
    final event = _changes.value;
    if (event.bookId == widget.bookId &&
        event.index == widget.index &&
        _canLoadHighlights) {
      _generation++;
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    if (_loading || !_canLoadHighlights) return;
    _loading = true;
    final revision = _generation;
    final offsets = _original ? null : widget.highlightOffsets;
    bool current() => mounted && revision == _generation;
    try {
      final marks = ChapterHighlights();
      var offset = 0;
      while (offset < 1000) {
        final notebook = widget.notebook;
        final int count;
        final void Function(int) add;
        if (notebook is ChapterHighlightReader) {
          final page = await (notebook as ChapterHighlightReader)
              .chapterHighlights(
                widget.bookId,
                widget.index,
                offset: offset,
                limit: 250,
              );
          count = page.length;
          add = (start) => marks.addAnchors(
            widget.text,
            page.skip(start).take(32),
            original: offsets == null ? null : widget.original,
            highlightOffsets: offsets,
          );
        } else {
          final page = await notebook.notes(
            widget.bookId,
            index: widget.index,
            offset: offset,
            limit: 250,
          );
          count = page.length;
          add = (start) => marks.add(
            validHighlights(
              widget.text,
              page.skip(start).take(32),
              bookId: widget.bookId,
              index: widget.index,
            ),
          );
        }
        if (!current()) return;
        if (count > 250) throw StateError('notebook.limit');
        // Validate each quote against the displayed edition in short slices.
        final budget = Stopwatch()..start();
        for (var start = 0; start < count; start += 32) {
          add(start);
          if (budget.elapsedMilliseconds >= 4) {
            await WidgetsBinding.instance.endOfFrame;
            if (!current()) return;
            budget.reset();
          }
        }
        offset += count;
        if (count < 250) break;
      }
      if (!current()) return;
      if (!_failed && _marks.isEmpty && marks.isEmpty) return;
      setState(() {
        _marks = marks;
        _content = null;
        _failed = false;
      });
    } catch (_) {
      if (current()) setState(() => _failed = true);
    } finally {
      _loading = false;
      if (mounted && revision != _generation && _canLoadHighlights) {
        unawaited(_load());
      }
    }
  }

  Future<void> _annotate(TextRange range, bool Function() current) async {
    if (_editing ||
        !current() ||
        widget.mixedEdition ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final original = _original;
    final listen = widget.onListen;
    final onQuote = widget.onQuote;
    final find = widget.onFind;
    final glossary = original ? widget.onGlossary : null;
    final tool = widget.onTextTool;
    if (!original &&
        onQuote == null &&
        listen == null &&
        find == null &&
        tool == null) {
      notify(context, context.l10n.noteOriginal);
      return;
    }
    if (range.end - range.start > 8192 ||
        !validRange(widget.text, range.start, range.end)) {
      notify(context, context.l10n.noteShorter);
      return;
    }
    final quote = widget.text.substring(range.start, range.end);
    if (quote.trim().isEmpty || !_within(quote, 8192)) {
      notify(context, context.l10n.notePassageLimit);
      return;
    }
    final actions = [
      if (onQuote != null) _EditorResult.quote,
      if (listen != null) _EditorResult.listen,
      if (find != null) _EditorResult.find,
      if (glossary != null &&
          quote.length <= 256 &&
          !quote.contains(RegExp(r'[\r\n\v\f\u0085\u2028\u2029]')))
        _EditorResult.glossary,
      if (tool != null) _EditorResult.textTool,
    ];
    final route = ModalRoute.of(context);
    final notebook = widget.notebook;
    final bookId = widget.bookId;
    final security = SecurityScope.maybeOf(context);
    final adultLocked = security?.session.adultLocked;
    final settings = ReadingScope.maybeOf(context);
    final private = settings?.incognito;
    bool ownsSelection() =>
        mounted &&
        current() &&
        identical(notebook, widget.notebook) &&
        !widget.mixedEdition &&
        _original == original &&
        identical(security, SecurityScope.maybeOf(context)) &&
        security?.session.adultLocked == adultLocked &&
        identical(settings, ReadingScope.maybeOf(context)) &&
        settings?.incognito == private;

    _editing = true;
    try {
      final _EditorResult? result;
      if (original) {
        result = await _edit(
          context,
          notebook,
          bookId: bookId,
          index: widget.index,
          start: range.start,
          end: range.end,
          quote: quote,
          sameBook: () =>
              mounted &&
              identical(widget.notebook, notebook) &&
              widget.bookId == bookId,
          current: ownsSelection,
          actions: actions,
        );
      } else {
        // Prepared passages have display offsets only. Never offer writes
        // to the original notebook or glossary for those ranges.
        result = await showDialog<_EditorResult>(
          context: context,
          builder: (dialog) {
            final s = dialog.l10n;
            return AlertDialog(
              scrollable: true,
              title: Text(s.readingFlowSelectionActions),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(s.noteOriginal),
                  const SizedBox(height: Space.sm),
                  for (final action in actions)
                    TextButton(
                      onPressed: () => Navigator.pop(dialog, action),
                      child: Text(action.label(s, original: false)),
                    ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: Text(s.cancel),
                ),
              ],
            );
          },
        );
      }
      if (result == null || !actions.contains(result)) return;
      if (result == _EditorResult.glossary ||
          result == _EditorResult.textTool) {
        // Let the reader restore its visible state before opening another route.
        await WidgetsBinding.instance.endOfFrame;
      }
      if (!mounted ||
          !ownsSelection() ||
          route?.isCurrent != true ||
          !identical(route, ModalRoute.of(context)) ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
          !validRange(widget.text, range.start, range.end) ||
          !widget.text.startsWith(quote, range.start)) {
        return;
      }
      // Use the callbacks captured with this passage, never a new edition's
      // destinations. The parent can withdraw a capability while editing.
      switch (result) {
        case _EditorResult.quote:
          if (widget.onQuote != null) onQuote?.call(quote);
        case _EditorResult.listen:
          if (widget.onListen != null) listen?.call(range);
        case _EditorResult.find:
          if (widget.onFind != null) find?.call(range);
        case _EditorResult.glossary:
          if (widget.onGlossary != null) glossary?.call(quote);
        case _EditorResult.textTool:
          if (widget.onTextTool != null) tool?.call(quote);
        case _EditorResult.saved:
          return;
      }
    } finally {
      _editing = false;
    }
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
      if (range != _spokenRange) {
        _spokenRange = range;
        _validSpeech =
            range != null && validRange(widget.text, range.start, range.end)
            ? range
            : null;
        if (_match == null && _returnRange == null) {
          // A stopped narration returns to the notebook passage it covered.
          _followFocus =
              _validSpeech != null ||
              (_followFocus && range == null && _focus != null);
        }
      }
      return _body(context, _match ?? _returnRange ?? _validSpeech ?? _focus);
    },
  );

  Widget _body(BuildContext context, TextRange? focus) {
    final colors = Theme.of(context).colorScheme;
    final photo = ReaderPaper.hasPhoto(context);
    final security = SecurityScope.maybeOf(context);
    final session = (security, security?.coverSession);
    if (_colors != colors ||
        _spanFocus != focus ||
        _photo != photo ||
        _selectionSession != session) {
      _selectionSession = session;
      _spanFocus = focus;
      _colors = colors;
      _photo = photo;
      _content = null;
    }
    final chapter = _chapter;
    bool current() =>
        mounted &&
        chapter == _chapter &&
        _selectionSession == session &&
        security?.sealed != true &&
        security?.coverSession == session.$2;
    _trackLayout(context, focus, current);
    final follow = !_rearming && _followFocus;
    if (_content?.followFocus != follow) _content = null;
    final content = _content ??= ChapterBody(
      text: widget.text,
      spans: _marks.isEmpty
          ? null
          : _marks.spans(widget.text, focus, colors, overPhoto: photo),
      focus: focus,
      followFocus: follow,
      focusStyle: focus == null ? null : ChapterHighlights.focusStyle(colors),
      onAnnotate: widget.mixedEdition
          ? null
          : (range) {
              if (current()) unawaited(_annotate(range, current));
            },
      onTranslate: widget.mixedEdition
          ? null
          : (passage) {
              if (!current()) return;
              unawaited(
                showPassageTranslation(
                  context,
                  bookId: widget.bookId,
                  passage: passage,
                  current: current,
                ),
              );
            },
    );
    // Let ChapterBody build its own menu so windowed pages and indented
    // paragraphs keep their original selection offsets for every action.
    void showSelectionMenu() {
      if (!current() || _editing || ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      final focused = FocusManager.instance.primaryFocus?.context;
      if (focused == null ||
          focused.findAncestorStateOfType<_NotebookBodyState>() != this) {
        return;
      }
      final editor = focused.findAncestorStateOfType<EditableTextState>();
      if (editor == null) return;
      final selection = editor.textEditingValue.selection;
      if (selection.isValid && !selection.isCollapsed) editor.showToolbar();
    }

    final body = CallbackShortcuts(
      key: ValueKey(widget.mixedEdition),
      bindings: {
        const SingleActivator(LogicalKeyboardKey.contextMenu):
            showSelectionMenu,
        const SingleActivator(LogicalKeyboardKey.f10, shift: true):
            showSelectionMenu,
      },
      child: widget.compose?.call(content) ?? content,
    );
    if (!_failed) return body;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ReaderTouchSurface.action(
          child: TextButton.icon(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading ? null : _load,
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
  if (!context.mounted ||
      passage.isEmpty ||
      !current() ||
      ModalRoute.isCurrentOf(context) != true) {
    return;
  }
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
