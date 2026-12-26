import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../plugins/plugin_scope.dart';
import '../../plugins/presentation/plugin_preset_picker.dart';
import '../../security/security_controller.dart';
import '../domain/listening_preferences.dart';
import '../domain/speech_server.dart';
import '../speech_services.dart';
import 'listening_appearance.dart';
import 'audio_cache_page.dart';
import 'voice_bench.dart';
import 'server_picker.dart';
import 'speech_messages.dart';

part 'studio_models.dart';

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
  AudioStudioStore get _store => widget.store ?? audioStudioStore;
  int _generation = 0;
  SpeechProfiles? _profiles;
  SpeechIssue? _issue;
  bool _busy = false;
  int _tab = 0;

  @override
  void didUpdateWidget(AudioStudioPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.store != oldWidget.store) {
      _profiles = null;
      _load();
    }
  }

  bool Function() _session() {
    final owner = SecurityScope.maybeOf(context);
    final session = owner?.coverSession;
    final generation = _generation;
    return () => mounted && generation == _generation &&
        owner?.sealed != true && owner?.coverSession == session;
  }

  @override
  void initState() {
    super.initState();
    listeningPreferences.load();
    _load();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _issue = null;
    });
    try {
      final result = await _store.load();
      if (mounted && generation == _generation) setState(() => _profiles = result);
    } on SynthesisFailure catch (failure) {
      if (mounted && generation == _generation) setState(() => _issue = failure.issue);
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  Future<void> _change(
    Future<SpeechProfiles> Function(int revision) action, {
    required bool updatePlayer,
    required String feedback,
  }) async {
    final current = _session();
    final generation = _generation;
    final route = ModalRoute.of(context);
    if (_busy || !current() || route?.isCurrent != true) return;
    setState(() => _busy = true);
    try {
      final result = await action(_profiles!.revision);
      if (!mounted || generation != _generation) return;
      setState(() => _profiles = result);
      if (!current() || route?.isCurrent != true) return;
      if (updatePlayer) widget.onServerSelected?.call(result.active?.server);
      notify(context, feedback);
    } on SynthesisFailure catch (failure) {
      if (!mounted || !current()) return;
      notify(context, failure.issue.profileMessage(context.l10n));
      if (failure.issue == SpeechIssue.stale) await _load();
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  Future<void> _activate(AudioEngineProfile? profile) async {
    if (profile != null && _profiles?.items.contains(profile) != true) return;
    final s = context.l10n;
    await _change(
      (revision) => _store.select(profile?.id, expectedRevision: revision),
      updatePlayer: true,
      feedback: s.speechSelected(profile?.name ?? s.speechDefaultVoice),
    );
  }

  Future<void> _delete(AudioEngineProfile profile) async {
    final current = _session();
    final profiles = _profiles;
    if (!current() || profiles?.items.contains(profile) != true) return;
    final s = context.l10n;
    if (!await confirmReaderAction(
          context,
          s.speechRemoveEngine(profile.name),
          s.speechRemoveHint,
        ) ||
        !mounted || !current() || profiles != _profiles) {
      return;
    }
    await _change(
      (revision) => _store.delete(profile.id, expectedRevision: revision),
      updatePlayer: _profiles!.activeId == profile.id,
      feedback: s.speechRemoved(profile.name),
    );
  }

  Future<void> _edit([AudioEngineProfile? previous]) async {
    final current = _session();
    if (_busy || !current() || _profiles == null) return;
    final profiles = _profiles!;
    if (previous != null && previous.id.isNotEmpty &&
        !profiles.items.contains(previous)) return;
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
            if (!current() || profiles != _profiles) {
              throw const SynthesisFailure('profile', null, SpeechIssue.stale);
            }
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
    if (!mounted || !current() || profiles != _profiles) return;
    if (stale) return _load();
    if (result == null) return;
    setState(() => _profiles = result);
    if (previous != null && previous.id == result.activeId) {
      widget.onServerSelected?.call(result.active?.server);
    }
    notify(context, context.l10n.speechSaved(savedName));
    if (previous != null && previous.id.isEmpty) {
      final added = result.items
          .where((item) => !profiles.items.any((old) => old.id == item.id))
          .firstOrNull;
      if (added != null &&
          await confirmReaderAction(
            context,
            context.l10n.studioUseModel,
            [added.name, added.server.address].join('\n'),
            action: context.l10n.select,
          ) &&
          mounted && current() && _profiles == result) {
        await _activate(added);
      }
    }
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
    final profiles = _profiles;
    final active = profiles?.active;
    final editable = profiles != null && !_busy && _issue == null;
    return Scaffold(
      appBar: AppBar(
        title: Text(labels.studioTitle),
        actions: [
          IconButton(
            tooltip: labels.listeningPlayback,
            icon: const Icon(Icons.tune_rounded),
            onPressed: () async {
              await listeningPreferences.load();
              if (!context.mounted) return;
              await Navigator.of(context).push<void>(
                MaterialPageRoute(builder: (_) => const _PlaybackDefaults()),
              );
            },
          ),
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
                      if (speechSupported)
                        StudioVoiceBench(
                          key: ValueKey((active?.id, profiles.revision)),
                          server: active?.server,
                          name: active?.name ?? labels.speechDefaultVoice,
                          enabled: editable,
                        ),
                      const SizedBox(height: Space.md),
                      DefaultTabController(
                        length: 4,
                        initialIndex: _tab,
                        child: TabBar(
                          isScrollable: true,
                          tabAlignment: TabAlignment.start,
                          onTap: (value) => setState(() => _tab = value),
                          tabs: [
                            Tab(text: labels.studioVoices),
                            Tab(text: labels.studioModels),
                            Tab(text: labels.studioPlayback),
                            Tab(text: labels.studioHighlights),
                          ],
                        ),
                      ),
                      if (_busy) const LinearProgressIndicator(),
                      const SizedBox(height: Space.md),
                      if (_tab == 1)
                        _CloudModels(
                          profiles: profiles,
                          editable: editable,
                          edit: _edit,
                          select: _activate,
                          remove: _delete,
                        )
                      else if (_tab >= 2)
                        _PlaybackDefaults(key: ValueKey(_tab), section: _tab)
                      else ...[
                        ActionTile(
                          icon: Icons.record_voice_over_outlined,
                          title: labels.listeningBench,
                          subtitle: active?.name ?? labels.speechDefaultVoice,
                          onTap: editable && speechSupported
                              ? () => showVoiceBench(context, active?.server)
                              : null,
                        ),
                        if (active?.server.kind == ServerKind.openai)
                          SpeechKeyTile(
                            key: ObjectKey(active!.server),
                            server: active.server,
                          ),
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
                                onTap: editable
                                    ? () => _activate(profile)
                                    : null,
                                trailing: profile == null
                                    ? null
                                    : PopupMenuButton<_ProfileAction>(
                                        enabled: editable,
                                        tooltip: labels.speechOptions,
                                        onSelected: (action) =>
                                            switch (action) {
                                              _ProfileAction.edit => _edit(
                                                profile,
                                              ),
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
    if (oldWidget.server != widget.server || !widget.enabled) _reset();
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
    if (_testing || !widget.enabled) return;
    final owner = SecurityScope.maybeOf(context);
    final session = owner?.coverSession;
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
        _sample.text.trim() != sample ||
        !widget.enabled) {
      return;
    }
    setState(() {
      _testing = true;
      _issue = null;
      _result = null;
    });
    void revoke() {
      if (mounted && revision == _revision &&
          (owner?.sealed == true || owner?.coverSession != session)) {
        setState(_reset);
      }
    }
    owner?.addListener(revoke);
    try {
      final metadata = await _probe.probe(server, sample);
      if (mounted && revision == _revision) setState(() => _result = metadata);
    } on SynthesisFailure catch (error) {
      if (mounted && revision == _revision) {
        setState(() => _issue = error.issue);
      }
    } finally {
      owner?.removeListener(revoke);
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

class _PlaybackDefaults extends StatefulWidget {
  const _PlaybackDefaults({super.key, this.section});
  final int? section;

  @override
  State<_PlaybackDefaults> createState() => _PlaybackDefaultsState();
}

class _PlaybackDefaultsState extends State<_PlaybackDefaults> {
  final _prefs = listeningPreferences;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _prefs.load().then((_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _save(Future<void> Function() action) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await action();
    } on ListeningSaveFailure {
      if (mounted) notify(context, context.l10n.listeningSaveFailed);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final options = _prefs.value;
    Widget presets(
      String title,
      int current,
      Future<void> Function(int) save,
    ) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleSmall),
        Wrap(
          spacing: Space.sm,
          children: [
            for (final limit in ListeningOptions.mergePresets)
              ChoiceChip(
                label: Text(limit == 0 ? s.off : s.formatNumber(limit)),
                selected: limit == current,
                onSelected: _saving
                    ? null
                    : (selected) {
                        if (selected) _save(() => save(limit));
                      },
              ),
          ],
        ),
      ],
    );
    Widget toggle(
      String title,
      bool enabled,
      Future<void> Function(bool) change,
    ) => SwitchListTile.adaptive(
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      value: enabled,
      onChanged: _saving ? null : (v) => _save(() => change(v)),
    );
    final controls = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.section != 3) ...[
          toggle(
            s.autoNextChapter,
            options.autoNext,
            (v) => _prefs.update(autoNext: v),
          ),
          toggle(
            s.speechFollow,
            options.followSpeech,
            (v) => _prefs.update(followSpeech: v),
          ),
          toggle(
            s.ttsPauseOnExit,
            options.pauseOnExit,
            (v) => _prefs.update(pauseOnExit: v),
          ),
          toggle(s.pageMode, options.paged, (v) => _prefs.update(paged: v)),
          toggle(
            s.immersiveMode,
            options.immersive,
            (v) => _prefs.update(immersive: v),
          ),
          const Divider(),
          Text(s.listeningMergeHint),
          const SizedBox(height: Space.md),
          presets(
            s.listeningNativeMerge,
            options.nativeMerge,
            (v) => _prefs.update(nativeMerge: v),
          ),
          presets(
            s.listeningRemoteMerge,
            options.remoteMerge,
            (v) => _prefs.update(remoteMerge: v),
          ),
          const Divider(),
          ActionTile(
            icon: Icons.audio_file_outlined,
            title: s.listeningCache,
            onTap: () => showAudioCache(context),
          ),
        ],
        if (widget.section != 2) ...[
          HighlightControls(prefs: _prefs, awaiting: _saving, run: _save),
          const Divider(),
          AbsorbPointer(
            absorbing: _saving,
            child: ListeningPalette(
              options: options,
              save: (style) => _save(() => _prefs.update(style: style)),
            ),
          ),
        ],
      ],
    );
    if (widget.section != null) return controls;
    return Scaffold(
      appBar: AppBar(title: Text(s.listeningPlayback)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(padding: Space.sheet, children: [controls]),
          ),
        ),
      ),
    );
  }
}
