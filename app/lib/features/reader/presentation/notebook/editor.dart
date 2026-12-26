part of 'notebook.dart';

enum _EditorResult {
  saved,
  quote,
  listen,
  find,
  glossary,
  textTool;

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
  required bool Function() current,
  required bool Function() sameBook,
  List<_EditorResult> actions = const [],
}) async {
  if (!context.mounted || ModalRoute.isCurrentOf(context) == false) return null;
  final owner = ModalRoute.of(context);
  final security = SecurityScope.maybeOf(context);
  final session = security?.coverSession;
  final adultLocked = security?.session.adultLocked;
  final preferences = ReadingScope.maybeOf(context);
  final private = preferences?.incognito;
  // The reader can replace a chapter body under this sheet. Only its
  // original route and privacy session may retain a detached draft.
  bool canRetain(BuildContext sheetContext) =>
      owner?.isActive == true &&
      identical(security, SecurityScope.maybeOf(sheetContext)) &&
      security?.sealed != true &&
      security?.coverSession == session &&
      security?.session.adultLocked == adultLocked &&
      identical(preferences, ReadingScope.maybeOf(sheetContext)) &&
      preferences?.incognito == private &&
      (!context.mounted || sameBook());
  bool active() => context.mounted && canRetain(context) && current();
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
      canRetain: canRetain,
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
    required this.canRetain,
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
  final bool Function(BuildContext) canRetain;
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
  ModalRoute<dynamic>? _discardDialog;
  bool _confirming = false;
  bool _edited = false;
  late bool _hasText = _note.text.isNotEmpty;
  bool _stale = false;

  bool get _dirty => _edited || _color != (_prior?.color ?? 0);
  bool get _ready =>
      !_busy && !_confirming && ModalRoute.isCurrentOf(context) == true;

  @override
  void initState() {
    super.initState();
    _changes.addListener(_changedElsewhere);
  }

  void _changedElsewhere() {
    final change = _changes.value;
    if (_prior?.id != change.noteId ||
        change.bookId != widget.bookId ||
        change.index != widget.index ||
        _stale) {
      return;
    }
    // Keep the draft and its original revision together. Never silently
    // rebase a user edit onto a newer note.
    _stale = true;
    if (!_busy) setState(() => _error = _NoteIssue.edit);
  }

  bool _canWrite() {
    if (!_ready) return false;
    if (!_stale && widget.canRetain(context) && widget.current()) return true;
    setState(() {
      _stale = true;
      _error = _prior == null ? _NoteIssue.insert : _NoteIssue.edit;
    });
    return false;
  }

  void _selectionAction(_EditorResult action) {
    if (!mounted ||
        _prior != null ||
        _dirty ||
        _note.text.isNotEmpty ||
        !widget.actions.contains(action) ||
        !_canWrite()) {
      return;
    }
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
          onRoute: (route) => _discardDialog = route,
        );
      } finally {
        _discardDialog = null;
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
    if (edited == _edited &&
        _hasText == text.isNotEmpty &&
        _error != _NoteIssue.length) {
      return;
    }
    setState(() {
      _edited = edited;
      _hasText = text.isNotEmpty;
      if (_error == _NoteIssue.length || _error == _NoteIssue.query) {
        _error = null;
      }
    });
  }

  @override
  void dispose() {
    _changes.removeListener(_changedElsewhere);
    _note.dispose();
    super.dispose();
  }

  Future<void> _copyDraft() async {
    if (!mounted ||
        !_ready ||
        !widget.canRetain(context) ||
        _note.text.isEmpty) {
      return;
    }
    await copyText(context, _note.text);
  }

  Future<void> _copy() async {
    if (!mounted || !_canWrite()) return;
    await copyText(
      context,
      widget.quote,
      success: context.l10n.noteCopied,
      onFailure: () {
        if (mounted && _ready) {
          notify(context, _NoteIssue.copy.message(context.l10n));
        }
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
        _hasText = _note.text.isNotEmpty;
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
    final route = ModalRoute.of<_EditorResult>(context);
    if (!widget.canRetain(context)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final dialog = _discardDialog;
        if (dialog != null && dialog.isActive) {
          dialog.navigator?.removeRoute(dialog);
        }
        if (mounted && route != null && route.isActive) {
          route.navigator?.removeRoute(route);
        }
      });
      return const SizedBox.shrink();
    }
    // Losing the selection is permanent for this editor, even if the
    // reader later returns to a chapter with the same offsets.
    if (!widget.current()) _stale = true;
    final theme = Theme.of(context);
    final labels = context.l10n;
    return PopScope<_EditorResult>(
      canPop: !_busy && !_dirty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_busy && _dirty) unawaited(_leave());
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): _leave,
          const SingleActivator(LogicalKeyboardKey.keyS, control: true): _save,
          const SingleActivator(LogicalKeyboardKey.keyS, meta: true): _save,
          if (_prior == null &&
              widget.actions.contains(_EditorResult.find)) ...{
            const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
                _selectionAction(_EditorResult.find),
            const SingleActivator(LogicalKeyboardKey.keyF, meta: true): () =>
                _selectionAction(_EditorResult.find),
          },
        },
        child: Focus(
          autofocus: true,
          skipTraversal: true,
          child: _form(theme, labels),
        ),
      ),
    );
  }

  Widget _form(ThemeData theme, AppStrings labels) {
    final actions = _prior == null && !_stale
        ? widget.actions
        : const <_EditorResult>[];
    final recover = _stale || _error != null;
    final compact =
        actions.length > 3 ||
        actions.length > 1 &&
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
            if (!_stale)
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
        if (!_stale) ...[
          const SizedBox(height: Space.md),
          DefaultTextStyle.merge(
            style: theme.textTheme.bodyMedium,
            child: _ResultPreview(widget.quote),
          ),
        ],
        if (!_stale) const SizedBox(height: Space.lg),
        if (!_stale)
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
          key: const ValueKey('notebook-draft'),
          controller: _note,
          enabled: !_busy,
          readOnly: _stale,
          enableIMEPersonalizedLearning: false,
          onChanged: _typing,
          minLines: 2,
          maxLines: 6,
          decoration: InputDecoration(
            labelText: labels.notesOptional,
            hintText: labels.noteHint,
            hintMaxLines: 3,
            suffixIcon: !_hasText || recover
                ? null
                : IconButton(
                    tooltip: labels.readingFlowCopyDraft,
                    onPressed: _busy ? null : _copyDraft,
                    icon: const Icon(Icons.copy_rounded),
                  ),
          ),
        ),
        if (recover && !_busy)
          Padding(
            padding: const EdgeInsets.only(top: Space.md),
            child: Semantics(
              liveRegion: true,
              child: Text(
                _stale
                    ? (_hasText
                          ? labels.readingFlowDraftDetached
                          : labels.noteChanged)
                    : _error!.message(labels),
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
            if (recover && _hasText)
              TextButton.icon(
                onPressed: _busy ? null : _copyDraft,
                icon: const Icon(Icons.copy_rounded),
                label: Text(labels.readingFlowCopyDraft),
              ),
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
            if (!_stale)
              FilledButton(
                onPressed: _busy || (_prior != null && !_dirty) ? null : _save,
                child: Text(
                  _error == _NoteIssue.insert || _error == _NoteIssue.edit
                      ? labels.retry
                      : _hasText
                      ? labels.save
                      : labels.readingFlowHighlight,
                ),
              ),
          ],
        ),
      ],
    );
  }
}
