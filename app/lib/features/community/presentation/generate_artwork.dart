import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/input_prompt.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../art_generation.dart';

Future<GeneratedArtwork?> generateArtwork(
  BuildContext context, {
  String initialPrompt = '',
}) => Navigator.of(context).push<GeneratedArtwork>(
  MaterialPageRoute(builder: (_) => _ArtworkPage(initialPrompt)),
);

class _ArtworkPage extends StatefulWidget {
  const _ArtworkPage(this.initial);
  final String initial;

  @override
  State<_ArtworkPage> createState() => _ArtworkPageState();
}

class _ArtworkPageState extends State<_ArtworkPage> {
  GeneratedArtwork? _result;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final result = _result;
    return Scaffold(
      appBar: AppBar(title: Text(s.artGenerate)),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: Space.sheet,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              children: [
                if (result != null) ...[
                  Image.memory(
                    result.bytes,
                    fit: BoxFit.contain,
                    cacheWidth: 900,
                    semanticLabel: s.artPreview,
                  ),
                  const SizedBox(height: Space.md),
                  Text(s.artLocal),
                  FilledButton(
                    onPressed: () => Navigator.pop(context, result),
                    child: Text(s.artUse),
                  ),
                  TextButton(
                    onPressed: () => setState(() => _result = null),
                    child: Text(s.edit),
                  ),
                ],
                Offstage(
                  offstage: result != null,
                  child: ArtworkComposer(
                    initialPrompt: widget.initial,
                    onResult: (value) => setState(() => _result = value),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One editor for character portraits and reviewed reader prompts.
class ArtworkComposer extends StatefulWidget {
  const ArtworkComposer({
    super.key,
    required this.onResult,
    this.initialPrompt = '',
    this.character,
    this.book,
    this.onBusy,
  });

  final ValueChanged<GeneratedArtwork> onResult;
  final String initialPrompt;
  final TextEditingController? character;
  final TextEditingController? book;
  final ValueChanged<bool>? onBusy;

  @override
  State<ArtworkComposer> createState() => _ArtworkComposerState();
}

class _ArtworkComposerState extends State<ArtworkComposer> {
  final _generator = createArtworkGenerator();
  final _address = TextEditingController();
  final _model = TextEditingController();
  final _secret = TextEditingController();
  late final _prompt = TextEditingController(text: widget.initialPrompt);
  List<ArtworkModel> _catalog = const [];
  ArtworkModel? _selected;
  String _style = 'digital art';
  ArtGenerationFailure? _failure;
  bool _busy = false;
  bool _loading = true;
  bool _refreshing = false;
  bool get _portrait => widget.character != null;
  bool get _incomplete =>
      _portrait &&
      (widget.character!.text.trim().isEmpty ||
          widget.book!.text.trim().isEmpty);

  @override
  void initState() {
    super.initState();
    _missingFields = _incomplete;
    widget.character?.addListener(_refresh);
    widget.book?.addListener(_refresh);
    _load();
  }

  late bool _missingFields;

  void _refresh() {
    final missing = _incomplete;
    if (mounted && _missingFields != missing) {
      setState(() => _missingFields = missing);
    }
  }

  Future<void> _load() async {
    try {
      final models = await _generator.models();
      if (!mounted) return;
      _catalog = models;
      _selected = models.firstOrNull;
    } catch (_) {
      if (mounted) _failure = ArtGenerationFailure.provider;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _choose(ArtworkModel? model) {
    setState(() {
      if (_selected?.address != model?.address) _secret.clear();
      _selected = model;
      _failure = null;
    });
  }

  @override
  void dispose() {
    _generator.cancel();
    widget.character?.removeListener(_refresh);
    widget.book?.removeListener(_refresh);
    for (final controller in [_address, _model, _secret, _prompt]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _refreshModels() async {
    final choice = _selected;
    if (kIsWeb ||
        choice == null ||
        !choice.discoverable ||
        _busy ||
        _refreshing) {
      return;
    }
    final s = context.l10n;
    final route = ModalRoute.of(context);
    final security = SecurityScope.maybeOf(context);
    final settings = ReadingScope.maybeOf(context);
    final session = security?.coverSession;
    bool allowed() =>
        mounted &&
        route?.isCurrent == true &&
        security?.coverSession == session &&
        security?.sealed != true &&
        settings?.incognito != true &&
        _selected == choice &&
        !_busy;
    if (!allowed()) return;
    final entered = await showInputPrompt(
      context,
      title: s.modelsRefresh,
      action: s.modelsRefresh,
      hint: '${s.modelsPrivate}\n\n${choice.address}',
      fields: [PromptField('art-model-secret', s.modelsKey, secret: true)],
    );
    if (!mounted || entered == null || !allowed()) return;
    final key = entered.single.trim();
    if (key.isEmpty || key.length > 4096) {
      notify(context, s.modelsKey);
      return;
    }
    setState(() => _refreshing = true);
    try {
      final models = await _generator.availableModels(
        secret: key,
        approved: true,
      );
      if (!mounted || !allowed()) return;
      if (models.isEmpty) throw ArtGenerationFailure.provider;
      setState(() {
        _catalog = [
          for (final model in _catalog)
            if (model.provider != choice.provider) model,
          ...models,
        ];
        _selected =
            models.where((m) => m.id == choice.id).firstOrNull ?? models.first;
      });
      notify(context, s.artGalleryFound(s.formatNumber(models.length)));
    } catch (_) {
      if (mounted && allowed()) notify(context, s.artGalleryRefreshFailed);
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _generate() async {
    if (_busy || _incomplete) return;
    final s = context.l10n;
    final route = ModalRoute.of(context);
    final security = SecurityScope.maybeOf(context);
    final settings = ReadingScope.maybeOf(context);
    final session = security?.coverSession;
    bool allowed() =>
        mounted &&
        route?.isCurrent == true &&
        security?.coverSession == session &&
        security?.sealed != true &&
        settings?.incognito != true;
    if (!allowed()) return;
    final choice = _selected;
    final address = choice?.address ?? _address.text.trim();
    final model = choice?.id ?? _model.text.trim();
    final secret = _secret.text.trim();
    if (address.isEmpty ||
        address.contains(RegExp(r'[@?#\s]')) ||
        model.isEmpty ||
        (secret.isNotEmpty && !address.startsWith('https://')) ||
        (choice?.requiresKey == true && secret.isEmpty)) {
      setState(() => _failure = ArtGenerationFailure.invalid);
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _failure = null;
    });
    widget.onBusy?.call(true);
    try {
      final prompt = !_portrait
          ? _prompt.text.trim()
          : await _generator.prompt(
              address: address,
              character: widget.character!.text,
              book: widget.book!.text,
              style: _style,
              input: _prompt.text,
            );
      if (!mounted || !allowed()) return;
      if (prompt.isEmpty || prompt.length > 3000) {
        throw ArtGenerationFailure.invalid;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(s.artReview),
          scrollable: true,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(s.artConsent),
              if (secret.isNotEmpty) Text(s.artKeyUse),
              if (choice?.provider == 'Pollinations.ai') Text(s.artModelsPath),
              const SizedBox(height: Space.md),
              SelectableText(address, textDirection: TextDirection.ltr),
              const SizedBox(height: Space.md),
              Text(
                s.readingRuleModel,
                style: Theme.of(context).textTheme.labelLarge,
              ),
              SelectableText(model, textDirection: TextDirection.ltr),
              const SizedBox(height: Space.md),
              Text(
                s.readerPromptLabel,
                style: Theme.of(context).textTheme.labelLarge,
              ),
              SelectableText(prompt),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(s.artGenerate),
            ),
          ],
        ),
      );
      if (confirmed != true || !allowed()) return;
      _secret.clear();
      final bytes = await _generator.submit(
        address: address,
        model: model,
        prompt: prompt,
        secret: secret,
      );
      if (allowed()) {
        widget.onResult((bytes: bytes, model: model, prompt: prompt));
      }
    } on ArtGenerationFailure catch (failure) {
      if (mounted) _failure = failure;
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        widget.onBusy?.call(false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final selected = _selected;
    final issue = _failure;
    final requiresKey = selected?.requiresKey == true;
    final locked =
        SecurityScope.maybeOf(context)?.sealed == true ||
        ReadingScope.maybeOf(context)?.incognito == true;
    if (_loading) return const LinearProgressIndicator();
    final providers = <String, ArtworkModel>{};
    for (final m in _catalog) {
      providers.putIfAbsent(m.provider, () => m);
    }
    final styles = [
      ('digital art', '🎨', s.artModelsDigital),
      ('anime', '🎌', s.artModelsAnime),
      ('realistic portrait', '📷', s.artModelsPortrait),
      ('fantasy illustration', '🧙', s.artModelsFantasy),
      ('watercolor', '🖌️', s.artModelsWatercolor),
      ('oil painting', '🖼️', s.artModelsOil),
    ];
    return Material(
      color: colors.secondaryContainer,
      borderRadius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.all(Space.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: colors.primaryContainer,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: Space.md,
                  vertical: Space.xs,
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    value: selected?.provider ?? '',
                    dropdownColor: colors.primaryContainer,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: colors.onPrimaryContainer,
                    ),
                    onChanged: _busy
                        ? null
                        : (value) => _choose(providers[value]),
                    items: [
                      for (final name in providers.keys)
                        DropdownMenuItem(value: name, child: Text(name)),
                      DropdownMenuItem(
                        value: '',
                        child: Text(s.artModelsCustom),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: Space.sm),
            if (selected == null) ...[
              Text(s.artEndpoint),
              const SizedBox(height: Space.md),
              TextField(
                controller: _address,
                enabled: !_busy,
                autocorrect: false,
                enableSuggestions: false,
                maxLength: 512,
                textDirection: TextDirection.ltr,
                onChanged: (_) => _secret.clear(),
                decoration: InputDecoration(labelText: s.serverUrl),
              ),
              TextField(
                controller: _model,
                enabled: !_busy,
                autocorrect: false,
                enableSuggestions: false,
                maxLength: 128,
                decoration: InputDecoration(labelText: s.readingRuleModel),
              ),
            ] else ...[
              Text(
                requiresKey ? s.artModelsKey : s.artModelsFree,
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: Space.md),
              Text(s.readingRuleModel, style: theme.textTheme.labelLarge),
              const SizedBox(height: Space.sm),
              DropdownButtonFormField<String>(
                key: ValueKey((selected.provider, selected.id)),
                initialValue: selected.id,
                isExpanded: true,
                decoration: InputDecoration(
                  filled: true,
                  fillColor: colors.surface,
                ),
                items: [
                  for (final model in _catalog.where(
                    (m) => m.provider == selected.provider,
                  ))
                    DropdownMenuItem(
                      value: model.id,
                      child: Text(model.label, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: _busy
                    ? null
                    : (value) {
                        if (value != null) {
                          _choose(
                            _catalog.firstWhere(
                              (m) =>
                                  m.id == value &&
                                  m.provider == selected.provider,
                            ),
                          );
                        }
                      },
              ),
              const SizedBox(height: Space.md),
            ],
            if (selected == null || requiresKey)
              if (kIsWeb)
                Text(s.artWeb)
              else
                TextField(
                  controller: _secret,
                  enabled: !_busy,
                  obscureText: true,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  autocorrect: false,
                  maxLength: 4096,
                  decoration: InputDecoration(
                    labelText: s.translationApiKey,
                    counterText: '',
                  ),
                ),
            if (!kIsWeb && selected?.discoverable == true)
              if (_refreshing)
                LinearProgressIndicator(semanticsLabel: s.modelsRefresh)
              else
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    onPressed: _busy || locked ? null : _refreshModels,
                    icon: const Icon(Icons.refresh),
                    label: Text(s.modelsRefresh),
                  ),
                ),
            if (_portrait) ...[
              const SizedBox(height: Space.md),
              Text(s.artModelsStyle, style: theme.textTheme.labelLarge),
              const SizedBox(height: Space.sm),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final style in styles)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(
                          end: Space.sm,
                        ),
                        child: ChoiceChip(
                          label: Text(style.$3),
                          avatar: ExcludeSemantics(child: Text(style.$2)),
                          showCheckmark: false,
                          selected: _style == style.$1,
                          onSelected: _busy
                              ? null
                              : (_) => setState(() => _style = style.$1),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: Space.md),
            TextField(
              controller: _prompt,
              enabled: !_busy,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              minLines: _portrait ? 3 : 5,
              maxLines: 12,
              maxLength: _portrait ? 2000 : 3000,
              decoration: InputDecoration(
                labelText: _portrait
                    ? s.artModelsDescribe
                    : s.readerPromptLabel,
              ),
            ),
            if (_busy) ...[
              LinearProgressIndicator(semanticsLabel: s.loading),
              TextButton(onPressed: _generator.cancel, child: Text(s.cancel)),
            ] else ...[
              if (_incomplete || locked)
                Text(locked ? s.discordRestricted : s.artModelsMissing),
              if (issue != null)
                Semantics(
                  liveRegion: true,
                  child: Text(switch (issue) {
                    ArtGenerationFailure.invalid => s.artInvalid,
                    ArtGenerationFailure.provider => s.artFailed,
                    ArtGenerationFailure.busy => s.artBusy,
                    ArtGenerationFailure.image => s.artInvalidImage,
                    ArtGenerationFailure.cancelled => s.artCancelled,
                    ArtGenerationFailure.save => s.artSaveFailed,
                  }),
                ),
              const SizedBox(height: Space.sm),
              FilledButton.icon(
                onPressed: _incomplete || (requiresKey && kIsWeb) || locked
                    ? null
                    : _generate,
                icon: const Icon(Icons.auto_awesome_outlined),
                label: Text(
                  selected == null
                      ? s.artReview
                      : s.artModelsGenerate(selected.provider),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
