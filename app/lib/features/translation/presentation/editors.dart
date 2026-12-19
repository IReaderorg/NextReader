import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/reading_rules.dart';
import '../domain/translation_settings.dart';

extension RuleLabels on RuleKind {
  String addLabel(AppStrings s) => switch (this) {
    RuleKind.glossary => s.readingRuleAddTerm,
    RuleKind.replacement => s.readingRuleAddReplacement,
    RuleKind.filter => s.readingRuleAddFilter,
  };

  String editLabel(AppStrings s) => switch (this) {
    RuleKind.glossary => s.readingRuleEditTerm,
    RuleKind.replacement => s.readingRuleEditReplacement,
    RuleKind.filter => s.readingRuleEditFilter,
  };
}

extension TermLabel on TermType {
  String label(AppStrings s) => switch (this) {
    TermType.character => s.readingRuleCharacter,
    TermType.place => s.readingRulePlace,
    TermType.item => s.readingRuleItem,
    TermType.custom => s.readingRuleCustom,
  };
}

extension TranslationEngineLabel on TranslationProviderKind {
  String localizedLabel(AppStrings s) => switch (this) {
    TranslationProviderKind.libreTranslate => s.readingRuleLibreTranslate,
    TranslationProviderKind.openAiCompatible => s.readingRuleOpenAi,
    TranslationProviderKind.deepL => s.readingRuleDeepL,
  };
}

extension RuleIssueMessage on RuleIssue {
  String message(AppStrings s) => switch (this) {
    RuleIssue.invalid => s.readingRuleInvalid,
    RuleIssue.limit => s.readingRuleLimit,
    RuleIssue.duplicate => s.readingRuleDuplicate,
    RuleIssue.pattern => s.readingRulePatternError,
    RuleIssue.tooLong => s.readingRuleTooLong,
    RuleIssue.expansion => s.readingRuleExpansion,
    RuleIssue.complexity => s.readingRuleComplexity,
    RuleIssue.stale => s.readingRuleStale,
    RuleIssue.storage => s.readingRuleStorage,
  };
}

Future<bool> confirmRemoval(
  BuildContext context,
  String title,
  String detail, {
  String? action,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(detail),
        scrollable: true,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action ?? context.l10n.remove),
          ),
        ],
      ),
    ) ??
    false;

Future<bool?> configureServer(
  BuildContext context,
  TranslationRepository repository,
  TranslationServer? server,
) async {
  // A changed endpoint also invalidates the reader's previous API-key approval.
  var stale = false;
  final saved = await sheet<bool>(
    context,
    _ServerEditor(
      repository: repository,
      server: server,
      onConflict: () async {
        stale = true;
      },
    ),
  );
  return stale || saved == true;
}

class _ServerEditor extends StatefulWidget {
  const _ServerEditor({
    required this.repository,
    required this.server,
    required this.onConflict,
  });
  final TranslationRepository repository;
  final TranslationServer? server;
  final Future<void> Function() onConflict;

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

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final (urlHint, engineHint) = switch (provider) {
      TranslationProviderKind.libreTranslate => (
        s.readingRuleLibreUrl,
        s.readingRuleLibreHint,
      ),
      TranslationProviderKind.openAiCompatible => (
        s.readingRuleOpenAiUrl,
        s.readingRuleOpenAiHint,
      ),
      TranslationProviderKind.deepL => (
        s.readingRuleDeepLUrl,
        s.readingRuleDeepLHint,
      ),
    };
    final usesModel = provider == TranslationProviderKind.openAiCompatible;
    return _EditorFrame(
      title: s.readingRuleServer,
      isServer: true,
      onConflict: widget.onConflict,
      save: () => widget.repository.setServer(
        TranslationServer.parse(
          address.text,
          source: source.text,
          target: target.text,
          provider: provider,
          model: usesModel ? model.text : '',
          prompt: usesModel ? prompt.text : '',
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
          decoration: InputDecoration(labelText: s.readingRuleEngine),
          items: [
            for (final kind in TranslationProviderKind.values)
              DropdownMenuItem(
                value: kind,
                child: Text(
                  kind.localizedLabel(s),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (value) {
            if (value != null) setState(() => provider = value);
          },
        ),
        Text(engineHint),
        TextField(
          key: const ValueKey('server-url'),
          controller: address,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.url,
          textDirection: TextDirection.ltr,
          textInputAction: TextInputAction.next,
          maxLength: 512,
          decoration: InputDecoration(
            labelText: s.readingRuleUrl,
            hintText: urlHint,
            helperText: s.readingRuleUrlHint,
            helperMaxLines: 5,
            counterText: '',
          ),
        ),
        if (usesModel) ...[
          TextField(
            key: const ValueKey('server-model'),
            controller: model,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.next,
            maxLength: 128,
            decoration: InputDecoration(
              labelText: s.readingRuleModel,
              hintText: s.readingRuleModelExample,
              helperText: s.readingRuleModelHint,
              helperMaxLines: 5,
              counterText: '',
            ),
          ),
          TextField(
            key: const ValueKey('server-prompt'),
            controller: prompt,
            maxLength: 512,
            maxLines: 2,
            decoration: InputDecoration(
              labelText: s.readingRulePrompt,
              hintText: s.readingRulePromptHint,
              counterText: '',
            ),
          ),
        ],
        TextField(
          controller: source,
          autocorrect: false,
          maxLength: 12,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(
            labelText: s.readingRuleFrom,
            helperText: s.readingRuleFromHint,
            helperMaxLines: 4,
            counterText: '',
          ),
        ),
        TextField(
          controller: target,
          autocorrect: false,
          maxLength: 12,
          decoration: InputDecoration(
            labelText: s.readingRuleTo,
            helperText: s.readingRuleToHint,
            helperMaxLines: 4,
            counterText: '',
          ),
        ),
        Text(s.readingRuleApiKeyHint),
      ],
    );
  }
}

class RuleEditor extends StatefulWidget {
  const RuleEditor({
    super.key,
    required this.repository,
    required this.kind,
    required this.bookId,
    required this.revision,
    required this.onConflict,
    this.entry,
  });
  final TranslationRepository repository;
  final RuleKind kind;
  final int? bookId;
  final int revision;
  final Future<void> Function() onConflict;
  final TextRule? entry;

  @override
  State<RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends State<RuleEditor> {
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

  Future<void> _save() => widget.repository.putRule(
    TextRule(
      id: widget.entry?.id ?? '',
      source: source.text,
      target: target.text,
      kind: widget.kind,
      bookId: widget.bookId,
      matchCase: matchCase,
      isRegex: isRegex,
      type: type,
      note: note.text,
      enabled: widget.entry?.enabled ?? true,
    ),
    revision: widget.revision,
  );

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final glossary = widget.kind == RuleKind.glossary;
    final filter = widget.kind == RuleKind.filter;
    final entry = widget.entry;
    return _EditorFrame(
      title: entry == null ? widget.kind.addLabel(s) : widget.kind.editLabel(s),
      save: _save,
      onConflict: widget.onConflict,
      remove: entry == null
          ? null
          : () => widget.repository.removeRule(
              entry.id,
              revision: widget.revision,
            ),
      children: [
        Text(
          widget.bookId == null
              ? s.categoryRuleAllBooks
              : s.readingRuleBookOnly,
        ),
        TextField(
          key: const ValueKey('rule-source'),
          controller: source,
          maxLength: filter && isRegex ? 128 : 256,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(
            labelText: switch (widget.kind) {
              RuleKind.glossary => s.readingRuleTerm,
              RuleKind.replacement => s.readingRuleFind,
              RuleKind.filter => s.readingRulePattern,
            },
            helperText: switch (widget.kind) {
              RuleKind.glossary => null,
              RuleKind.replacement => s.readingRuleLiteral,
              RuleKind.filter => s.readingRuleFilterHint,
            },
            helperMaxLines: 6,
            counterText: '',
          ),
        ),
        if (filter && entry == null)
          Wrap(
            spacing: Space.xs,
            runSpacing: Space.xs,
            children: [
              for (final preset in [
                s.readingRulePresetLatest,
                s.readingRulePresetTranslator,
                s.readingRulePresetEditor,
                s.readingRulePresetSupport,
              ])
                ActionChip(
                  label: Text(preset, overflow: TextOverflow.ellipsis),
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
              labelText: glossary ? s.translation : s.readingRuleReplace,
              helperText: glossary ? null : s.readingRuleReplaceHint,
              helperMaxLines: 5,
              counterText: '',
            ),
          ),
        if (glossary)
          DropdownButtonFormField<TermType>(
            initialValue: type,
            isExpanded: true,
            decoration: InputDecoration(labelText: s.readingRuleCategory),
            items: [
              for (final kind in TermType.values)
                DropdownMenuItem(
                  value: kind,
                  child: Text(
                    kind.label(s),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: (value) => setState(() => type = value ?? type),
          )
        else ...[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(s.readingRuleMatchCase),
            value: matchCase,
            onChanged: (value) => setState(() => matchCase = value),
          ),
          if (filter)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(s.readingRuleRegex),
              subtitle: Text(s.readingRuleRegexHint),
              value: isRegex,
              onChanged: (value) => setState(() => isRegex = value),
            ),
        ],
        TextField(
          controller: note,
          maxLength: 512,
          maxLines: 2,
          decoration: InputDecoration(
            labelText: s.readingRuleNotes,
            counterText: '',
          ),
        ),
      ],
    );
  }
}

class _EditorFrame extends StatefulWidget {
  const _EditorFrame({
    required this.title,
    required this.save,
    required this.remove,
    required this.children,
    required this.onConflict,
    this.isServer = false,
  });
  final String title;
  final Future<void> Function() save;
  final Future<void> Function()? remove;
  final Future<void> Function() onConflict;
  final bool isServer;
  final List<Widget> children;

  @override
  State<_EditorFrame> createState() => _EditorFrameState();
}

class _EditorFrameState extends State<_EditorFrame> {
  bool saving = false;
  RuleIssue? issue;
  bool get conflict => issue == RuleIssue.stale;

  Future<void> _submit({bool remove = false}) async {
    if (saving || conflict) return;
    final s = context.l10n;
    if (remove &&
        !await confirmRemoval(
          context,
          s.readingRuleRemoveTitle,
          s.readingRuleRemoveHint,
        )) {
      return;
    }
    if (!mounted) return;
    FocusScope.of(context).unfocus();
    setState(() {
      issue = null;
      saving = true;
    });
    try {
      await (remove ? widget.remove!() : widget.save());
      if (mounted) Navigator.pop(context, true);
    } on RuleFailure catch (failure) {
      issue = failure.issue;
      // Keep the draft open for copying. Never retry against a newer revision.
      if (mounted && conflict) await widget.onConflict();
    } on FormatException {
      issue = RuleIssue.invalid;
    } catch (_) {
      issue = RuleIssue.storage;
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final message = switch (issue) {
      null => null,
      RuleIssue.stale =>
        widget.isServer
            ? s.readingRuleServerConflict
            : s.readingRuleDraftConflict,
      RuleIssue.invalid when widget.isServer => s.readingRuleServerInvalid,
      final RuleIssue value => value.message(s),
    };
    return PopScope(
      canPop: !saving,
      child: SingleChildScrollView(
        padding: Space.sheet,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.title, style: Theme.of(context).textTheme.titleLarge),
            for (final field in widget.children) ...[
              const SizedBox(height: Space.lg),
              IgnorePointer(ignoring: saving, child: field),
            ],
            if (message != null) ...[
              const SizedBox(height: Space.md),
              Semantics(
                liveRegion: true,
                child: Text(
                  message,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ],
            const SizedBox(height: Space.lg),
            if (saving) const LinearProgressIndicator(),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: Space.sm,
              runSpacing: Space.xs,
              children: [
                if (conflict)
                  FilledButton(
                    onPressed: saving ? null : () => Navigator.pop(context),
                    child: Text(
                      widget.isServer ? s.close : s.readingRuleReviewRules,
                    ),
                  )
                else ...[
                  if (widget.remove != null)
                    TextButton(
                      onPressed: saving ? null : () => _submit(remove: true),
                      child: Text(s.delete),
                    ),
                  TextButton(
                    onPressed: saving ? null : () => Navigator.pop(context),
                    child: Text(s.cancel),
                  ),
                  FilledButton(
                    onPressed: saving ? null : () => _submit(),
                    child: Text(s.save),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
