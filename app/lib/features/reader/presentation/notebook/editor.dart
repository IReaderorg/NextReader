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
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _copy() async {
    try {
      await Clipboard.setData(ClipboardData(text: widget.quote));
      if (mounted) notify(context, 'Passage copied.');
    } catch (_) {
      if (mounted) setState(() => _error = 'Unable to copy this passage.');
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    final note = _note.text;
    if (!_within(note, 16384)) {
      setState(() => _error = 'Keep your note within 16 KiB.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final prior = widget.prior;
      final result = prior == null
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
      _changed(result.bookId, result.index);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, true);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = widget.prior == null
            ? 'Unable to save this highlight. Reopen the original chapter and select the passage again.'
            : 'Unable to save. The note may have changed. Copy your draft and reopen the latest note.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      shrinkWrap: true,
      padding: Space.sheet,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                widget.prior == null ? 'Add note' : 'Edit note',
                style: theme.textTheme.titleLarge,
              ),
            ),
            IconButton(
              tooltip: 'Copy passage',
              onPressed: _copy,
              icon: const Icon(Icons.copy_rounded),
            ),
          ],
        ),
        const SizedBox(height: Space.md),
        Text(
          widget.quote,
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: Space.lg),
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.xs,
          children: [
            for (final (index, item) in highlightColors.indexed)
              ChoiceChip(
                label: Text(item.name),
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
          minLines: 2,
          maxLines: 6,
          decoration: InputDecoration(
            labelText: context.l10n.notesOptional,
            hintText: 'Leave blank to highlight only',
          ),
        ),
        if (_error case final error?)
          Padding(
            padding: const EdgeInsets.only(top: Space.md),
            child: Semantics(
              liveRegion: true,
              child: Text(
                error,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          ),
        const SizedBox(height: Space.lg),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: Text(context.l10n.save),
        ),
      ],
    );
  }
}
