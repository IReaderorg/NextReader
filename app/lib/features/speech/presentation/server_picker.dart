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
    builder: (context) =>
        sample &&
            (owner?.sealed == true ||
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
                  Text(
                    sampleText,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const SizedBox(height: Space.md),
                ],
                Text(
                  sample ? labels.speechShareSample : labels.speechShareBook,
                ),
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

/// A null entry is the device voice. Keep it and the reviewed selections
/// reachable even while filtering a large set of saved profiles.
class VoiceProfileRows extends StatefulWidget {
  const VoiceProfileRows({
    super.key,
    required this.choices,
    required this.active,
    required this.row,
    this.selected,
  });
  final List<AudioEngineProfile?> choices;
  final AudioEngineProfile? active, selected;
  final Widget Function(AudioEngineProfile?) row;

  @override
  State<VoiceProfileRows> createState() => _VoiceProfileRowsState();
}

class _VoiceProfileRowsState extends State<VoiceProfileRows> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final choices = widget.choices;
    final searchable = choices.length > 6;
    final term = searchable ? _search.text.trim().toLowerCase() : '';
    bool matches(AudioEngineProfile profile) {
      final server = profile.server;
      return term.isEmpty ||
          profile.name.toLowerCase().contains(term) ||
          server.kind.label(s).toLowerCase().contains(term) ||
          server.speaker.toLowerCase().contains(term) ||
          server.model.toLowerCase().contains(term) ||
          server.language.toLowerCase().contains(term);
    }

    final pinned = <AudioEngineProfile?>{
      if (choices.contains(null)) null,
      if (choices.contains(widget.active)) widget.active,
      if (choices.contains(widget.selected)) widget.selected,
    };
    final rows = !searchable
        ? choices
        : [
            ...pinned,
            for (final profile in choices)
              if (profile != null &&
                  !pinned.contains(profile) &&
                  matches(profile))
                profile,
          ];
    return SliverMainAxisGroup(
      slivers: [
        if (searchable)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.sm),
              child: TextField(
                controller: _search,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                textInputAction: TextInputAction.search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: s.listeningProfileSearch,
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: s.clearSearch,
                          icon: const Icon(Icons.clear_rounded),
                          onPressed: () => setState(_search.clear),
                        ),
                ),
              ),
            ),
          ),
        SliverSettingsGroup(
          itemCount: rows.length,
          itemBuilder: (_, index) {
            final profile = rows[index];
            return KeyedSubtree(
              key: ObjectKey(profile),
              child: widget.row(profile),
            );
          },
        ),
        if (term.isNotEmpty &&
            rows.length == pinned.length &&
            !pinned.whereType<AudioEngineProfile>().any(matches))
          SliverToBoxAdapter(
            child: ListTile(
              title: Semantics(liveRegion: true, child: Text(s.noMatchesFound)),
            ),
          ),
      ],
    );
  }
}

Future<({AudioEngineProfile? profile})?> chooseVoiceProfile(
  BuildContext context, {
  required String title,
  required List<AudioEngineProfile?> choices,
  required AudioEngineProfile? active,
  String? hint,
  AudioEngineProfile? selected,
  bool comparing = false,
  String Function(AudioEngineProfile?)? label,
}) {
  final owner = SecurityScope.maybeOf(context);
  final session = owner?.coverSession;
  return sheet<({AudioEngineProfile? profile})>(
    context,
    Builder(
      builder: (sheet) {
        final s = sheet.l10n;
        if (!identical(owner, SecurityScope.maybeOf(sheet)) ||
            owner?.sealed == true ||
            session != owner?.coverSession) {
          return ListTile(
            title: Text(s.speechStale),
            trailing: const CloseButton(),
          );
        }
        return CustomScrollView(
          shrinkWrap: choices.length <= 6,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverPadding(
              padding: Space.sheet,
              sliver: SliverMainAxisGroup(
                slivers: [
                  SliverToBoxAdapter(
                    child: ListTile(
                      title: Text(
                        title,
                        style: Theme.of(sheet).textTheme.titleLarge,
                      ),
                      subtitle: hint == null ? null : Text(hint),
                      trailing: const CloseButton(),
                    ),
                  ),
                  VoiceProfileRows(
                    choices: choices,
                    active: active,
                    selected: selected,
                    row: (profile) {
                      final server = profile?.server;
                      final chosen = identical(
                        profile,
                        comparing ? selected : active,
                      );
                      return ListTile(
                        selected: chosen,
                        trailing: chosen
                            ? const Icon(Icons.check_rounded)
                            : null,
                        title: Text(
                          label?.call(profile) ??
                              profile?.name ??
                              s.speechDefaultVoice,
                        ),
                        subtitle: Text(
                          [
                            if (identical(active, profile)) s.currentEngine,
                            if (server == null)
                              s.speechSystemHint
                            else ...[
                              server.kind.label(s),
                              '\u2066${Uri.parse(server.address).origin}\u2069',
                              if (label == null && server.speaker.isNotEmpty)
                                server.speaker,
                              if (label == null &&
                                  server.kind == ServerKind.openai &&
                                  server.model.isNotEmpty)
                                server.model,
                              if (server.language.isNotEmpty) server.language,
                              if (server.kind == ServerKind.gradio)
                                server.apiName,
                            ],
                          ].join(' · '),
                        ),
                        onTap: () {
                          if (ModalRoute.of(sheet)?.isCurrent == true &&
                              owner?.sealed != true &&
                              session == owner?.coverSession &&
                              WidgetsBinding.instance.lifecycleState ==
                                  AppLifecycleState.resumed) {
                            Navigator.pop(sheet, (profile: profile));
                          }
                        },
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        );
      },
    ),
  );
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
      save: (server, _) async {
        if (server == null) return (server: null);
        final validated = await createSpeechProbe().validate(server);
        return (
          server: server.offline ? validated.withOffline(true) : validated,
        );
      },
    ),
  );
  if (result != null &&
      context.mounted &&
      route?.isCurrent == true &&
      identical(owner, SecurityScope.maybeOf(context)) &&
      owner?.sealed != true &&
      owner?.coverSession == session) {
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
  // Only these fields share controllers across protocols. Keep the raw
  // input so switching templates also preserves an unfinished decimal.
  final _drafts =
      <
        ServerKind,
        ({
          String name,
          String address,
          String speaker,
          String language,
          String speed,
        })
      >{};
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
    final gradio = kind == ServerKind.gradio;
    final speed =
        kind == ServerKind.openai ||
            gradio && _parameters.text.contains('{studio.speed}')
        ? double.tryParse(_speed.text)
        : 1.0;
    final index = gradio ? int.tryParse(_index.text) : 0;
    return SpeechServer(
      kind: kind,
      address: _address.text,
      speaker: _speaker.text,
      language: kind == ServerKind.coqui || gradio ? _language.text : '',
      model: kind == ServerKind.openai ? _model.text : '',
      apiName: gradio ? _api.text : '',
      parameters: gradio ? _parameters.text : '["{text}"]',
      legacy: gradio && _legacy,
      offline: !widget.profile && widget.current?.offline == true,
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
    bool permitted() => owner?.sealed != true && owner?.coverSession == session;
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

  Future<({SpeechServer server, int revision})?> _chooseSaved(
    bool Function() current,
  ) async {
    final profiles = await audioStudioStore.load();
    if (!mounted || !current()) return null;
    final s = context.l10n;
    if (profiles.items.isEmpty) {
      notify(context, s.listeningNoProfiles);
      return null;
    }
    final choice = await chooseVoiceProfile(
      context,
      title: s.listeningSavedProfiles,
      choices: profiles.items,
      active: profiles.active,
    );
    final profile = choice?.profile;
    if (!mounted || !current() || profile == null) return null;
    final uri = Uri.tryParse(profile.server.address);
    if (uri == null ||
        !{'https', 'http'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      throw const SynthesisFailure('profile', null, SpeechIssue.endpoint);
    }
    final offline = widget.current?.offline == true || profile.server.offline;
    final approved = await confirmReaderAction(
      context,
      s.readerOptionValue(profile.name, '\u2066${uri.origin}\u2069'),
      offline
          ? '${s.listeningProfileSession}\n\n${s.listeningOffline}'
          : s.listeningProfileSession,
      action: s.apply,
    );
    if (!approved || !current()) return null;
    return (
      server: offline ? profile.server.withOffline(true) : profile.server,
      revision: profiles.revision,
    );
  }

  Future<void> _save({bool savedProfile = false}) async {
    if (_saving) return;
    final owner = SecurityScope.maybeOf(context);
    final route = ModalRoute.of(context);
    final session = owner?.coverSession;
    final original = widget.current;
    bool current() =>
        mounted &&
        route?.isCurrent == true &&
        identical(owner, SecurityScope.maybeOf(context)) &&
        owner?.sealed != true &&
        owner?.coverSession == session &&
        (!savedProfile ||
            !widget.profile && identical(original, widget.current));
    if (!current()) return;
    setState(() {
      _saving = true;
      if (!savedProfile) _issue = null;
    });
    try {
      final selection = savedProfile ? await _chooseSaved(current) : null;
      if (!current() || savedProfile && selection == null) return;
      final result = await widget.save(
        selection?.server ?? _draft(),
        _name.text,
      );
      if (selection != null) {
        if (!current()) return;
        final latest = await audioStudioStore.load();
        if (!mounted || !current()) return;
        if (latest.revision != selection.revision) {
          notify(context, context.l10n.speechStale);
          return;
        }
      }
      if (mounted && current()) {
        Navigator.of(context).pop(result);
      } else if (mounted && !savedProfile) {
        _issue = SpeechIssue.stale;
      }
    } on SynthesisFailure catch (failure) {
      if (mounted && savedProfile && current()) {
        notify(context, failure.issue.profileMessage(context.l10n));
      } else if (mounted && !savedProfile) {
        _issue = failure.issue;
      }
    } finally {
      if (mounted) setState(() => _saving = false);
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
            if (!widget.profile)
              ActionTile(
                icon: Icons.record_voice_over_outlined,
                title: labels.listeningSavedProfiles,
                onTap: _saving ? null : () => _save(savedProfile: true),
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
                              _drafts[previous] = (
                                name: _name.text,
                                address: _address.text,
                                speaker: _speaker.text,
                                language: _language.text,
                                speed: _speed.text,
                              );
                            }
                            _kind = kind;
                            if (_issue != SpeechIssue.stale) _issue = null;
                            if (kind == null) return;
                            final draft = _drafts[kind];
                            _language.text = draft?.language ?? '';
                            _speed.text = draft?.speed ?? '1.0';
                            if (draft != null) {
                              _name.text = draft.name;
                              _address.text = draft.address;
                              _speaker.text = draft.speaker;
                            } else if (widget.profile &&
                                widget.current == null) {
                              _template(kind);
                            } else {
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
                onPressed: _cancelled
                    ? null
                    : () {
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
