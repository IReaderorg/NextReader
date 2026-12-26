part of 'notebook.dart';

enum _EditorResult {
  saved, quote, listen, find, glossary, textTool;

  String label(AppStrings s, {bool original = true}) => switch (this) {
    _EditorResult.saved => s.save,
    _EditorResult.quote => original ? s.readerSaveQuote : s.quoteCreate,
    _EditorResult.listen => s.readingFlowListenFromHere,
    _EditorResult.find => s.readerSearchChapter,
    _EditorResult.glossary => s.readingFlowAddToGlossary,
    _EditorResult.textTool => s.readingFlowUseTextTool,
  };
}

Future<_EditorResult?> _edit(
  BuildContext context,
  Notebook notebook, {
  required int bookId,
  required int index,
  required int start,
  required int end,
  required String quote,
  Note? prior,
  bool Function()? current,
  List<_EditorResult> actions = const [],
}) async {
  if (!context.mounted || ModalRoute.isCurrentOf(context) == false) return null;
  final owner = ModalRoute.of(context);
  final security = SecurityScope.maybeOf(context);
  final session = security?.coverSession;
  bool active() =>
      context.mounted &&
      owner?.isActive != false &&
      identical(security, SecurityScope.maybeOf(context)) &&
      security?.sealed != true &&
      security?.coverSession == session &&
      current?.call() != false;
  if (!active()) return null;
  final result = await sheet<_EditorResult>(
    context,
    _NoteEditor(
      notebook: notebook,
      bookId: bookId,
      index: index,
      start: start,
      end: end,
      quote: quote,
      prior: prior,
      current: active,
      actions: prior == null ? actions : const [],
    ),
    enableDrag: false,
  );
  if (result == null || result == _EditorResult.saved) return result;
  return prior == null && active() && owner?.isCurrent == true ? result : null;
}

class _NoteEditor extends StatefulWidget {
  const _NoteEditor({
    required this.notebook,
    required this.bookId,
    required this.index,
    required this.start,
    required this.end,
    required this.quote,
    required this.current,
    required this.actions,
    this.prior,
  });
  final Notebook notebook;
  final int bookId;
  final int index;
  final int start;
  final int end;
  final String quote;
  final bool Function() current;
  final List<_EditorResult> actions;
  final Note? prior;
  @override
  State<_NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends State<_NoteEditor> {
  late Note? _prior = widget.prior;
  late final _note = TextEditingController(text: widget.prior?.note);
  late int _color = widget.prior?.color ?? 0;
  _NoteIssue? _error;
  bool _busy = false;
  bool _confirming = false;
  bool _edited = false;
  bool _expanded = false;
  bool _stale = false;

  bool get _dirty => _edited || _color != (_prior?.color ?? 0);
  bool get _ready => !_busy && !_confirming && ModalRoute.isCurrentOf(context) == true;

  @override
  void initState() {
    super.initState();
    _changes.addListener(_changedElsewhere);
  }

  void _changedElsewhere() {
    final change = _changes.value;
    if (_prior?.id != change.noteId || change.bookId != widget.bookId ||
        change.index != widget.index || _stale) return;
    // Keep the draft and its original revision together. Never silently
    // rebase a user edit onto a newer note.
    _stale = true;
    if (!_busy) setState(() => _error = _NoteIssue.edit);
  }

  bool _canWrite() {
    if (!_ready) return false;
    if (!_stale && widget.current()) return true;
    setState(() {
      _stale = true;
      _error = _prior == null ? _NoteIssue.insert : _NoteIssue.edit;
    });
    return false;
  }

  void _selectionAction(_EditorResult action) {
    if (!mounted || _prior != null || _dirty || _note.text.isNotEmpty ||
        !widget.actions.contains(action) || !_canWrite()) return;
    if (action == _EditorResult.find && !_within(widget.quote.trim(), 256)) {
      setState(() => _error = _NoteIssue.query);
      return;
    }
    Navigator.pop(context, action);
  }

  Future<void> _leave() async {
    if (_busy || _confirming || ModalRoute.isCurrentOf(context) != true) return;
    if (_dirty) {
      final draft = (_note.text, _color);
      _confirming = true;
      final labels = context.l10n;
      final bool discard;
      try {
        discard = await confirmReaderAction(
          context,
          _prior == null ? labels.noteAdd : labels.noteEdit,
          labels.providerDiscard,
          action: labels.readerLeaveUnsaved,
        );
      } finally {
        _confirming = false;
      }
      if (!mounted || !discard || !_ready || draft != (_note.text, _color)) {
        return;
      }
    }
    Navigator.pop(context);
  }

  void _typing(String text) {
    final edited = text != (_prior?.note ?? '');
    if (edited == _edited && _error != _NoteIssue.length) return;
    setState(() {
      _edited = edited;
      if (_error == _NoteIssue.length || _error == _NoteIssue.query) _error = null;
    });
  }

  @override
  void dispose() {
    _changes.removeListener(_changedElsewhere);
    _note.dispose();
    super.dispose();
  }

  Future<void> _copy({String? draft}) async {
    if (!mounted || !_ready || !widget.current() ||
        SecurityScope.maybeOf(context)?.sealed == true) return;
    if (draft != null) {
      await copyText(context, draft);
      return;
    }
    await copyText(
      context,
      widget.quote,
      success: context.l10n.noteCopied,
      onFailure: () {
        if (mounted && _ready) notify(context, _NoteIssue.copy.message(context.l10n));
      },
    );
  }

  Future<void> _save() async {
    if ((_prior != null && !_dirty) || !_canWrite()) return;
    final note = _note.text;
    final color = _color;
    if (!_within(note, 16384)) {
      setState(() => _error = _NoteIssue.length);
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    final Note result;
    try {
      final prior = _prior;
      result = prior == null
          ? await widget.notebook.annotate(
              widget.bookId,
              widget.index,
              widget.start,
              widget.end,
              widget.quote,
              note,
              color,
            )
          : await widget.notebook.editNote(prior, note, color);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _prior == null ? _NoteIssue.insert : _NoteIssue.edit;
      });
      return;
    }
    // The write has committed. A route change must never offer to insert it
    // again or pop another screen opened while the save was in flight.
    _changes.removeListener(_changedElsewhere);
    _changed(result);
    if (!mounted) return;
    final route = ModalRoute.of<_EditorResult>(context);
    if (route == null || !route.isActive) return;
    // A final IME commit can arrive before the disabled field rebuilds.
    // Keep that edit and use our own committed revision for the next save.
    if (_note.text != note || _color != color) {
      _changes.addListener(_changedElsewhere);
      setState(() {
        _prior = result;
        _edited = _note.text != result.note;
        _busy = false;
        if (_stale) _error = _NoteIssue.edit;
      });
      return;
    }
    if (route.isCurrent) {
      Navigator.of(context).pop(_EditorResult.saved);
    } else {
      Navigator.of(context).removeRoute(route, _EditorResult.saved);
    }
  }

  @override
  Widget build(BuildContext context) {
    // The sheet has its own route. Watch security here even when the
    // notebook beneath it is covered, and remove only this editor.
    final security = SecurityScope.maybeOf(context);
    final route = ModalRoute.of<_EditorResult>(context);
    if (security?.sealed == true || !widget.current()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && route != null && route.isActive) {
          route.navigator?.removeRoute(route);
        }
      });
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final labels = context.l10n;
    return PopScope<_EditorResult>(
      canPop: !_busy && !_dirty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_busy && _dirty) unawaited(_leave());
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyS, control: true): _save,
          const SingleActivator(LogicalKeyboardKey.keyS, meta: true): _save,
          if (_prior == null && widget.actions.contains(_EditorResult.find)) ...{
            const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                () => _selectionAction(_EditorResult.find),
            const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
                () => _selectionAction(_EditorResult.find),
          },
        },
        child: _form(theme, labels),
      ),
    );
  }

  Widget _form(ThemeData theme, AppStrings labels) {
    final actions = _prior == null ? widget.actions : const <_EditorResult>[];
    final compact = actions.length > 3 || actions.length > 1 &&
        (MediaQuery.sizeOf(context).width < 600 ||
            MediaQuery.textScalerOf(context).scale(14) > 18);
    final enabled = !_busy && !_dirty && !_stale && !_confirming;
    return ListView(
      shrinkWrap: true,
      padding: Space.sheet,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                _prior == null ? labels.noteAdd : labels.noteEdit,
                style: theme.textTheme.titleLarge,
              ),
            ),
            IconButton(
              tooltip: labels.noteCopy,
              onPressed: _busy ? null : _copy,
              icon: const Icon(Icons.copy_rounded),
            ),
            if (compact)
              PopupMenuButton<_EditorResult>(
                tooltip: labels.readingFlowSelectionActions,
                enabled: enabled,
                icon: const Icon(Icons.more_vert_rounded),
                onSelected: _selectionAction,
                itemBuilder: (context) => [
                  for (final action in actions)
                    PopupMenuItem(
                      value: action,
                      child: Text(action.label(context.l10n)),
                    ),
                ],
              ),
          ],
        ),
        const SizedBox(height: Space.md),
        LayoutBuilder(
          builder: (context, constraints) {
            final style = theme.textTheme.bodyMedium;
            final preview = TextPainter(
              text: TextSpan(text: widget.quote, style: style),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
              maxLines: 4,
            )..layout(maxWidth: constraints.maxWidth);
            final truncated = preview.didExceedMaxLines;
            preview.dispose();
            if (!truncated) return Text(widget.quote, style: style);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.quote,
                  maxLines: _expanded ? null : 4,
                  overflow: _expanded ? TextOverflow.clip : TextOverflow.ellipsis,
                  style: style,
                ),
                TextButton(
                  onPressed: () => setState(() => _expanded = !_expanded),
                  child: Text(
                    _expanded
                        ? labels.languageFlowHidePassage
                        : labels.languageFlowShowPassage,
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: Space.lg),
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.xs,
          children: [
            for (final (index, item) in HighlightColor.values.indexed)
              ChoiceChip(
                label: Text(item.label(labels)),
                showCheckmark: false,
                avatar: Icon(
                  index == _color ? Icons.check_circle : Icons.circle,
                  color: item.color,
                ),
                selected: index == _color,
                onSelected: _busy
                    ? null
                    : (_) => setState(() => _color = index),
              ),
          ],
        ),
        const SizedBox(height: Space.lg),
        TextField(
          controller: _note,
          enabled: !_busy,
          enableIMEPersonalizedLearning: false,
          onChanged: _typing,
          minLines: 2,
          maxLines: 6,
          decoration: InputDecoration(
            labelText: labels.notesOptional,
            hintText: labels.noteHint,
            hintMaxLines: 3,
            suffixIcon: ValueListenableBuilder<TextEditingValue>(
              valueListenable: _note,
              builder: (context, value, _) => value.text.isEmpty
                  ? const SizedBox.shrink()
                  : IconButton(
                      tooltip: labels.copy,
                      onPressed: _busy ? null : () => _copy(draft: value.text),
                      icon: const Icon(Icons.copy_rounded),
                    ),
            ),
          ),
        ),
        if (_error case final error?)
          Padding(
            padding: const EdgeInsets.only(top: Space.md),
            child: Semantics(
              liveRegion: true,
              child: Text(
                error.message(labels),
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          ),
        const SizedBox(height: Space.lg),
        if (_busy) const LinearProgressIndicator(),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: Space.sm,
          runSpacing: Space.xs,
          children: [
            if (!compact)
              for (final action in actions)
                OutlinedButton(
                  onPressed: enabled ? () => _selectionAction(action) : null,
                  child: Text(action.label(labels)),
                ),
            TextButton(
              onPressed: _busy ? null : _leave,
              child: Text(labels.cancel),
            ),
            FilledButton(
              onPressed: _busy || _stale || (_prior != null && !_dirty)
                  ? null
                  : _save,
              child: ValueListenableBuilder<TextEditingValue>(
                valueListenable: _note,
                builder: (context, value, _) => Text(
                  !_stale && (_error == _NoteIssue.insert || _error == _NoteIssue.edit)
                      ? labels.retry
                      : value.text.isEmpty
                      ? labels.readingFlowHighlight
                      : labels.save,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
