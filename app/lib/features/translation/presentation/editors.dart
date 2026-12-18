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
  late TranslationProviderKind provider =
      widget.server?.provider ?? TranslationProviderKind.libreTranslate;
  late final address = TextEditingController(
    text: widget.server?.endpoint.toString() ?? '',
  );
  late final model = TextEditingController(text: widget.server?.model ?? '');
  late final prompt = TextEditingController(text: widget.server?.prompt ?? '');
  late final source = TextEditingController(
    text: widget.server?.source ?? 'auto',
  );
  late final target = TextEditingController(
    text: widget.server?.target ?? 'en',
  );

  @override
  void dispose() {
    address.dispose();
    model.dispose();
    prompt.dispose();
    source.dispose();
    target.dispose();
    super.dispose();
  }

  String get _urlHint => switch (provider) {
    TranslationProviderKind.libreTranslate => 'https://translate.example',
    TranslationProviderKind.openAiCompatible =>
      'https://api.openai.com/v1/chat/completions',
    TranslationProviderKind.deepL => 'https://api-free.deepl.com/v2/translate',
  };

  String get _engineHint => switch (provider) {
    TranslationProviderKind.libreTranslate => 'Use a LibreTranslate server you trust. Saving these settings sends nothing.',
    TranslationProviderKind.openAiCompatible => 'Works with OpenAI, DeepSeek, OpenRouter, Gemini OpenAI endpoint, Ollama, or LM Studio.',
    TranslationProviderKind.deepL => 'Use the DeepL API Free/Pro endpoint or a trusted DeepL-compatible proxy.',
  };

  @override
  Widget build(BuildContext context) => _EditorFrame(
    title: 'Translation server',
    save: () => widget.repository.setServer(
      TranslationServer.parse(
        address.text,
        source: source.text,
        target: target.text,
        provider: provider,
        model: provider == TranslationProviderKind.openAiCompatible
            ? model.text
            : '',
        prompt: provider == TranslationProviderKind.openAiCompatible
            ? prompt.text
            : '',
      ),
    ),
    remove: widget.server == null
        ? null
        : () => widget.repository.setServer(null),
    children: [
      DropdownButtonFormField<TranslationProviderKind>(
        key: const ValueKey('server-provider'),
        initialValue: provider,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Translation engine'),
        items: [
          for (final kind in TranslationProviderKind.values)
            DropdownMenuItem(value: kind, child: Text(kind.label)),
        ],
        onChanged: (value) {
          if (value != null) setState(() => provider = value);
        },
      ),
      Text(_engineHint),
      TextField(
        key: const ValueKey('server-url'),
        controller: address,
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: TextInputType.url,
        textInputAction: TextInputAction.next,
        maxLength: 512,
        decoration: InputDecoration(
          labelText: 'Server URL',
          hintText: _urlHint,
          helperText: 'Use HTTPS or the loopback address of this device.',
          helperMaxLines: 4,
          counterText: '',
        ),
      ),
      if (provider == TranslationProviderKind.openAiCompatible) ...[
        TextField(
          key: const ValueKey('server-model'),
          controller: model,
          autocorrect: false,
          enableSuggestions: false,
          textInputAction: TextInputAction.next,
          maxLength: 128,
          decoration: const InputDecoration(
            labelText: 'Model',
            hintText: 'gpt-4o-mini',
            helperText: 'Required for OpenAI-compatible endpoints.',
            counterText: '',
          ),
        ),
        TextField(
          key: const ValueKey('server-prompt'),
          controller: prompt,
          maxLength: 512,
          maxLines: 2,
          decoration: const InputDecoration(
            labelText: 'Custom instructions (optional)',
            hintText: 'Keep character names and novel tone consistent.',
            counterText: '',
          ),
        ),
      ],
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
  static const _filterPresets = [
    'Read latest chapters at',
    'Translator:',
    'Editor:',
    'Support us on Patreon',
  ];

  late final source = TextEditingController(text: widget.entry?.source);
  late final target = TextEditingController(text: widget.entry?.target);
  late final note = TextEditingController(text: widget.entry?.note);
  late bool matchCase = widget.entry?.matchCase ?? false;
  late bool isRegex = widget.entry?.isRegex ?? false;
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
      target: widget.kind == RuleKind.filter ? '' : target.text,
      kind: widget.kind,
      bookId: widget.bookId,
      matchCase: matchCase,
      isRegex: widget.kind == RuleKind.filter ? isRegex : false,
      type: type,
      note: note.text.trim(),
      enabled: widget.entry?.enabled ?? true,
    );
    return widget.repository.editRules((rules) => rules.put(entry));
  }

  @override
  Widget build(BuildContext context) {
    final glossary = widget.kind == RuleKind.glossary;
    final filter = widget.kind == RuleKind.filter;
    final entry = widget.entry;
    final kindLabel = switch (widget.kind) {
      RuleKind.glossary => 'term',
      RuleKind.replacement => 'replacement',
      RuleKind.filter => 'content filter',
    };
    return _EditorFrame(
      title: '${entry == null ? 'Add' : 'Edit'} $kindLabel',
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
          maxLength: filter && isRegex ? 128 : 256,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(
            labelText: switch (widget.kind) {
              RuleKind.glossary => 'Original term',
              RuleKind.replacement => 'Find',
              RuleKind.filter => 'Pattern to remove',
            },
            helperText: switch (widget.kind) {
              RuleKind.glossary => null,
              RuleKind.replacement => 'Literal text only',
              RuleKind.filter =>
                'Removes any line matching this text or regular expression',
            },
            helperMaxLines: 3,
            counterText: '',
          ),
        ),
        if (filter && entry == null)
          Wrap(
            spacing: Space.xs,
            runSpacing: Space.xs,
            children: [
              for (final preset in _filterPresets)
                ActionChip(
                  label: Text(preset),
                  onPressed: () => setState(() {
                    source.text = preset;
                    isRegex = false;
                  }),
                ),
            ],
          ),
        if (!filter)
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
        else ...[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Match case'),
            value: matchCase,
            onChanged: (value) => setState(() => matchCase = value),
          ),
          if (filter)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Regular expression'),
              subtitle: const Text('Match lines with a regex pattern'),
              value: isRegex,
              onChanged: (value) => setState(() => isRegex = value),
            ),
        ],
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
