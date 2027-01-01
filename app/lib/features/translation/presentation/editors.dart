import 'dart:async' show unawaited;
import 'dart:convert' show utf8;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show TextInputFormatter;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../plugins/plugin_scope.dart';
import '../../plugins/presentation/plugin_preset_picker.dart';
import '../../security/security_controller.dart' show SecurityScope;
import '../device_translation.dart';
import '../domain/reading_rules.dart';
import '../domain/translation_keys.dart';
import '../domain/translation_service.dart';
import '../domain/translation_settings.dart';
import 'tuning_controls.dart';
import 'translation_messages.dart';

part 'cleanup_preview.dart';
part 'device_models.dart';
part 'model_picker.dart';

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
    TranslationProviderKind.ollama => s.tuningOllama,
    TranslationProviderKind.openAi => s.providerOpenAi,
    TranslationProviderKind.openRouter => s.providerRouter,
    TranslationProviderKind.deepSeek => s.providerDeepSeek,
    TranslationProviderKind.nvidia => s.providerNvidia,
    TranslationProviderKind.claude => s.providerClaude,
    TranslationProviderKind.gemini => s.providerGemini,
    TranslationProviderKind.googleTranslate => s.providerGoogle,
    TranslationProviderKind.huggingFace => s.providerHelsinki,
    TranslationProviderKind.mlKit => s.deviceTranslation,
    TranslationProviderKind.geminiNano => s.deviceNano,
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
    RuleIssue.unsupported => s.readingRuleBatchUpgrade,
    RuleIssue.storage => s.readingRuleStorage,
  };
}

/// An unsaved provider or language selection from the reader. A change to
/// the underlying preferences while the editor is open invalidates the draft.
typedef TranslationChoice = ({
  TranslationProviderKind provider,
  String source,
  String target,
  bool Function() current,
});

Future<bool?> configureServer(
  BuildContext context,
  TranslationRepository repository,
  TranslationServer? server, {
  Map<TranslationProviderKind, SavedTranslationModel> savedModels = const {},
  TranslationChoice? choice,
}) async {
  // A changed endpoint also invalidates the reader's previous API-key approval.
  var stale = false;
  final saved = await sheet<bool>(
    context,
    TranslationServerEditor(
      repository: repository,
      server: server,
      savedModels: savedModels,
      choice: choice,
      onConflict: () async {
        stale = true;
      },
    ),
    enableDrag: false,
  );
  return stale || saved == true;
}

typedef SuitePanels = ({
  Widget actions,
  Widget glossary,
  Widget cleanup,
  VoidCallback refresh,
});

class TranslationServerEditor extends StatefulWidget {
  const TranslationServerEditor({
    super.key,
    this.panels,
    this.choice,
    this.savedModels = const {},
    required this.repository,
    required this.server,
    this.onConflict,
  });
  final TranslationRepository repository;
  final TranslationServer? server;
  final TranslationChoice? choice;
  final Map<TranslationProviderKind, SavedTranslationModel> savedModels;
  final SuitePanels? panels;
  final Future<void> Function()? onConflict;

  @override
  State<TranslationServerEditor> createState() => _ServerEditorState();
}

class _ServerEditorState extends State<TranslationServerEditor> {
  late TranslationProviderKind provider =
      widget.server?.provider ??
      (widget.panels == null
          ? TranslationProviderKind.libreTranslate
          : TranslationProviderKind.googleTranslate);
  late final tuning = ValueNotifier(
    widget.server?.tuning ??
        (widget.server == null
            ? const TranslationTuning()
            : const TranslationTuning(delayMs: 0, preserveNovelStyle: false)),
  );
  late final Object? _openedServer;

  Object? _tuningValues(TranslationTuning? value) => value == null
      ? null
      : (
          value.contextTokens,
          value.paragraphs,
          value.delayMs,
          value.style,
          value.tone,
          value.preserveNovelStyle,
          value.hideBatchWarning,
        );

  Object? _serverValues(TranslationServer? value) => value == null
      ? null
      : (
          value.provider,
          value.endpoint,
          value.model,
          value.prompt,
          value.source,
          value.target,
          _tuningValues(value.tuning),
        );
  late final address = TextEditingController(
    text: provider.fixed || provider == TranslationProviderKind.huggingFace
        ? widget.server?.origin ?? provider.address
        : widget.server?.endpoint,
  );
  InstalledPlugin? _preset;
  late TranslationProviderKind _manualProvider;
  final _limits = <TranslationProviderKind, ({int tokens, int paragraphs})>{};
  final _drafts =
      <
        (TranslationProviderKind, String?, int?, String?),
        (String, String, String)
      >{};
  final _keyDrafts = <TranslationProviderKind, String>{};
  final _loadedKeys = <TranslationProviderKind, String>{};
  final apiKey = TextEditingController();
  bool _obscureApiKey = true;
  int _keyLoadSeq = 0;

  (TranslationProviderKind, String?, int?, String?) get _draftKey =>
      (provider, _preset?.id, _preset?.version, _preset?.sha256);

  bool _acceptsApiKey(TranslationProviderKind kind) =>
      !kIsWeb &&
      !kind.onDevice &&
      kind != TranslationProviderKind.googleTranslate;

  @override
  void initState() {
    super.initState();
    _openedServer = _serverValues(widget.server);
    if (widget.choice case final choice?) {
      if (choice.provider != provider) _select(choice.provider);
      source.text = choice.source;
      target.text = choice.target;
    }
    unawaited(_loadApiKey(provider));
  }

  Future<void> _loadApiKey(TranslationProviderKind kind) async {
    if (!_acceptsApiKey(kind)) {
      apiKey.text = '';
      return;
    }
    if (_keyDrafts.containsKey(kind)) {
      apiKey.text = _keyDrafts[kind]!;
      return;
    }
    final seq = ++_keyLoadSeq;
    final saved = (await TranslationKeys.load(kind)) ?? '';
    if (!mounted || seq != _keyLoadSeq || provider != kind) return;
    _loadedKeys[kind] = saved;
    if (!_keyDrafts.containsKey(kind) && apiKey.text != saved) {
      setState(() => apiKey.text = saved);
    }
  }

  void _switch(TranslationProviderKind? value) {
    if (value == null || (value == provider && _preset == null)) return;
    setState(() => _select(value));
  }

  void _select(TranslationProviderKind value, {InstalledPlugin? plugin}) {
    // Presets have their own instructions, but request limits belong to the
    // provider. Keep only the two limits here so shared tuning stays live.
    _drafts[_draftKey] = (address.text, model.text, prompt.text);
    if (_acceptsApiKey(provider) &&
        apiKey.text != (_loadedKeys[provider] ?? '')) {
      _keyDrafts[provider] = apiKey.text;
    }
    final previousProvider = provider;
    final current = tuning.value;
    if (!provider.onDevice) {
      _limits[provider] = (
        tokens: current.contextTokens,
        paragraphs: current.paragraphs,
      );
    }
    if (_preset == null) _manualProvider = provider;
    provider = value;
    _preset = plugin;
    final previous = _drafts[_draftKey];
    final preset = plugin?.translation;
    final saved = preset == null ? widget.savedModels[value] : null;
    final savedAddress =
        value.fixed || value == TranslationProviderKind.huggingFace
        ? saved?.origin
        : saved?.endpoint;
    address.text =
        previous?.$1 ?? preset?.endpoint ?? savedAddress ?? value.address;
    model.text =
        previous?.$2 ??
        preset?.model ??
        saved?.model ??
        value.presets.firstOrNull ??
        '';
    // Do not implicitly send another provider's custom instructions.
    prompt.text = previous?.$3 ?? '';
    if (value != previousProvider && !value.onDevice) {
      final draft = _limits[value];
      final stored = widget.savedModels[value];
      tuning.value = current.withLimits(
        contextTokens: draft?.tokens ?? stored?.contextTokens ?? 0,
        paragraphs: draft?.paragraphs ?? stored?.paragraphs ?? 0,
      );
    }
    if (value != previousProvider) {
      apiKey.text = _keyDrafts[value] ?? _loadedKeys[value] ?? '';
      unawaited(_loadApiKey(value));
    }
  }

  Future<void> _saveServer(TranslationServer? next) async {
    if (widget.choice?.current() == false ||
        _openedServer != _serverValues(widget.server)) {
      throw const RuleFailure(RuleIssue.stale);
    }
    await widget.repository.setServer(next);
    if (next != null && _acceptsApiKey(next.provider)) {
      final trimmed = apiKey.text.trim();
      await TranslationKeys.save(next.provider, trimmed);
      _loadedKeys[next.provider] = trimmed;
      _keyDrafts.remove(next.provider);
    }
  }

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
    tuning.dispose();
    address.dispose();
    apiKey.dispose();
    model.dispose();
    prompt.dispose();
    source.dispose();
    target.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final local = provider.onDevice;
    final installed = PluginScope.enabledOf(context)
        .where((plugin) => plugin.translation != null)
        .toList(growable: false);
    final (urlHint, engineHint) = switch (provider) {
      TranslationProviderKind.libreTranslate => (
        s.readingRuleLibreUrl,
        s.readingRuleLibreHint,
      ),
      TranslationProviderKind.openAiCompatible => (
        s.readingRuleOpenAiUrl,
        s.readingRuleOpenAiHint,
      ),
      TranslationProviderKind.ollama => (
        'http://127.0.0.1:11434',
        s.tuningOllamaHint,
      ),
      TranslationProviderKind.deepL => (
        s.readingRuleDeepLUrl,
        s.readingRuleDeepLHint,
      ),
      TranslationProviderKind.googleTranslate => (
        provider.address,
        s.providerGoogleHint,
      ),
      TranslationProviderKind.huggingFace => (
        provider.address,
        s.providerHelsinkiHint,
      ),
      TranslationProviderKind.mlKit => (
        '',
        DeviceTranslation.supported ? s.deviceLocal : s.deviceUnsupported,
      ),
      TranslationProviderKind.geminiNano => (
        '',
        DeviceTranslation.supported ? s.deviceNanoHint : s.deviceUnsupported,
      ),
      _ => (provider.address, s.providerCloudHint),
    };
    final usesModel = provider.usesModel;
    final styleFields = <Widget>[
      if (local)
        Text(s.deviceLocal)
      else ...[
        if (usesModel)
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
        // A distant tab may be evicted. Read the current draft when the
        // controls mount again, without rebuilding every tab on slider drags.
        Builder(
          key: ValueKey(_draftKey),
          builder: (_) => TranslationTuningControls(
            key: const ValueKey('server-tuning'),
            initial: tuning.value,
            usesModel: usesModel,
            onChanged: (value) => tuning.value = value,
          ),
        ),
      ],
    ];
    return _EditorFrame(
      panels: widget.panels,
      inputs: [address, apiKey, model, prompt, source, target, tuning],
      snapshot: () => (
        _draftKey,
        address.text,
        apiKey.text.trim() == (_loadedKeys[provider] ?? '')
            ? null
            : apiKey.text,
        model.text,
        prompt.text,
        source.text,
        target.text,
        _tuningValues(tuning.value),
      ),
      stale: _openedServer != _serverValues(widget.server),
      styleFields: styleFields,
      title: widget.panels == null ? s.readingRuleServer : s.suiteModel,
      isServer: true,
      onConflict: widget.onConflict,
      save: () => _saveServer(
        TranslationServer(
          address.text,
          source: source.text,
          target: target.text,
          provider: provider,
          model: usesModel ? model.text : '',
          prompt: usesModel ? prompt.text : '',
          tuning: local ? null : tuning.value,
        ),
      ),
      remove: widget.server == null || widget.choice != null
          ? null
          : () => _saveServer(null),
      children: [
        if (widget.panels != null)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final kind in const [
                  TranslationProviderKind.mlKit,
                  TranslationProviderKind.geminiNano,
                  TranslationProviderKind.googleTranslate,
                  TranslationProviderKind.gemini,
                  TranslationProviderKind.claude,
                  TranslationProviderKind.openAi,
                  TranslationProviderKind.deepSeek,
                  TranslationProviderKind.openRouter,
                  TranslationProviderKind.nvidia,
                  TranslationProviderKind.ollama,
                  TranslationProviderKind.libreTranslate,
                  TranslationProviderKind.huggingFace,
                  TranslationProviderKind.openAiCompatible,
                  TranslationProviderKind.deepL,
                ])
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: Space.sm),
                    child: ChoiceChip(
                      key: ValueKey(kind),
                      label: Text(kind.localizedLabel(s)),
                      selected: provider == kind,
                      onSelected: (_) {
                        if (kind.onDevice && !DeviceTranslation.supported) {
                          notify(context, s.deviceUnsupported);
                        } else {
                          _switch(kind);
                        }
                      },
                    ),
                  ),
              ],
            ),
          )
        else
          DropdownButtonFormField<TranslationProviderKind>(
            key: const ValueKey('server-provider'),
            initialValue: provider,
            isExpanded: true,
            decoration: InputDecoration(labelText: s.readingRuleEngine),
            items: [
              for (final kind in TranslationProviderKind.values)
                DropdownMenuItem(
                  value: kind,
                  enabled: !kind.onDevice || DeviceTranslation.supported,
                  child: Text(
                    kind.onDevice && !DeviceTranslation.supported
                        ? s.deviceUnsupported
                        : kind.localizedLabel(s),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: _switch,
          ),
        if (installed.isNotEmpty || _preset != null)
          PluginPresetPicker(
            presets: installed,
            selected: _preset,
            onSelected: (plugin) => setState(
              () => _select(plugin.translation!.provider, plugin: plugin),
            ),
            onReset: _preset == null ? null : () => _switch(_manualProvider),
          ),
        Text(engineHint),
        if (!local)
          TextField(
            key: const ValueKey('server-url'),
            controller: address,
            readOnly: provider.fixed,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.url,
            textDirection: TextDirection.ltr,
            textInputAction: TextInputAction.next,
            maxLength: 512,
            decoration: InputDecoration(
              labelText: s.readingRuleUrl,
              hintText: urlHint,
              helperText: provider.fixed
                  ? null
                  : provider == TranslationProviderKind.ollama
                  ? s.tuningOllamaAddress
                  : s.readingRuleUrlHint,
              helperMaxLines: 5,
              counterText: '',
            ),
          ),
        if (usesModel) ...[
          if (provider.presets.isNotEmpty)
            Wrap(
              spacing: Space.sm,
              children: [
                for (final preset in provider.presets)
                  ActionChip(
                    label: Text(preset),
                    onPressed: () => model.text = preset,
                  ),
              ],
            ),
          TextField(
            key: const ValueKey('server-model'),
            controller: model,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.next,
            maxLength: 128,
            decoration: InputDecoration(
              labelText: s.readingRuleModel,
              hintText:
                  provider.presets.firstOrNull ?? s.readingRuleModelExample,
              helperText: s.readingRuleModelHint,
              helperMaxLines: 5,
              counterText: '',
            ),
          ),
          if (widget.repository case final TranslationModelCatalog catalog)
            _ModelPicker(
              key: ValueKey(('catalog', provider)),
              catalog: catalog,
              provider: provider,
              address: address,
              model: model,
              apiKey: apiKey,
            ),
        ],
        if (_acceptsApiKey(provider))
          ListenableBuilder(
            listenable: apiKey,
            builder: (context, _) => TextField(
              key: const ValueKey('server-api-key'),
              controller: apiKey,
              obscureText: _obscureApiKey,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              autofillHints: null,
              textDirection: TextDirection.ltr,
              textInputAction: TextInputAction.next,
              maxLength: 512,
              onChanged: (value) => _keyDrafts[provider] = value,
              decoration: InputDecoration(
                labelText: provider.requiresKey
                    ? s.modelsKey
                    : s.translationApiKey,
                helperText: s.translationSavedKeyHint,
                helperMaxLines: 4,
                counterText: '',
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (apiKey.text.isNotEmpty)
                      IconButton(
                        tooltip: s.clear,
                        icon: const Icon(Icons.clear_rounded),
                        onPressed: () {
                          apiKey.clear();
                          _keyDrafts[provider] = '';
                        },
                      ),
                    IconButton(
                      tooltip: _obscureApiKey ? s.translationApiKey : s.hide,
                      icon: Icon(
                        _obscureApiKey
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                      ),
                      onPressed: () =>
                          setState(() => _obscureApiKey = !_obscureApiKey),
                    ),
                  ],
                ),
              ),
            ),
          )
        else if (!local &&
            provider != TranslationProviderKind.googleTranslate &&
            kIsWeb)
          Text(s.providerNativeKeys),
        TextField(
          controller: source,
          autocorrect: false,
          enableSuggestions: false,
          textDirection: TextDirection.ltr,
          maxLength: 12,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(
            labelText: s.readingRuleFrom,
            suffixIcon: ListenableBuilder(
              listenable: Listenable.merge([source, target]),
              builder: (context, _) {
                final from = source.text.trim().toLowerCase();
                final to = target.text.trim().toLowerCase();
                final canSwap =
                    from.isNotEmpty &&
                    to.isNotEmpty &&
                    from != 'auto' &&
                    to != 'auto' &&
                    from != to;
                return IconButton(
                  tooltip: s.languageFlowSwapLanguages,
                  icon: const Icon(Icons.swap_vert),
                  onPressed: canSwap
                      ? () {
                          final previous = source.text;
                          source.text = target.text;
                          target.text = previous;
                        }
                      : null,
                );
              },
            ),
            helperText: local || provider == TranslationProviderKind.huggingFace
                ? s.devicePairHint
                : s.readingRuleFromHint,
            helperMaxLines: 4,
            counterText: '',
          ),
        ),
        TextField(
          controller: target,
          autocorrect: false,
          enableSuggestions: false,
          textDirection: TextDirection.ltr,
          maxLength: 12,
          decoration: InputDecoration(
            labelText: s.readingRuleTo,
            helperText: local || provider == TranslationProviderKind.huggingFace
                ? s.devicePairHint
                : s.readingRuleToHint,
            helperMaxLines: 4,
            counterText: '',
          ),
        ),
        if (local) ...[
          if (DeviceTranslation.supported)
            _DeviceModels(
              key: ValueKey(provider),
              nano: provider == TranslationProviderKind.geminiNano,
              source: source,
              target: target,
            ),
        ] else if (widget.panels == null)
          ...styleFields
        else
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.tune),
            title: Text(s.suiteStyle),
            subtitle: ValueListenableBuilder<TranslationTuning>(
              valueListenable: tuning,
              builder: (_, value, _) =>
                  Text(translationLimitsLabel(s, provider, tuning: value)),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => DefaultTabController.of(context).animateTo(1),
          ),
      ],
    );
  }
}

/// Start a new book-only rule from the original reader selection. The
/// selection is never used as the identity of an existing glossary entry.
Future<void> showGlossaryDraft(
  BuildContext context, {
  required TranslationRepository repository,
  required int bookId,
  required String bookTitle,
  required String term,
  required bool Function() current,
}) async {
  if (!context.mounted || !current()) return;
  final route = ModalRoute.of(context);
  if (route == null || !route.isCurrent) return;
  final security = SecurityScope.maybeOf(context);
  final session = security?.coverSession;
  final reading = ReadingScope.maybeOf(context);
  bool restricted() =>
      security?.sealed == true ||
      security?.session.adultLocked == true ||
      reading?.incognito == true;
  if (restricted()) {
    notify(context, context.l10n.catalogTextPrivacy);
    return;
  }
  if (term.length > 256 ||
      term.trim().isEmpty ||
      term.contains('\n') ||
      term.contains('\r') ||
      term.contains('\u000b') ||
      term.contains('\f') ||
      term.contains('\u0085') ||
      term.contains('\u2028') ||
      term.contains('\u2029')) {
    final s = context.l10n;
    notify(
      context,
      term.length > 256 ? s.readingRuleTooLong : s.readingRuleInvalid,
    );
    return;
  }

  // The reader is covered while the sheet and its conflict review are open.
  // Only presenting the sheet or reporting a result requires the top route.
  bool active() =>
      context.mounted &&
      route.isActive &&
      current() &&
      !restricted() &&
      security?.coverSession == session &&
      identical(
        context.getInheritedWidgetOfExactType<SecurityScope>()?.notifier,
        security,
      ) &&
      identical(
        context.getInheritedWidgetOfExactType<ReadingScope>()?.notifier,
        reading,
      );

  ReadingRules? rules;
  Future<void> reload() async {
    if (!active()) return;
    try {
      final latest = (await repository.load()).rules;
      if (active()) rules = latest;
    } catch (_) {
      rules = null;
    }
  }

  await reload();
  if (!context.mounted || !active() || !route.isCurrent) return;
  final opened = rules;
  if (opened == null) {
    notify(context, context.l10n.readingRuleLoadFailed);
    return;
  }
  final saved = await sheet<bool>(
    context,
    RuleDraftGuard(
      current: active,
      child: RuleEditor(
        repository: repository,
        kind: RuleKind.glossary,
        bookId: bookId,
        bookTitle: bookTitle,
        initialSource: term,
        revision: opened.revision,
        currentRules: () => active() ? rules : null,
        onConflict: reload,
      ),
    ),
    enableDrag: false,
  );
  if (context.mounted && saved == true && active() && route.isCurrent) {
    notify(context, context.l10n.savedTranslationSaved);
  }
}

// A preview, book picker or conflict review can cover the rule editor.
// Remove only the routes carrying this draft when the reader locks.
class RuleDraftGuard extends StatefulWidget {
  const RuleDraftGuard({super.key, required this.child, this.current});
  final Widget child;
  final bool Function()? current;

  @override
  State<RuleDraftGuard> createState() => _RuleDraftGuardState();
}

class _RuleDraftGuardState extends State<RuleDraftGuard> {
  bool _expired = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_expired) return;
    final security = SecurityScope.maybeOf(context);
    final route = ModalRoute.of(context);
    final private =
        widget.current != null &&
        ReadingScope.maybeOf(context)?.incognito == true;
    if (security?.session.locked != true &&
        !private &&
        widget.current?.call() != false) {
      return;
    }
    _expired = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
  }

  @override
  Widget build(BuildContext context) =>
      _expired ? const SizedBox.shrink() : widget.child;
}

class RuleEditor extends StatefulWidget {
  const RuleEditor({
    super.key,
    required this.repository,
    required this.kind,
    required this.bookId,
    required this.revision,
    required this.onConflict,
    this.currentRules,
    this.onSaved,
    this.entry,
    this.initialSource,
    this.copyFrom,
    this.copyBook,
    this.pickBook,
    this.bookTitle,
    this.sample = '',
    this.onSample,
  }) : assert(entry == null || copyFrom == null),
       assert(
         initialSource == null ||
             kind == RuleKind.glossary &&
                 bookId != null &&
                 entry == null &&
                 copyFrom == null,
       );
  final TranslationRepository repository;
  final RuleKind kind;
  final int? bookId;
  final int revision;
  final Future<void> Function() onConflict;
  final ReadingRules? Function()? currentRules;
  final void Function(TextRule draft, int revision)? onSaved;
  final TextRule? entry;
  final String? initialSource;
  final TextRule? copyFrom;
  final ({int id, String? title})? copyBook;
  final Future<RuleBook?> Function(BuildContext, int?)? pickBook;
  final String? bookTitle;
  final String sample;
  final ValueChanged<String>? onSample;

  @override
  State<RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends State<RuleEditor> {
  // Only an edit has a stored identity, delete action and saved baseline.
  late final _seed = widget.entry ?? widget.copyFrom;
  late int? _bookId = widget.bookId;
  late String? _bookTitle = widget.bookTitle;
  late String _sample = widget.sample;
  late TextRule? _savedRule = widget.entry;
  late int _revision = widget.revision;
  late bool _enabled = _seed?.enabled ?? true;
  bool _sampleEdited = false;
  late final source = TextEditingController(
    text: _seed?.source ?? widget.initialSource,
  );
  late final target = TextEditingController(text: _seed?.target);
  late final note = TextEditingController(text: _seed?.note);
  late bool matchCase = _seed?.matchCase ?? false;
  late bool isRegex = _seed?.isRegex ?? false;
  late TermType type = _seed?.type ?? TermType.custom;

  void _destination(int? id, String? title) {
    if (widget.copyFrom == null ||
        _bookId == id ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    setState(() {
      _bookId = id;
      _bookTitle = title;
    });
  }

  Future<void> _chooseBook() async {
    final pick = widget.pickBook;
    if (pick == null || ModalRoute.isCurrentOf(context) != true) return;
    FocusScope.of(context).unfocus();
    final book = await pick(context, _bookId);
    if (mounted && book != null) _destination(book.id, book.title);
  }

  @override
  void dispose() {
    source.dispose();
    target.dispose();
    note.dispose();
    super.dispose();
  }

  TextRule _draft() => TextRule(
    id: widget.entry?.id ?? '',
    source: source.text,
    target: target.text,
    kind: widget.kind,
    bookId: _bookId,
    matchCase: matchCase,
    isRegex: isRegex,
    type: type,
    note: note.text,
    enabled: _enabled,
  );

  int _checkedRevision() {
    if (SecurityScope.maybeOf(context)?.sealed == true) {
      throw const RuleFailure(RuleIssue.stale);
    }
    if (widget.currentRules != null &&
        widget.currentRules!()?.revision != _revision) {
      throw const RuleFailure(RuleIssue.stale);
    }
    return _revision;
  }

  Future<void> _save() async {
    final draft = _draft();
    final revision = _checkedRevision();
    final onSaved = widget.onSaved;
    await widget.repository.putRule(draft, revision: revision);
    onSaved?.call(draft, revision);
  }

  String _describe(AppStrings s, TextRule rule) => [
    s.communityPair(switch (rule.kind) {
      RuleKind.glossary => s.readingRuleTerm,
      RuleKind.replacement => s.readingRuleFind,
      RuleKind.filter => s.readingRulePattern,
    }, rule.source),
    if (rule.kind == RuleKind.filter)
      s.readingRuleRemoveLines
    else if (rule.target.isEmpty)
      s.readingRuleRemoveMatches
    else
      s.communityPair(
        rule.kind == RuleKind.glossary ? s.translation : s.readingRuleReplace,
        rule.target,
      ),
    if (rule.kind == RuleKind.glossary) rule.type.label(s),
    if (rule.matchCase) s.readingRuleMatchCase,
    if (rule.isRegex) s.readingRuleRegex,
    rule.enabled ? s.enabled : s.disabled,
    if (rule.note.isNotEmpty) s.communityPair(s.readingRuleNotes, rule.note),
  ].join('\n');

  Future<bool> _reviewIssue(RuleIssue issue) async {
    final stale = issue == RuleIssue.stale;
    final read = widget.currentRules!;
    final loaded = read();
    if (loaded == null || stale && loaded.revision == _revision) {
      await widget.onConflict();
    }
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return false;
    final s = context.l10n;
    final latest = read();
    if (latest == null || stale && latest.revision <= _revision) {
      notify(context, s.readingRuleReloadFailed);
      return false;
    }
    final draft = _draft();
    // Rust reports duplicate without a conflicting ID. Show same-text
    // candidates in this list, without treating any one as the edit target.
    final sourceText = draft.source.toLowerCase();
    final matches = latest.entries.where(
      (rule) =>
          rule.kind == draft.kind &&
          rule.bookId == draft.bookId &&
          (stale
              ? rule.id == draft.id
              : rule.id != draft.id && rule.source.toLowerCase() == sourceText),
    );
    final current = stale ? matches.firstOrNull : null;
    final missing = stale && widget.entry != null && current == null;
    final proposed = current != null && current.enabled != draft.enabled
        ? draft.toggle()
        : draft;
    final resume = await showDialog<bool>(
      context: context,
      builder: (dialog) {
        final labels = dialog.l10n;
        return RuleDraftGuard(
          current: widget.initialSource == null ? null : () => read() != null,
          child: AlertDialog(
            scrollable: true,
            title: Text(labels.readingRuleReviewRules),
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _bookId == null
                      ? labels.libraryCareGlobalRules
                      : _bookTitle ?? labels.readingRuleBook(_bookId!),
                ),
                if (missing)
                  Text(labels.libraryCareRuleRemoved)
                else if (stale)
                  Text(labels.libraryCareRuleResumeHint)
                else
                  Text(labels.readingRuleDuplicate),
                for (final rule in matches) ...[
                  const Divider(),
                  Text(
                    labels.libraryCareSavedRule,
                    style: Theme.of(dialog).textTheme.titleSmall,
                  ),
                  SelectableText(_describe(labels, rule)),
                ],
                const Divider(),
                Text(
                  labels.libraryCareRuleDraft,
                  style: Theme.of(dialog).textTheme.titleSmall,
                ),
                SelectableText(_describe(labels, proposed)),
              ],
            ),
            actions: [
              TextButton(
                autofocus: true,
                onPressed: () => Navigator.pop(dialog, false),
                child: Text(labels.close),
              ),
              if (stale && !missing)
                FilledButton(
                  onPressed: () => Navigator.pop(dialog, true),
                  child: Text(labels.libraryCareResumeRule),
                ),
            ],
          ),
        );
      },
    );
    if (!mounted ||
        resume != true ||
        ModalRoute.isCurrentOf(context) != true ||
        read()?.revision != latest.revision) {
      return false;
    }
    // Only the explicit Save action may submit this draft. Preserve the
    // current enabled flag, which is controlled outside the editor.
    setState(() {
      _revision = latest.revision;
      _enabled = proposed.enabled;
      _savedRule = current;
    });
    return true;
  }

  Future<void> _presets(RuleTools tools) async {
    final preset = await sheet<TextRule>(
      context,
      _CleanupPresets(tools: tools),
    );
    if (!mounted || preset == null || ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    await _replacePattern(
      preset.source,
      regex: preset.isRegex,
      sensitive: preset.matchCase,
    );
  }

  Future<void> _replacePattern(
    String pattern, {
    required bool regex,
    required bool sensitive,
  }) async {
    if (source.text == pattern && regex == isRegex && sensitive == matchCase) {
      return;
    }
    if (source.text.isNotEmpty) {
      final s = context.l10n;
      final approved = await confirmReaderAction(
        context,
        s.cleanupReplace,
        s.cleanupReplaceHint,
        action: s.apply,
      );
      if (!mounted || !approved || ModalRoute.isCurrentOf(context) != true) {
        return;
      }
    }
    setState(() {
      source.text = pattern;
      matchCase = sensitive;
      isRegex = regex;
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final glossary = widget.kind == RuleKind.glossary;
    final filter = widget.kind == RuleKind.filter;
    final entry = widget.entry;
    final copying = widget.copyFrom != null;
    final originalBook = widget.bookId ?? widget.copyBook?.id;
    final originalTitle = widget.bookId == null
        ? widget.copyBook?.title
        : widget.bookTitle;
    final canChoose =
        copying && (originalBook != null || widget.pickBook != null);
    return _EditorFrame(
      title: copying
          ? s.libraryCareCopyRule
          : entry == null
          ? widget.kind.addLabel(s)
          : widget.kind.editLabel(s),
      inputs: [source, target, note],
      snapshot: () => (
        source.text,
        target.text,
        note.text,
        matchCase,
        isRegex,
        type,
        _bookId,
        copying,
      ),
      // Resuming after a conflict changes the saved baseline, not the draft.
      // Closing after reverting to the old values may still lose a change.
      ruleBaseline: () => (
        _savedRule?.source ?? '',
        _savedRule?.target ?? '',
        _savedRule?.note ?? '',
        _savedRule?.matchCase ?? false,
        _savedRule?.isRegex ?? false,
        _savedRule?.type ?? TermType.custom,
        widget.bookId,
        false,
      ),
      save: _save,
      onConflict: widget.onConflict,
      reviewRule: widget.currentRules == null ? null : _reviewIssue,
      remove: entry == null
          ? null
          : () => widget.repository.removeRule(
              entry.id,
              revision: _checkedRevision(),
            ),
      children: [
        if (copying) ...[
          Text(s.libraryCareCopyRuleHint),
          if (!_enabled) Text(s.libraryCareDraftSkipped),
          if (canChoose)
            Wrap(
              spacing: Space.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ChoiceChip(
                  label: Text(s.categoryRuleAllBooks),
                  selected: _bookId == null,
                  onSelected: (_) => _destination(null, null),
                ),
                if (originalBook != null)
                  ChoiceChip(
                    label: MetadataLabel(
                      originalTitle ?? s.readingRuleBook(originalBook),
                      maxLines: 2,
                    ),
                    selected: _bookId == originalBook,
                    onSelected: (_) =>
                        _destination(originalBook, originalTitle),
                  ),
                if (widget.pickBook != null)
                  ActionChip(
                    avatar: const Icon(Icons.menu_book_outlined),
                    label: Text(s.cleanupBooks),
                    onPressed: _chooseBook,
                  ),
              ],
            ),
        ],
        if (!canChoose || _bookId != null && _bookId != originalBook) ...[
          Text(
            _bookId == null ? s.categoryRuleAllBooks : s.readingRuleBookOnly,
          ),
          if (_bookId case final bookId?)
            MetadataLabel(_bookTitle ?? s.readingRuleBook(bookId), maxLines: 3),
        ],
        TextField(
          key: const ValueKey('rule-source'),
          controller: source,
          autocorrect: false,
          enableSuggestions: !isRegex,
          enableIMEPersonalizedLearning: false,
          maxLength: isRegex ? 128 : 256,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(
            labelText: switch (widget.kind) {
              RuleKind.glossary => s.readingRuleTerm,
              RuleKind.replacement => s.readingRuleFind,
              RuleKind.filter => s.readingRulePattern,
            },
            helperText: switch (widget.kind) {
              RuleKind.glossary => null,
              RuleKind.replacement =>
                isRegex ? s.cleanupRegex : s.readingRuleLiteral,
              RuleKind.filter => s.readingRuleFilterHint,
            },
            helperMaxLines: 6,
            counterText: '',
          ),
        ),
        if ((filter, widget.repository) case (true, final RuleTools tools))
          OutlinedButton.icon(
            icon: const Icon(Icons.auto_fix_high_outlined),
            label: Text(s.cleanupPresets),
            onPressed: () => _presets(tools),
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
                  onPressed: () => _replacePattern(
                    preset,
                    regex: false,
                    sensitive: matchCase,
                  ),
                ),
            ],
          ),
        if (!filter)
          TextField(
            key: const ValueKey('rule-target'),
            controller: target,
            autocorrect: false,
            enableIMEPersonalizedLearning: false,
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
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(s.readingRuleRegex),
            subtitle: Text(filter ? s.readingRuleRegexHint : s.cleanupRegex),
            value: isRegex,
            onChanged: (value) => setState(() => isRegex = value),
          ),
        ],
        if (widget.repository case final RuleTools tools)
          OutlinedButton.icon(
            icon: const Icon(Icons.preview_outlined),
            label: Text(s.cleanupPreview),
            onPressed: () {
              if (widget.initialSource != null &&
                  widget.currentRules?.call() == null) {
                return;
              }
              showRulePreview(
                context,
                tools,
                _draft(),
                revision: _revision,
                bookTitle: _bookTitle,
                startInContext: _enabled && entry != null,
                sample: _sample.isEmpty && !_sampleEdited && !isRegex
                    ? source.text
                    : _sample,
                onSample: (text) {
                  _sampleEdited = true;
                  _sample = text;
                  widget.onSample?.call(text);
                },
              );
            },
          ),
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
    required this.inputs,
    required this.snapshot,
    this.ruleBaseline,
    this.stale = false,
    required this.save,
    required this.remove,
    required this.children,
    required this.onConflict,
    this.reviewRule,
    this.isServer = false,
    this.panels,
    this.styleFields = const [],
  });
  final String title;
  final List<Listenable> inputs;
  final Object Function() snapshot;
  final Object Function()? ruleBaseline;
  final bool stale;
  final Future<void> Function() save;
  final Future<void> Function()? remove;
  final Future<void> Function()? onConflict;
  final Future<bool> Function(RuleIssue)? reviewRule;
  final bool isServer;
  final SuitePanels? panels;
  final List<Widget> styleFields;
  final List<Widget> children;

  @override
  State<_EditorFrame> createState() => _EditorFrameState();
}

class _EditorFrameState extends State<_EditorFrame> {
  bool saving = false;
  RuleIssue? issue;
  Object? _duplicateDraft;
  bool get conflict => widget.stale || issue == RuleIssue.stale;
  late Object _opened;
  late final Listenable _inputs;
  bool _dirty = false;
  bool _confirming = false;
  Object get _baseline => widget.ruleBaseline?.call() ?? _opened;

  @override
  void initState() {
    super.initState();
    _opened = widget.snapshot();
    _inputs = Listenable.merge(widget.inputs)..addListener(_edited);
  }

  @override
  void didUpdateWidget(_EditorFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Chips and switches rebuild the parent, text and sliders notify directly.
    _dirty = widget.snapshot() != _baseline;
    if (issue == RuleIssue.duplicate && widget.snapshot() != _duplicateDraft) {
      issue = null;
    }
  }

  void _edited() {
    final changed = widget.snapshot() != _baseline;
    final clear =
        issue == RuleIssue.duplicate && widget.snapshot() != _duplicateDraft;
    if (_dirty != changed || clear) {
      setState(() {
        _dirty = changed;
        if (clear) issue = null;
      });
    }
  }

  Future<void> _reviewRule() async {
    final reason = issue;
    if (_confirming ||
        saving ||
        reason == null ||
        widget.reviewRule == null ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    setState(() => saving = true);
    try {
      final resumed = await widget.reviewRule!(reason);
      if (mounted && resumed) issue = null;
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  void dispose() {
    _inputs.removeListener(_edited);
    super.dispose();
  }

  Future<void> _leave({bool popRoute = false}) async {
    if (saving || _confirming || ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final draft = widget.snapshot();
    if (draft != _baseline) {
      _confirming = true;
      try {
        final s = context.l10n;
        final discard = await confirmReaderAction(
          context,
          widget.title,
          s.providerDiscard,
          action: s.readerLeaveUnsaved,
        );
        if (!mounted ||
            !discard ||
            saving ||
            ModalRoute.isCurrentOf(context) != true ||
            draft != widget.snapshot()) {
          return;
        }
      } finally {
        _confirming = false;
      }
    }
    if (popRoute) {
      Navigator.pop(context);
    } else {
      _done();
    }
  }

  void _done({bool saved = false}) {
    if (widget.panels case final panels?) {
      if (saved) notify(context, context.l10n.suiteSaved);
      panels.refresh();
    } else {
      // Another route may have opened above a slow save. Only close this
      // editor, still returning its result to the owning rule list.
      final route = ModalRoute.of<bool>(context);
      if (route == null || !route.isActive) return;
      final navigator = Navigator.of(context);
      if (route.isCurrent) {
        navigator.pop(saved ? true : null);
      } else {
        navigator.removeRoute(route, saved ? true : null);
      }
    }
  }

  Future<void> _submit({bool remove = false}) async {
    if (saving ||
        conflict ||
        _confirming ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final s = context.l10n;
    if (remove) {
      final draft = widget.snapshot();
      _confirming = true;
      try {
        final approved = await confirmReaderAction(
          context,
          s.readingRuleRemoveTitle,
          s.readingRuleRemoveHint,
        );
        if (!mounted || !approved || draft != widget.snapshot()) return;
      } finally {
        _confirming = false;
      }
    }
    if (!mounted ||
        saving ||
        conflict ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      issue = null;
      saving = true;
    });
    try {
      await (remove ? widget.remove!() : widget.save());
      if (mounted) {
        _opened = widget.snapshot();
        _dirty = false;
        _done(saved: true);
      }
    } on RuleFailure catch (failure) {
      issue = failure.issue;
      if (issue == RuleIssue.duplicate) _duplicateDraft = widget.snapshot();
      // Reload the list without retrying a write or closing the draft.
      if (mounted && conflict) await widget.onConflict?.call();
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
    final message = switch (widget.stale ? RuleIssue.stale : issue) {
      null => null,
      RuleIssue.stale =>
        widget.isServer
            ? s.readingRuleServerConflict
            : widget.reviewRule != null
            ? s.readingRuleStale
            : s.readingRuleDraftConflict,
      RuleIssue.invalid when widget.isServer => s.readingRuleServerInvalid,
      final RuleIssue value => value.message(s),
    };
    Widget form(String title, List<Widget> fields, {Widget? footer}) =>
        SingleChildScrollView(
          key: PageStorageKey(title),
          primary: widget.panels == null ? null : false,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: Space.sheet,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(title, style: Theme.of(context).textTheme.titleLarge),
              for (final field in fields) ...[
                const SizedBox(height: Space.lg),
                ExcludeFocus(
                  excluding: saving && widget.ruleBaseline != null,
                  child: IgnorePointer(ignoring: saving, child: field),
                ),
              ],
              if (message != null) ...[
                const SizedBox(height: Space.md),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    message,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: Space.lg),
              if (saving && ModalRoute.isCurrentOf(context) == true)
                const LinearProgressIndicator(),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: Space.sm,
                runSpacing: Space.xs,
                children: [
                  if (widget.reviewRule != null &&
                      (conflict || issue == RuleIssue.duplicate))
                    OutlinedButton(
                      onPressed: saving ? null : _reviewRule,
                      child: Text(s.readingRuleReviewRules),
                    ),
                  if (conflict)
                    FilledButton(
                      onPressed: saving ? null : () => _leave(),
                      child: Text(
                        widget.isServer || widget.reviewRule != null
                            ? s.close
                            : s.readingRuleReviewRules,
                      ),
                    )
                  else ...[
                    if (widget.remove != null)
                      TextButton(
                        onPressed: saving ? null : () => _submit(remove: true),
                        child: Text(s.delete),
                      ),
                    TextButton(
                      onPressed: saving ? null : () => _leave(),
                      child: Text(s.cancel),
                    ),
                    FilledButton(
                      onPressed: saving ? null : () => _submit(),
                      child: Text(s.save),
                    ),
                  ],
                ],
              ),
              if (footer != null) ...[
                const SizedBox(height: Space.section),
                footer,
              ],
            ],
          ),
        );
    final panels = widget.panels;
    // A controller edit or Save can immediately precede Back, before the
    // next frame updates PopScope. Rule sheets always consult live state.
    final ruleSheet = widget.ruleBaseline != null;
    return PopScope(
      canPop: !ruleSheet && !saving && !_dirty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && (ruleSheet || _dirty) && !saving) _leave(popRoute: true);
      },
      child: panels == null
          ? form(widget.title, widget.children)
          : AbsorbPointer(
              absorbing: saving,
              child: TabBarView(
                children: [
                  form(widget.title, widget.children, footer: panels.actions),
                  form(s.suiteStyle, widget.styleFields),
                  panels.glossary,
                  panels.cleanup,
                ],
              ),
            ),
    );
  }
}
