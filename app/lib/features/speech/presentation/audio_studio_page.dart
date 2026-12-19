import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/speech_server.dart';
import '../speech_services.dart';
import 'server_picker.dart';
import 'speech_messages.dart';

Future<void> showAudioStudio(
  BuildContext context, {
  ValueChanged<SpeechServer?>? onServerSelected,
}) => Navigator.push<void>(
  context,
  MaterialPageRoute(
    builder: (_) => AudioStudioPage(onServerSelected: onServerSelected),
  ),
);

class AudioStudioPage extends StatefulWidget {
  const AudioStudioPage({
    super.key,
    this.store,
    this.probe,
    this.onServerSelected,
  });

  final AudioStudioStore? store;
  final SpeechProbe? probe;
  final ValueChanged<SpeechServer?>? onServerSelected;

  @override
  State<AudioStudioPage> createState() => _AudioStudioPageState();
}

enum _ProfileAction { edit, remove }

class _AudioStudioPageState extends State<AudioStudioPage> {
  late final _store = widget.store ?? audioStudioStore;
  SpeechProfiles? _profiles;
  SpeechIssue? _issue;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _issue = null;
    });
    try {
      final result = await _store.load();
      if (mounted) setState(() => _profiles = result);
    } on SynthesisFailure catch (failure) {
      if (mounted) setState(() => _issue = failure.issue);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _change(
    Future<SpeechProfiles> Function(int revision) action, {
    required bool updatePlayer,
    required String feedback,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final result = await action(_profiles!.revision);
      if (!mounted) return;
      setState(() => _profiles = result);
      if (updatePlayer) widget.onServerSelected?.call(result.active?.server);
      notify(context, feedback);
    } on SynthesisFailure catch (failure) {
      if (!mounted) return;
      notify(context, failure.issue.profileMessage(context.l10n));
      if (failure.issue == SpeechIssue.stale) await _load();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _activate(AudioEngineProfile? profile) async {
    final s = context.l10n;
    await _change(
      (revision) => _store.select(profile?.id, expectedRevision: revision),
      updatePlayer: true,
      feedback: s.speechSelected(profile?.name ?? s.speechDefaultVoice),
    );
  }

  Future<void> _delete(AudioEngineProfile profile) async {
    final s = context.l10n;
    if (!await confirmRemovalDialog(
          context,
          s.speechRemoveEngine(profile.name),
          s.speechRemoveHint,
        ) ||
        !mounted) {
      return;
    }
    await _change(
      (revision) => _store.delete(profile.id, expectedRevision: revision),
      updatePlayer: _profiles!.activeId == profile.id,
      feedback: s.speechRemoved(profile.name),
    );
  }

  Future<void> _edit([AudioEngineProfile? previous]) async {
    final profiles = _profiles!;
    var stale = false;
    var savedName = '';
    final result = await sheet<SpeechProfiles>(
      context,
      SpeechServerEditor<SpeechProfiles>(
        current: previous?.server,
        profileName: previous?.name,
        profile: true,
        save: (server, name) async {
          try {
            savedName = name;
            return await _store.save(
              AudioEngineProfile(
                id: previous?.id ?? '',
                name: name,
                server: server!,
              ),
              expectedRevision: profiles.revision,
            );
          } on SynthesisFailure catch (failure) {
            stale = failure.issue == SpeechIssue.stale;
            rethrow;
          }
        },
      ),
    );
    if (!mounted) return;
    if (stale) return _load();
    if (result == null) return;
    setState(() => _profiles = result);
    if (previous != null && previous.id == result.activeId) {
      widget.onServerSelected?.call(result.active?.server);
    }
    notify(context, context.l10n.speechSaved(savedName));
  }

  String _description(AudioEngineProfile profile, AppStrings labels) {
    final server = profile.server;
    return [
      server.kind.label(labels),
      '\u2066${server.address}\u2069',
      if (server.speaker.isNotEmpty) server.speaker,
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final profiles = _profiles;
    final active = profiles?.active;
    final editable = profiles != null && !_busy && _issue == null;
    return Scaffold(
      appBar: AppBar(
        title: Text(labels.appHomeStudio),
        actions: [
          IconButton(
            tooltip: labels.speechAddEngine,
            icon: const Icon(Icons.add_rounded),
            onPressed: editable ? _edit : null,
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: _issue != null
                ? EmptyPanel(
                    title: labels.appHomeStudio,
                    message: _issue!.profileMessage(labels),
                    action: FilledButton(
                      onPressed: _load,
                      child: Text(labels.retry),
                    ),
                  )
                : profiles == null
                ? const Center(child: CircularProgressIndicator())
                : ListView(
                    padding: Space.sheet,
                    children: [
                      Card(
                        color: colors.primaryContainer.withValues(alpha: .42),
                        elevation: 0,
                        child: ListTile(
                          leading: Icon(
                            Icons.graphic_eq_rounded,
                            color: colors.primary,
                          ),
                          title: Text(
                            active?.name ?? labels.speechDefaultVoice,
                          ),
                          subtitle: Text(
                            active == null
                                ? labels.speechSystemHint
                                : _description(active, labels),
                          ),
                        ),
                      ),
                      if (_busy) const LinearProgressIndicator(),
                      const SizedBox(height: Space.lg),
                      SectionHeader(labels.speechEngines),
                      SettingsGroup(
                        children: [
                          for (final profile in [null, ...profiles.items])
                            ListTile(
                              selected: active == profile,
                              enabled: editable,
                              leading: Icon(
                                active == profile
                                    ? Icons.radio_button_checked_rounded
                                    : Icons.radio_button_unchecked_rounded,
                              ),
                              title: Text(
                                profile?.name ?? labels.speechDefaultVoice,
                              ),
                              subtitle: Text(
                                profile == null
                                    ? labels.speechSystemHint
                                    : _description(profile, labels),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              onTap: editable ? () => _activate(profile) : null,
                              trailing: profile == null
                                  ? null
                                  : PopupMenuButton<_ProfileAction>(
                                      enabled: editable,
                                      tooltip: labels.speechOptions,
                                      onSelected: (action) => switch (action) {
                                        _ProfileAction.edit => _edit(profile),
                                        _ProfileAction.remove => _delete(
                                          profile,
                                        ),
                                      },
                                      itemBuilder: (_) => [
                                        PopupMenuItem(
                                          value: _ProfileAction.edit,
                                          child: Text(labels.edit),
                                        ),
                                        PopupMenuItem(
                                          value: _ProfileAction.remove,
                                          child: Text(labels.remove),
                                        ),
                                      ],
                                    ),
                            ),
                        ],
                      ),
                      const SizedBox(height: Space.md),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: FilledButton.tonalIcon(
                          onPressed: editable ? _edit : null,
                          icon: const Icon(Icons.add_rounded),
                          label: Text(labels.speechAdd),
                        ),
                      ),
                      if (active != null) ...[
                        const SizedBox(height: Space.lg),
                        SectionHeader(labels.speechSampleTest),
                        _SamplePanel(
                          server: active.server,
                          probe: widget.probe,
                          enabled: editable,
                        ),
                      ],
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

class _SamplePanel extends StatefulWidget {
  const _SamplePanel({
    required this.server,
    required this.probe,
    required this.enabled,
  });
  final SpeechServer server;
  final SpeechProbe? probe;
  final bool enabled;

  @override
  State<_SamplePanel> createState() => _SamplePanelState();
}

class _SamplePanelState extends State<_SamplePanel> {
  late final _probe = widget.probe ?? createSpeechProbe();
  final _sample = TextEditingController();
  bool _initialized = false;
  bool _empty = false;
  SpeechIssue? _issue;
  WaveMetadata? _result;
  int _revision = 0;
  bool _testing = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _sample.text = context.l10n.speechSampleText;
      _initialized = true;
    }
  }

  @override
  void didUpdateWidget(_SamplePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.server != widget.server) _reset();
  }

  void _reset() {
    _revision++;
    if (_testing) _probe.cancel();
    _testing = _empty = false;
    _result = null;
    _issue = null;
  }

  @override
  void dispose() {
    _reset();
    _sample.dispose();
    super.dispose();
  }

  Future<void> _test() async {
    final sample = _sample.text.trim();
    if (sample.isEmpty) {
      setState(() => _empty = true);
      return;
    }
    final server = widget.server;
    final revision = ++_revision;
    if (!await confirmSynthesis(context, server, sample: true) ||
        !mounted ||
        revision != _revision ||
        !widget.enabled) {
      return;
    }
    setState(() {
      _testing = true;
      _issue = null;
      _result = null;
    });
    try {
      final metadata = await _probe.probe(server, sample);
      if (mounted && revision == _revision) setState(() => _result = metadata);
    } on SynthesisFailure catch (error) {
      if (mounted && revision == _revision) {
        setState(() => _issue = error.issue);
      }
    } finally {
      if (mounted && revision == _revision) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final result = _result;
    return SettingsGroup(
      children: [
        Padding(
          padding: const EdgeInsets.all(Space.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _sample,
                enabled: widget.enabled && !_testing,
                minLines: 2,
                maxLines: 4,
                onChanged: (_) {
                  if (_empty || _issue != null || _result != null) {
                    setState(_reset);
                  }
                },
                decoration: InputDecoration(
                  labelText: labels.speechSample,
                  errorText: _empty ? labels.speechSampleHint : null,
                  errorMaxLines: 3,
                ),
              ),
              const SizedBox(height: Space.md),
              if (_testing) const LinearProgressIndicator(),
              FilledButton.icon(
                onPressed: _testing
                    ? () => setState(_reset)
                    : widget.enabled
                    ? _test
                    : null,
                icon: Icon(
                  _testing ? Icons.cancel_outlined : Icons.play_arrow_rounded,
                ),
                label: Text(_testing ? labels.cancel : labels.speechTest),
              ),
              if (_issue != null || result != null) ...[
                const SizedBox(height: Space.sm),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    _issue?.message(labels) ??
                        labels.speechMetadata(
                          result!.sampleRate,
                          result.channels,
                          result.bitsPerSample,
                          result.durationSeconds,
                          result.bytes,
                        ),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: _issue != null ? colors.error : colors.primary,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
