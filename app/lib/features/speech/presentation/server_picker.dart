import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/speech_server.dart';
import '../speech_services.dart';
import 'speech_messages.dart';

part 'speech_discovery.dart';

Future<bool> confirmSynthesis(
  BuildContext context,
  SpeechServer server, {
  bool sample = false,
  String? sampleText,
}) async {
  final labels = context.l10n;
  final provider = server.kind.label(labels);
  final owner = SecurityScope.maybeOf(context);
  final session = owner?.coverSession;
  final route = ModalRoute.of(context);
  if (owner?.sealed == true || route?.isCurrent != true) return false;
  final approved = await showDialog<bool>(
        context: context,
        builder: (context) => sample && (owner?.sealed == true ||
            owner?.coverSession != session ||
            !identical(owner, SecurityScope.maybeOf(context)))
            ? AlertDialog(
                content: Text(context.l10n.speechMoved),
                actions: const [CloseButton()],
              )
            : AlertDialog(
          scrollable: true,
          title: Text(
            sample
                ? labels.speechConfirmProbe(provider)
                : labels.speechConfirmPlay(provider),
          ),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Directionality(
                textDirection: TextDirection.ltr,
                child: Text(
                  server.address,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              for (final detail in [
                if (server.kind == ServerKind.openai) server.model,
                if (server.kind == ServerKind.gradio) server.apiName,
                if (server.kind != ServerKind.gradio) server.speaker,
              ])
                if (detail.isNotEmpty)
                  Text(detail, textDirection: TextDirection.ltr),
              const SizedBox(height: Space.md),
              if (sample && sampleText != null) ...[
                Text(sampleText, style: Theme.of(context).textTheme.bodyMedium),
                const SizedBox(height: Space.md),
              ],
              Text(sample ? labels.speechShareSample : labels.speechShareBook),
              if (server.kind == ServerKind.openai &&
                  server.address.startsWith('https://'))
                Text(labels.listeningKeyUse),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(labels.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(sample ? labels.test : labels.play),
            ),
          ],
        ),
      );
  return approved == true &&
      context.mounted &&
      route?.isCurrent == true &&
      owner?.sealed != true &&
      owner?.coverSession == session;
}

Future<void> showServerPicker(
  BuildContext context, {
  required SpeechServer? current,
  required ValueChanged<SpeechServer?> onChanged,
}) async {
  final owner = SecurityScope.maybeOf(context);
  final session = owner?.coverSession;
  final route = ModalRoute.of(context);
  if (owner?.sealed == true || route?.isCurrent != true) return;
  final result = await sheet<({SpeechServer? server})>(
    context,
    SpeechServerEditor<({SpeechServer? server})>(
      current: current,
      save: (server, _) async => (
        server: server == null
            ? null
            : await createSpeechProbe().validate(server),
      ),
    ),
  );
  if (result != null && context.mounted && route?.isCurrent == true &&
      owner?.sealed != true && owner?.coverSession == session) {
    onChanged(result.server);
  }
}

/// Session choices and stored profiles use the same fields, accessibility,
/// error handling and validation. The caller owns persistence and navigation.
class SpeechServerEditor<T> extends StatefulWidget {
  const SpeechServerEditor({
    super.key,
    required this.current,
    required this.save,
    this.profile = false,
    this.profileName,
  });

  final SpeechServer? current;
  final Future<T> Function(SpeechServer? server, String name) save;
  final bool profile;
  final String? profileName;

  @override
  State<SpeechServerEditor<T>> createState() => _SpeechServerEditorState<T>();
}

class _SpeechServerEditorState<T> extends State<SpeechServerEditor<T>> {
  late ServerKind? _kind =
      widget.current?.kind ?? (widget.profile ? ServerKind.openai : null);
  final _name = TextEditingController();
  late final _address = TextEditingController(
    text: widget.current == null || widget.current!.address.isEmpty
        ? ''
        : Uri.parse(widget.current!.address).origin,
  );
  late final _speaker = TextEditingController(text: widget.current?.speaker);
  late final _language = TextEditingController(text: widget.current?.language);
  late final _model = TextEditingController(
    text: widget.current?.model.isNotEmpty == true
        ? widget.current!.model
        : 'kokoro',
  );
  late final _speed = TextEditingController(
    text: '${widget.current?.speed ?? 1.0}',
  );
  late final _api = TextEditingController(
    text: widget.current?.apiName.isNotEmpty == true
        ? widget.current!.apiName
        : 'predict',
  );
  late final _parameters = TextEditingController(
    text: widget.current?.kind == ServerKind.gradio
        ? widget.current!.parameters
        : '["{text}"]',
  );
  late final _index = TextEditingController(
    text: '${widget.current?.outputIndex ?? 0}',
  );
  late bool _legacy = widget.current?.legacy ?? false;
  bool _initialized = false;
  bool _saving = false;
  final _discovery = createSpeechDiscovery();
  bool _discovering = false;
  bool _cancelled = false;
  final _drafts = <ServerKind, (String, String, String)> {};
  SpeechIssue? _issue;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized && widget.profile) {
      _initialized = true;
      if (widget.current == null) {
        _template(_kind!);
      } else {
        _name.text = widget.profileName ?? '';
      }
    }
  }

  void _template(ServerKind kind) {
    final s = context.l10n;
    final (label, port) = switch (kind) {
      ServerKind.openai => (s.speechLocalKokoro, 8880),
      ServerKind.piper => (s.speechLocalPiper, 5000),
      ServerKind.coqui => (s.speechLocalCoqui, 5002),
      ServerKind.gradio => (s.speechLocalGradio, 7860),
    };
    _name.text = label;
    _address.text = 'http://127.0.0.1:$port';
    _speaker.text = kind == ServerKind.openai ? 'af_heart' : '';
  }

  @override
  void dispose() {
    _discovery.cancel();
    for (final controller in [
      _name,
      _address,
      _speaker,
      _language,
      _model,
      _speed,
      _api,
      _parameters,
      _index,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  SpeechServer? _draft() {
    final kind = _kind;
    if (kind == null) return null;
    final speed = double.tryParse(_speed.text);
    final index = int.tryParse(_index.text);
    return SpeechServer(
      kind: kind,
      address: _address.text,
      speaker: _speaker.text,
      language: _language.text,
      model: _model.text,
      apiName: _api.text,
      parameters: _parameters.text,
      legacy: _legacy,
      // Preserve malformed input for editing. Use invalid wire sentinels for
      // values that cannot be represented by the native and web transports.
      speed: speed != null && speed.isFinite ? speed : 0,
      outputIndex: index != null && index.toSigned(32) == index ? index : -1,
    );
  }

  Future<void> _discover(SpeechCatalog catalog) async {
    final draft = _draft();
    if (_saving || draft == null) return;
    final owner = SecurityScope.maybeOf(context);
    final session = owner?.coverSession;
    final route = ModalRoute.of(context);
    bool permitted() =>
        owner?.sealed != true && owner?.coverSession == session;
    _cancelled = false;
    bool current() =>
        mounted && !_cancelled && permitted() && route?.isCurrent == true;
    if (!current()) return;
    void revoke() {
      if (!permitted()) _discovery.cancel();
    }

    owner?.addListener(revoke);
    setState(() {
      _discovering = true;
      _saving = true;
      _issue = null;
    });
    try {
      final server = await _discovery.validate(draft);
      if (!mounted || !current()) return;
      final useKey = await _approveDiscovery(context, server, catalog, current);
      if (!mounted || useKey == null || !current()) return;
      final items = await _discovery.discover(server, catalog, useKey: useKey);
      if (!mounted || !current()) return;
      if (items.isEmpty) {
        notify(context, context.l10n.speechNoOptions);
        return;
      }
      final field = catalog == SpeechCatalog.models ? _model : _speaker;
      final selected = await showDialog<String>(
        context: context,
        builder: (_) => _CatalogPicker(
          catalog: catalog,
          items: items,
          selected: field.text,
        ),
      );
      if (current() && selected != null) field.text = selected;
    } on SynthesisFailure catch (failure) {
      if (mounted && current() && failure.issue != SpeechIssue.cancelled) {
        notify(context, context.l10n.speechDiscoveryFailed);
      }
    } finally {
      owner?.removeListener(revoke);
      if (mounted) {
        setState(() {
          _discovering = false;
          _saving = false;
        });
      }
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    final owner = SecurityScope.maybeOf(context);
    final route = ModalRoute.of(context);
    final session = owner?.coverSession;
    if (owner?.sealed == true || route?.isCurrent != true) return;
    setState(() {
      _saving = true;
      _issue = null;
    });
    try {
      final result = await widget.save(_draft(), _name.text);
      if (!mounted) return;
      if (route?.isCurrent == true && owner?.sealed != true &&
          owner?.coverSession == session) {
        Navigator.of(context).pop(result);
      } else {
        setState(() {
          _issue = SpeechIssue.stale;
          _saving = false;
        });
      }
    } on SynthesisFailure catch (failure) {
      if (mounted) {
        setState(() {
          _issue = failure.issue;
          _saving = false;
        });
      }
    }
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    TextInputType? type,
    String? hint,
    List<String>? choices,
    List<String>? choiceLabels,
  }) => Padding(
    padding: const EdgeInsets.only(top: Space.md),
    child: TextField(
      key: controller == _address ? const ValueKey('speech-address') : null,
      controller: controller,
      textDirection: controller == _name ? null : TextDirection.ltr,
      enabled: !_saving,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: type,
      decoration: InputDecoration(
        labelText: label,
        helperText: hint,
        helperMaxLines: 5,
        suffixIcon: choices == null
            ? null
            : PopupMenuButton<String>(
                enabled: !_saving,
                tooltip: label,
                icon: const Icon(Icons.arrow_drop_down_rounded),
                onSelected: (value) => controller.text = value,
                itemBuilder: (_) => [
                  for (final (index, value) in choices.indexed)
                    CheckedPopupMenuItem(
                      checked: controller.text == value,
                      value: value,
                      child: choiceLabels == null
                          ? Text(value, textDirection: TextDirection.ltr)
                          : Text(choiceLabels[index]),
                    ),
                ],
              ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final theme = Theme.of(context);
    return PopScope<T>(
      canPop: !_saving || _discovering,
      child: SingleChildScrollView(
        padding: Space.sheet,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    !widget.profile
                        ? labels.ttsEngine
                        : widget.current == null
                        ? labels.speechAddEngine
                        : labels.speechEditEngine,
                    style: theme.textTheme.titleLarge,
                  ),
                ),
                if (!_saving) const CloseButton(),
              ],
            ),
            Wrap(
              spacing: Space.sm,
              runSpacing: Space.xs,
              children: [
                for (final kind in [
                  if (!widget.profile) null,
                  ...ServerKind.values,
                ])
                  ChoiceChip(
                    label: Text(kind?.label(labels) ?? labels.systemDefault),
                    selected: _kind == kind,
                    onSelected: _saving
                        ? null
                        : (_) => setState(() {
                            if (kind == _kind) return;
                            if (_kind case final previous?) {
                              _drafts[previous] =
                                  (_name.text, _address.text, _speaker.text);
                            }
                            _kind = kind;
                            if (_issue != SpeechIssue.stale) _issue = null;
                            if (_drafts[kind] case final draft?) {
                              _name.text = draft.$1;
                              _address.text = draft.$2;
                              _speaker.text = draft.$3;
                            } else if (widget.profile && widget.current == null) {
                              _template(kind!);
                            } else if (kind != null) {
                              _speaker.clear();
                            }
                          }),
                  ),
              ],
            ),
            const SizedBox(height: Space.md),
            if (_kind != null) ...[
              Text(labels.speechUseTrusted),
              if (widget.profile) _field(_name, labels.speechProfileName),
              _field(
                _address,
                labels.serverUrl,
                type: TextInputType.url,
                hint: labels.speechAddressHint,
              ),
              if (_kind == ServerKind.coqui) ...[
                _field(
                  _speaker,
                  labels.speechSpeaker,
                  hint: labels.speechSpeakerHint,
                ),
                _field(
                  _language,
                  labels.language,
                  hint: labels.speechLanguageHint,
                ),
              ] else if (_kind == ServerKind.piper)
                _field(
                  _speaker,
                  labels.voice,
                  hint: labels.speechPiperVoice('en_US-lessac-medium'),
                )
              else if (_kind == ServerKind.openai) ...[
                _field(
                  _model,
                  labels.readingRuleModel,
                  hint: labels.speechModelHint('kokoro'),
                ),
                _field(
                  _speaker,
                  labels.voice,
                  hint: labels.speechVoiceHint('af_heart'),
                ),
                _field(
                  _speed,
                  labels.speechSpeedLabel,
                  type: const TextInputType.numberWithOptions(decimal: true),
                ),
              ] else ...[
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    onPressed: _saving
                        ? null
                        : () => setState(() {
                            _api.text = 'text_to_speech';
                            _parameters.text =
                                coquiStudioPreset.server.parameters;
                            _speed.text = '1.0';
                            _index.text = '0';
                            _legacy = false;
                          }),
                    icon: const Icon(Icons.tune_rounded),
                    label: Text(labels.speechCoquiTemplate),
                  ),
                ),
                Text(labels.speechCoquiSetup, style: theme.textTheme.bodySmall),
                _field(_api, labels.apiName),
                _field(
                  _parameters,
                  labels.speechInputs,
                  hint: labels.speechInputHint,
                ),
                ListenableBuilder(
                  listenable: Listenable.merge([_parameters, _address]),
                  builder: (context, _) {
                    final inputs = _parameters.text;
                    final address = _address.text.trim();
                    return Column(
                      children: [
                        if (inputs.contains('{studio.instruction}'))
                          _field(
                            _speaker,
                            labels.studioInstruction,
                            choices: studioVoiceInstructions,
                            choiceLabels: [
                              labels.studioSoft,
                              labels.studioConfident,
                              labels.studioWarm,
                              labels.studioChild,
                              labels.studioNarrator,
                            ],
                            hint: labels.studioInstructionHint,
                          ),
                        if (inputs.contains('{studio.voice}'))
                          _field(
                            _speaker,
                            labels.voice,
                            choices: studioVoiceChoices[address],
                          ),
                        if (inputs.contains('{studio.language}'))
                          _field(
                            _language,
                            labels.language,
                            choices: studioLanguageChoices[address],
                          ),
                        if (inputs.contains('{studio.speed}'))
                          _field(
                            _speed,
                            labels.studioSpaceSpeed,
                            type: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                          ),
                      ],
                    );
                  },
                ),
                _field(
                  _index,
                  labels.audioOutputIndex,
                  type: TextInputType.number,
                  hint: labels.speechOutputHint,
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: Text(labels.speechLegacy),
                  subtitle: Text(labels.speechLegacyPath),
                  value: _legacy,
                  onChanged: _saving
                      ? null
                      : (v) => setState(() => _legacy = v),
                ),
              ],
              if (_kind != ServerKind.gradio)
                _DiscoveryButtons(
                  kind: _kind!,
                  pick: _saving || _issue == SpeechIssue.stale
                      ? null
                      : _discover,
                ),
              const SizedBox(height: Space.md),
              if (!widget.profile)
                Text(
                  labels.speechSessionHint,
                  style: theme.textTheme.bodySmall,
                ),
            ] else
              Text(labels.speechSystemHint),
            if (_issue case final error?)
              Semantics(
                liveRegion: true,
                child: Text(
                  widget.profile
                      ? error.profileMessage(labels)
                      : error.message(labels),
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
            const SizedBox(height: Space.lg),
            if (_saving) const LinearProgressIndicator(),
            if (_discovering)
              TextButton.icon(
                onPressed: _cancelled ? null : () {
                  setState(() => _cancelled = true);
                  _discovery.cancel();
                },
                icon: const Icon(Icons.cancel_outlined),
                label: Text(labels.cancel),
              ),
            FilledButton(
              onPressed: _saving || _issue == SpeechIssue.stale ? null : _save,
              child: Text(
                widget.profile ? labels.speechSaveEngine : labels.save,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
