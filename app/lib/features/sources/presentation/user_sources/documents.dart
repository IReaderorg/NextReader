part of 'list.dart';

Future<void> _shareRules(
  BuildContext context,
  String document, {
  String? link,
}) {
  final l = context.l10n;
  return showDialog<void>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(link == null ? l.exportAll : l.share),
      scrollable: true,
      content: SizedBox(
        width: 520,
        child: SelectableText(
          document,
          textDirection: TextDirection.ltr,
          style: Theme.of(dialog).textTheme.bodySmall,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: Text(l.close),
        ),
        if (link != null)
          TextButton(
            onPressed: () => copyText(dialog, link),
            child: Text(l.copyUrl),
          ),
        FilledButton(
          onPressed: () => copyText(dialog, document),
          child: Text(l.copy),
        ),
      ],
    ),
  );
}

Future<RuleDraft?> _importRules(
  BuildContext context,
  AuthorSources editor, {
  RuleDraft? draft,
}) {
  String? initial;
  if (draft != null) {
    try {
      initial = editor.export(draft);
    } on SourceFailure {
      // A bare or incomplete form can still be replaced with pasted JSON.
    }
  }
  return showDialog<RuleDraft>(
    context: context,
    builder: (_) => _DocumentDialog(
      editor: editor,
      initial: initial,
      original: draft?.original,
    ),
  );
}

class _DocumentDialog extends StatefulWidget {
  const _DocumentDialog({required this.editor, this.original, this.initial});
  final AuthorSources editor;
  final InstalledSource? original;
  final String? initial;
  @override
  State<_DocumentDialog> createState() => _DocumentDialogState();
}

class _DocumentDialogState extends State<_DocumentDialog> {
  late final _json = TextEditingController(text: widget.initial);
  String? _error;
  @override
  void dispose() {
    _json.dispose();
    super.dispose();
  }

  Future<void> _file() async {
    try {
      final value = await pickSource();
      if (mounted && value != null) {
        setState(() {
          _json.text = value;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = message(error));
    }
  }

  void _load() {
    try {
      final parsed = widget.editor.import(
        _json.text,
        replacing: widget.original,
      );
      Navigator.pop(context, parsed);
    } catch (error) {
      setState(() => _error = message(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return AlertDialog(
      title: Text(l.viewImportJson),
      scrollable: true,
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const Key('source-json'),
              controller: _json,
              minLines: 4,
              maxLines: 10,
              textDirection: TextDirection.ltr,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                labelText: 'JSON · ireader://source',
                errorText: _error,
                errorMaxLines: 5,
              ),
            ),
            Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.file_open_outlined),
                  tooltip: 'Open JSON file',
                  onPressed: _file,
                ),
                IconButton(
                  icon: const Icon(Icons.copy_outlined),
                  tooltip: l.copy,
                  onPressed: () => copyText(context, _json.text),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.cancel),
        ),
        FilledButton(onPressed: _load, child: Text(l.importAction)),
      ],
    );
  }
}
