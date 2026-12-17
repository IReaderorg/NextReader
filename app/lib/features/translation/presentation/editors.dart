import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../domain/reading_rules.dart';
import '../domain/translation_settings.dart';

Future<bool> confirmRemoval(
  BuildContext context,
  String title,
  String detail,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(detail),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    ) ??
    false;

Future<bool?> configureServer(
  BuildContext context,
  TranslationRepository repository,
  TranslationServer? server,
) =>
    sheet<bool>(context, _ServerEditor(repository: repository, server: server));

class _ServerEditor extends StatefulWidget {
  const _ServerEditor({required this.repository, required this.server});
  final TranslationRepository repository;
  final TranslationServer? server;

  @override
  State<_ServerEditor> createState() => _ServerEditorState();
}

class _ServerEditorState extends State<_ServerEditor> {
  late final address = TextEditingController(
    text: widget.server?.endpoint.origin,
  );
  late final source = TextEditingController(
    text: widget.server?.source ?? 'auto',
  );
  late final target = TextEditingController(
    text: widget.server?.target ?? 'en',
  );

  @override
  void dispose() {
    address.dispose();
    source.dispose();
    target.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _EditorFrame(
    title: 'Translation server',
    save: () => widget.repository.setServer(
      TranslationServer.parse(
        address.text,
        source: source.text,
        target: target.text,
      ),
    ),
    remove: widget.server == null
        ? null
        : () => widget.repository.setServer(null),
    children: [
      const Text(
        'Use a LibreTranslate server you trust. Saving these settings sends nothing.',
      ),
      TextField(
        key: const ValueKey('server-url'),
        controller: address,
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: TextInputType.url,
        textInputAction: TextInputAction.next,
        maxLength: 512,
        decoration: const InputDecoration(
          labelText: 'Server URL',
          hintText: 'https://translate.example',
          helperText: 'Use HTTPS or the loopback address of this device.',
          helperMaxLines: 4,
          counterText: '',
        ),
      ),
      TextField(
        controller: source,
        autocorrect: false,
        maxLength: 12,
        textInputAction: TextInputAction.next,
        decoration: const InputDecoration(
          labelText: 'From',
          helperText: 'Language code or auto',
          counterText: '',
        ),
      ),
      TextField(
        controller: target,
        autocorrect: false,
        maxLength: 12,
        decoration: const InputDecoration(
          labelText: 'To',
          helperText: 'Language code, such as en or es',
          helperMaxLines: 3,
          counterText: '',
        ),
      ),
      const Text(
        'Enter an API key only when translating. NextReader never saves it.',
      ),
    ],
  );
}

class RuleEditor extends StatefulWidget {
  const RuleEditor({
    super.key,
    required this.repository,
    required this.kind,
    required this.bookId,
    this.entry,
  });
  final TranslationRepository repository;
  final RuleKind kind;
  final int? bookId;
  final TextRule? entry;

  @override
  State<RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends State<RuleEditor> {
  late final source = TextEditingController(text: widget.entry?.source);
  late final target = TextEditingController(text: widget.entry?.target);
  late final note = TextEditingController(text: widget.entry?.note);
  late bool matchCase = widget.entry?.matchCase ?? false;
  late TermType type = widget.entry?.type ?? TermType.custom;

  @override
  void dispose() {
    source.dispose();
    target.dispose();
    note.dispose();
    super.dispose();
  }

  Future<void> _save() {
    final entry = TextRule(
      id: widget.entry?.id ?? DateTime.now().microsecondsSinceEpoch.toString(),
      source: source.text,
      target: target.text,
      kind: widget.kind,
      bookId: widget.bookId,
      matchCase: matchCase,
      type: type,
      note: note.text.trim(),
      enabled: widget.entry?.enabled ?? true,
    );
    return widget.repository.editRules((rules) => rules.put(entry));
  }

  @override
  Widget build(BuildContext context) {
    final glossary = widget.kind == RuleKind.glossary;
    final entry = widget.entry;
    return _EditorFrame(
      title:
          '${entry == null ? 'Add' : 'Edit'} ${glossary ? 'term' : 'replacement'}',
      save: _save,
      remove: entry == null
          ? null
          : () =>
                widget.repository.editRules((rules) => rules.remove(entry.id)),
      children: [
        Text(widget.bookId == null ? 'All books' : 'This book only'),
        TextField(
          key: const ValueKey('rule-source'),
          controller: source,
          maxLength: 256,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(
            labelText: glossary ? 'Original term' : 'Find',
            helperText: glossary ? null : 'Literal text only',
            counterText: '',
          ),
        ),
        TextField(
          key: const ValueKey('rule-target'),
          controller: target,
          maxLength: 512,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(
            labelText: glossary ? 'Translation' : 'Replace with',
            helperText: glossary ? null : 'Leave empty to remove matches',
            helperMaxLines: 3,
            counterText: '',
          ),
        ),
        if (glossary)
          DropdownButtonFormField<TermType>(
            initialValue: type,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Category'),
            items: [
              for (final kind in TermType.values)
                DropdownMenuItem(value: kind, child: Text(kind.label)),
            ],
            onChanged: (value) => setState(() => type = value ?? type),
          )
        else
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Match case'),
            value: matchCase,
            onChanged: (value) => setState(() => matchCase = value),
          ),
        TextField(
          controller: note,
          maxLength: 512,
          maxLines: 2,
          decoration: const InputDecoration(
            labelText: 'Notes (optional)',
            counterText: '',
          ),
        ),
      ],
    );
  }
}

extension TermLabel on TermType {
  String get label => switch (this) {
    TermType.character => 'Character',
    TermType.place => 'Place',
    TermType.item => 'Item',
    TermType.custom => 'Custom',
  };
}

class _EditorFrame extends StatefulWidget {
  const _EditorFrame({
    required this.title,
    required this.save,
    required this.remove,
    required this.children,
  });
  final String title;
  final Future<void> Function() save;
  final Future<void> Function()? remove;
  final List<Widget> children;

  @override
  State<_EditorFrame> createState() => _EditorFrameState();
}

class _EditorFrameState extends State<_EditorFrame> {
  bool saving = false;
  String? error;

  Future<void> _submit({bool remove = false}) async {
    if (saving) return;
    if (remove &&
        !await confirmRemoval(
          context,
          'Remove this entry?',
          'This will remove it from this device.',
        )) {
      return;
    }
    if (!mounted) return;
    setState(() {
      error = null;
      saving = true;
    });
    try {
      if (remove) {
        await widget.remove!();
      } else {
        await widget.save();
      }
      if (mounted) Navigator.pop(context, true);
    } on FormatException catch (exception) {
      error = exception.message;
    } catch (_) {
      error = 'Could not save changes. Please try again.';
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: Space.sheet,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(widget.title, style: Theme.of(context).textTheme.titleLarge),
        for (final field in widget.children) ...[
          const SizedBox(height: Space.lg),
          field,
        ],
        if (error != null)
          Semantics(
            liveRegion: true,
            child: Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        const SizedBox(height: Space.lg),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: Space.sm,
          runSpacing: Space.xs,
          children: [
            if (widget.remove != null)
              TextButton(
                onPressed: saving ? null : () => _submit(remove: true),
                child: const Text('Delete'),
              ),
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: saving ? null : () => _submit(),
              child: const Text('Save'),
            ),
          ],
        ),
      ],
    ),
  );
}
