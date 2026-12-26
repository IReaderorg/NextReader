part of 'notebook.dart';

Future<bool> _edit(
  BuildContext context,
  Notebook notebook, {
  required int bookId,
  required int index,
  required int start,
  required int end,
  required String quote,
  Note? prior,
}) async =>
    await sheet<bool>(
      context,
      _NoteEditor(
        notebook: notebook,
        bookId: bookId,
        index: index,
        start: start,
        end: end,
        quote: quote,
        prior: prior,
      ),
      enableDrag: false,
    ) ??
    false;

class _NoteEditor extends StatefulWidget {
  const _NoteEditor({
    required this.notebook,
    required this.bookId,
    required this.index,
    required this.start,
    required this.end,
    required this.quote,
    this.prior,
  });
  final Notebook notebook;
  final int bookId;
  final int index;
  final int start;
  final int end;
  final String quote;
  final Note? prior;
  @override
  State<_NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends State<_NoteEditor> {
  late final _note = TextEditingController(text: widget.prior?.note);
  late int _color = widget.prior?.color ?? 0;
  _NoteIssue? _error;
  bool _busy = false;
  bool _confirming = false;
  bool _edited = false;
  bool _expanded = false;

  bool get _dirty => _edited || _color != (widget.prior?.color ?? 0);

  Future<void> _leave() async {
    if (_busy || _confirming || ModalRoute.isCurrentOf(context) != true) return;
    if (_dirty) {
      _confirming = true;
      final labels = context.l10n;
      final discard = await confirmReaderAction(
        context,
        widget.prior == null ? labels.noteAdd : labels.noteEdit,
        labels.providerDiscard,
        action: labels.readerLeaveUnsaved,
      );
      _confirming = false;
      if (!mounted || !discard || ModalRoute.isCurrentOf(context) != true) {
        return;
      }
    }
    Navigator.pop(context, false);
  }

  void _typing(String text) {
    final edited = text != (widget.prior?.note ?? '');
    if (edited == _edited && _error != _NoteIssue.length) return;
    setState(() {
      _edited = edited;
      if (_error == _NoteIssue.length) _error = null;
    });
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _copy() => copyText(
    context,
    widget.quote,
    success: context.l10n.noteCopied,
    onFailure: () => notify(context, _NoteIssue.copy.message(context.l10n)),
  );

  Future<void> _save() async {
    if (_busy || _confirming || ModalRoute.isCurrentOf(context) != true) return;
    final note = _note.text;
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
      final prior = widget.prior;
      result = prior == null
          ? await widget.notebook.annotate(
              widget.bookId,
              widget.index,
              widget.start,
              widget.end,
              widget.quote,
              note,
              _color,
            )
          : await widget.notebook.editNote(prior, note, _color);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = widget.prior == null ? _NoteIssue.insert : _NoteIssue.edit;
      });
      return;
    }
    // The write has committed. A route change must never offer to insert it
    // again or pop another screen opened while the save was in flight.
    _changed(result.bookId, result.index);
    if (!mounted) return;
    final route = ModalRoute.of<bool>(context);
    if (route == null || !route.isActive) return;
    if (route.isCurrent) {
      Navigator.of(context).pop(true);
    } else {
      Navigator.of(context).removeRoute(route, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final labels = context.l10n;
    return PopScope<bool>(
      canPop: !_busy && !_dirty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_busy && _dirty) unawaited(_leave());
      },
      child: _form(theme, labels),
    );
  }

  Widget _form(ThemeData theme, AppStrings labels) {
    return ListView(
      shrinkWrap: true,
      padding: Space.sheet,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                widget.prior == null ? labels.noteAdd : labels.noteEdit,
                style: theme.textTheme.titleLarge,
              ),
            ),
            IconButton(
              tooltip: labels.noteCopy,
              onPressed: _busy ? null : _copy,
              icon: const Icon(Icons.copy_rounded),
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
                      onPressed: _busy ? null : () => copyText(context, value.text),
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
            TextButton(
              onPressed: _busy ? null : _leave,
              child: Text(labels.cancel),
            ),
            FilledButton(
              onPressed: _busy || (widget.prior != null && !_dirty)
                  ? null
                  : _save,
              child: Text(_error == _NoteIssue.insert || _error == _NoteIssue.edit
                  ? labels.retry
                  : labels.save),
            ),
          ],
        ),
      ],
    );
  }
}
