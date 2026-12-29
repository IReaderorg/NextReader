import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/speech.dart';
import '../domain/speech_server.dart';
import '../domain/voices.dart' show VoiceAudition;
import '../domain/playback.dart' show LocalSpeechQueue;
import '../speech_services.dart';
import 'server_picker.dart';
import 'speech_messages.dart';
import 'voice_adjustments.dart';
import 'voice_picker.dart';

/// Shared only by the two presentations of the same Studio session.
class StudioVoiceDraft {
  final sample = TextEditingController();
  final filters = VoicePickerFilters();
  SpeechProfiles? _profiles;
  AudioEngineProfile? alternative;
  bool hasAlternative = false;
  bool comparing = false;
  bool _initialized = false;
  int revision = 0;

  void initialize(String initial) {
    if (_initialized) return;
    sample.text = initial;
    _initialized = true;
  }

  void bind(SpeechProfiles? profiles) {
    if (identical(profiles, _profiles)) return;
    _profiles = profiles;
    alternative = null;
    hasAlternative = false;
    comparing = false;
    revision++;
  }

  void reset() {
    bind(null);
    revision++;
    filters.clear();
    sample.clear();
    _initialized = false;
  }

  void dispose() {
    revision++;
    sample.dispose();
  }
}

Future<void> showVoiceBench(
  BuildContext context,
  SpeechServer? server, {
  StudioVoiceDraft? draft,
  SpeechProfiles? profiles,
  bool Function()? current,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) => StudioVoiceBench(
      server: server,
      draft: draft,
      profiles: profiles,
      current: current,
    ),
  ),
);

class StudioVoiceBench extends StatefulWidget {
  const StudioVoiceBench({
    super.key,
    this.name,
    this.draft,
    this.profiles,
    this.current,
    required this.server,
    this.enabled = true,
  });
  final SpeechServer? server;
  final String? name;
  final StudioVoiceDraft? draft;
  final SpeechProfiles? profiles;
  final bool Function()? current;
  final bool enabled;

  @override
  State<StudioVoiceBench> createState() => _VoiceBenchState();
}

class _VoiceBenchState extends State<StudioVoiceBench> {
  late final _draft = widget.draft ?? StudioVoiceDraft();
  TextEditingController get _sample => _draft.sample;
  SpeechServer? get _target =>
      _draft.comparing ? _draft.alternative?.server : widget.server;
  int get _sampleLimit => _target == null && voiceRepository is VoiceAudition
      ? voiceAuditionLimit
      : 320;
  late final AppLifecycleListener _lifecycle;
  final _revision = ValueNotifier<int>(0);
  bool _cancelPending = false;
  Completer<void>? _starting;
  late final StreamSubscription<SpeechState> _subscription;
  SpeechState? _state;
  String? _preview;
  bool _busy = false;
  bool _stopping = false;

  @override
  void initState() {
    super.initState();
    _draft.bind(widget.profiles);
    _lifecycle = AppLifecycleListener(onInactive: _revoke);
    _subscription = speechRepository.changes.listen(
      (state) {
        final starting = _starting;
        if (starting != null &&
            !starting.isCompleted &&
            state.phase != SpeechPhase.idle &&
            (state.chapterId == _preview ||
                state.phase == SpeechPhase.failed)) {
          starting.complete();
        }
        if (_cancelPending &&
            state.chapterId == _preview &&
            state.phase != SpeechPhase.idle &&
            state.phase != SpeechPhase.failed) {
          _cancelPending = false;
          _stopPreview(state);
        }
        if (!mounted) return;
        final before = _state;
        // A system voice can change while the bench stays idle. Revoke
        // the picker audition as soon as its original choice is stale.
        if (before?.chapterId != state.chapterId ||
            before?.phase != state.phase ||
            before?.engine != state.engine ||
            before?.voice != state.voice ||
            before?.online != state.online) {
          _revision.value++;
        }
        if (before != null &&
            before.phase == state.phase &&
            before.chapterId == state.chapterId &&
            before.rate == state.rate &&
            before.pitch == state.pitch &&
            before.online == state.online &&
            before.voice == state.voice &&
            before.engine == state.engine &&
            before.voices[before.voice] == state.voices[state.voice] &&
            before.serverIssue == state.serverIssue) {
          return;
        }
        if (mounted) {
          setState(() {
            if (_ours &&
                (state.chapterId != _preview ||
                    state.phase == SpeechPhase.idle ||
                    state.phase == SpeechPhase.failed)) {
              _preview = null;
            }
            _state = state;
          });
        }
      },
      onError: (Object _) {
        if (mounted) {
          _revision.value++;
          setState(() => _state = null);
        }
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _draft.initialize(context.l10n.speechSampleText);
    if (SecurityScope.maybeOf(context)?.sealed == true ||
        (ModalRoute.isCurrentOf(context) == false && _preview != null)) {
      _revoke();
    }
  }

  bool get _ours => _preview != null && _state?.chapterId == _preview;
  bool get _idle =>
      _state?.phase == SpeechPhase.idle || _state?.phase == SpeechPhase.failed;

  // The local device can publish a newer session before its queued stream
  // callback reaches this bench, including during disposal.
  SpeechState? _reported(SpeechState? fallback) {
    final device = speechRepository;
    return device is LocalSpeechQueue
        ? device.latestSpeech ?? fallback
        : fallback;
  }

  bool get _sameVoice {
    final shown = _state;
    final live = _reported(shown);
    return shown != null &&
        live != null &&
        shown.chapterId == live.chapterId &&
        shown.phase == live.phase &&
        shown.engine == live.engine &&
        shown.voice == live.voice &&
        shown.online == live.online;
  }

  bool _playingPreview(SpeechState? event) {
    final live = _reported(event);
    return _preview != null &&
        live != null &&
        live.chapterId == _preview &&
        live.phase != SpeechPhase.idle &&
        live.phase != SpeechPhase.failed;
  }

  void _stopPreview(SpeechState? event) {
    final stop = !_stopping && _playingPreview(event);
    _preview = null;
    if (stop) {
      unawaited(
        speechRepository.command(SpeechAction.stop).catchError((Object _) {}),
      );
    }
  }

  void _revoke() {
    _revision.value++;
    if (_starting != null && _preview != null && !_ours) _cancelPending = true;
    if (_ours && !_idle) _stopPreview(_state);
  }

  @override
  void didUpdateWidget(StudioVoiceBench oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.server != oldWidget.server ||
        !widget.enabled ||
        !identical(widget.profiles, oldWidget.profiles)) {
      _revoke();
      _draft.bind(widget.profiles);
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _revoke();
    _revision.dispose();
    if (_cancelPending) {
      // A late start needs its own acknowledgement before a global Stop
      // is safe. Keep observing only for the existing startup window.
      unawaited(
        _starting!.future
            .timeout(const Duration(seconds: 5), onTimeout: () {})
            .whenComplete(_subscription.cancel),
      );
    } else {
      unawaited(_subscription.cancel());
    }
    if (widget.draft == null) _draft.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() task) async {
    if (!mounted || _busy || _stopping || !_idle) return;
    final current = _guard();
    if (!current() || ModalRoute.isCurrentOf(context) != true) return;
    setState(() => _busy = true);
    try {
      await task();
    } catch (_) {
      if (mounted && current() && ModalRoute.isCurrentOf(context) == true) {
        notify(context, context.l10n.speechUnavailable);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancelSample() async {
    if (!mounted ||
        !_ours ||
        _idle ||
        _stopping ||
        !_playingPreview(_state) ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final current = _guard();
    if (!current()) return;
    setState(() => _stopping = true);
    try {
      await speechRepository.command(SpeechAction.stop);
    } on Exception {
      if (mounted && current() && ModalRoute.isCurrentOf(context) == true) {
        notify(context, context.l10n.speechUnavailable);
      }
    } finally {
      if (mounted) setState(() => _stopping = false);
    }
  }

  bool Function() _guard() {
    final revision = _revision.value;
    final draftRevision = _draft.revision;
    final owner = SecurityScope.maybeOf(context);
    final session = owner?.coverSession;
    final server = _target;
    final profiles = widget.profiles;
    return () =>
        mounted &&
        widget.enabled &&
        widget.current?.call() != false &&
        _sameVoice &&
        revision == _revision.value &&
        _draft.revision == draftRevision &&
        identical(_target, server) &&
        identical(widget.profiles, profiles) &&
        identical(owner, SecurityScope.maybeOf(context)) &&
        owner?.sealed != true &&
        owner?.coverSession == session &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  }

  Future<void> _previewVoice() async {
    final server = _target;
    final current = _guard();
    final route = ModalRoute.of(context);
    if (!current() || !_idle || route?.isCurrent != true) return;
    final s = context.l10n;
    final text = _sample.text.trim();
    if (text.isEmpty || text.length > _sampleLimit) {
      notify(context, s.speechSampleHint);
      return;
    }
    if (server != null) {
      if (!await confirmSynthesis(
        context,
        server,
        sample: true,
        sampleText: text,
      )) {
        return;
      }
    } else if (_state?.online == true) {
      if (!await confirmReaderAction(
        context,
        s.listeningBench,
        [s.speechShareSample, _voiceLabel(s, null), text].join('\n\n'),
        action: s.play,
      )) {
        return;
      }
    }
    // A consent dialog can outlive a profile, voice or foreground session.
    // Never redirect an approved sample to the newly selected destination.
    if (!mounted ||
        !current() ||
        !_idle ||
        route?.isCurrent != true ||
        _sample.text.trim() != text) {
      return;
    }
    final profile = _draft.comparing
        ? _draft.alternative
        : widget.profiles?.active;
    final sample = Narration(
      title: s.readerOptionValue(
        s.listeningBench,
        server == null
            ? _voiceLabel(s, null)
            : profile?.name ?? server.kind.label(s),
      ),
      text: text,
      remember: false,
      server: server,
    );
    // Platform command completion can precede the first playback event.
    // Keep voice changes and repeat taps locked across that gap.
    final starting = Completer<void>();
    _starting = starting;
    _cancelPending = false;
    _preview = sample.id;
    try {
      await speechRepository.play(sample, offset: 0);
      if (!starting.isCompleted) {
        await starting.future.timeout(const Duration(seconds: 5));
      }
    } finally {
      _starting = null;
      _cancelPending = false;
      if (!_ours || _idle) _preview = null;
    }
  }

  String _voiceLabel(AppStrings s, AudioEngineProfile? profile) {
    if (profile != null) {
      final server = profile.server;
      return [
        profile.name,
        if (server.speaker.isNotEmpty) server.speaker,
        if (server.kind == ServerKind.openai) server.model,
      ].join(' · ');
    }
    final state = _state;
    final voice = state == null || state.voice.isEmpty
        ? s.systemDefault
        : state.voices[state.voice] ?? state.voice;
    return s.readerOptionValue(s.speechSystemTts, voice);
  }

  Future<void> _compare(SpeechProfiles profiles) async {
    if (_busy || _stopping || !_idle) return;
    final current = _guard();
    if (!current()) return;
    final s = context.l10n;
    final result = await chooseVoiceProfile(
      context,
      title: s.listeningFlowCompare,
      hint: s.listeningFlowPreviewHint,
      choices: [null, ...profiles.items],
      active: profiles.active,
      comparing: _draft.comparing,
      selected: _draft.comparing ? _draft.alternative : null,
      label: (profile) => _voiceLabel(s, profile),
    );
    if (!mounted ||
        result == null ||
        !current() ||
        !_idle ||
        _busy ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final choice = result.profile;
    setState(() {
      _draft.comparing = !identical(choice, profiles.active);
      if (_draft.comparing) {
        _draft.hasAlternative = true;
        _draft.alternative = choice;
      }
      _draft.revision++;
    });
  }

  Widget _comparison(AppStrings s, SpeechProfiles profiles, {Color? color}) {
    final canChoose = widget.enabled && !_busy && !_stopping && _idle;
    final other = _draft.comparing ? profiles.active : _draft.alternative;
    final style = TextButton.styleFrom(foregroundColor: color);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          liveRegion: true,
          child: Text(
            s.readerOptionValue(
              _draft.comparing ? s.listeningFlowPreviewVoice : s.currentEngine,
              _voiceLabel(
                s,
                _draft.comparing ? _draft.alternative : profiles.active,
              ),
            ),
            style: TextStyle(color: color),
          ),
        ),
        Wrap(
          children: [
            TextButton.icon(
              style: style,
              onPressed: canChoose ? () => _compare(profiles) : null,
              icon: const Icon(Icons.compare_arrows_rounded),
              label: Text(s.listeningFlowCompare),
            ),
            if (_draft.hasAlternative)
              TextButton.icon(
                style: style,
                onPressed: canChoose
                    ? () => setState(() {
                        _draft.comparing = !_draft.comparing;
                        _draft.revision++;
                      })
                    : null,
                icon: const Icon(Icons.swap_horiz_rounded),
                label: Text(
                  s.readerOptionValue(
                    _draft.comparing
                        ? s.currentEngine
                        : s.listeningFlowPreviewVoice,
                    _voiceLabel(s, other),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final current = _guard();
    final state = _state;
    final voices = voiceRepository;
    final server = _target;
    final profiles = widget.profiles;
    final compare = profiles != null && profiles.items.isNotEmpty;
    final blocked = !_idle && !_ours;
    final playingSample = _ours && !_idle;
    final VoidCallback? audition = !widget.enabled || _stopping || state == null
        ? null
        : playingSample
        ? _cancelSample
        : _busy || blocked
        ? null
        : () {
            if (current()) unawaited(_run(_previewVoice));
          };
    final voiceName = state == null || state.voice.isEmpty
        ? s.systemDefault
        : state.voices[state.voice] ?? state.voice;
    final pickVoice =
        !widget.enabled ||
            _busy ||
            _stopping ||
            !_idle ||
            state == null ||
            voices == null ||
            server != null ||
            _draft.comparing
        ? null
        : () {
            if (!current()) return;
            unawaited(
              showVoicePicker(
                context,
                repository: voices,
                engine: state.engine,
                voice: state.voice,
                filters: _draft.filters,
                sample: _sample,
                invalidated: _revision,
                active: () =>
                    current() &&
                    _idle &&
                    !_busy &&
                    !_stopping &&
                    _starting == null &&
                    _preview == null,
              ),
            );
          };
    if (widget.name case final name?) {
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final canPitch =
          server == null || theme.platform == TargetPlatform.android;
      return Card(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: colors.primary,
        child: Padding(
          padding: const EdgeInsets.all(Space.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (compare)
                _comparison(s, profiles, color: colors.onPrimary)
              else
                Text(
                  name,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: colors.onPrimary,
                  ),
                ),
              if (server == null &&
                  !_draft.comparing &&
                  voices != null &&
                  state != null)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: colors.onPrimary,
                    ),
                    onPressed: pickVoice,
                    icon: const Icon(Icons.record_voice_over_outlined),
                    label: Text(compare ? s.selectVoice : voiceName),
                  ),
                ),
              const SizedBox(height: Space.sm),
              TextField(
                controller: _sample,
                enabled: !_busy && _idle && widget.enabled,
                minLines: 1,
                maxLines: 3,
                maxLength: _sampleLimit,
                decoration: InputDecoration(
                  labelText: s.speechSample,
                  counterText: '',
                  filled: true,
                  fillColor: colors.surface,
                ),
              ),
              const SizedBox(height: Space.sm),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (state != null)
                    Text(
                      canPitch
                          ? s.studioRatePitch(
                              state.rate.toStringAsFixed(2),
                              state.pitch.toStringAsFixed(2),
                            )
                          : s.studioRate(state.rate.toStringAsFixed(2)),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colors.onPrimary,
                      ),
                    ),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: colors.onPrimary,
                    ),
                    onPressed: audition,
                    icon: Icon(
                      playingSample
                          ? Icons.stop_rounded
                          : Icons.play_arrow_rounded,
                    ),
                    label: Text(_ours && !_idle ? s.stop : s.studioTest),
                  ),
                ],
              ),
              if (state?.phase == SpeechPhase.failed || blocked)
                Text(
                  blocked
                      ? s.speechStopToChange
                      : state?.serverIssue?.message(s) ?? s.speechUnavailable,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onPrimary,
                  ),
                ),
            ],
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: Text(s.listeningBench)),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: Space.sheet,
              children: [
                if (state == null)
                  const LinearProgressIndicator()
                else ...[
                  if (compare) _comparison(s, profiles),
                  if (server == null && !_draft.comparing && voices != null)
                    ActionTile(
                      icon: Icons.record_voice_over_outlined,
                      title: s.voice,
                      subtitle: voiceName,
                      onTap: pickVoice,
                    )
                  else if (server != null && !compare)
                    ListTile(
                      title: Text(server.kind.label(s)),
                      subtitle: Text(
                        [
                          server.address,
                          if (server.model.isNotEmpty) server.model,
                          if (server.speaker.isNotEmpty) server.speaker,
                        ].join('\n'),
                      ),
                    ),
                  TextField(
                    controller: _sample,
                    enabled: widget.enabled && !_busy && !_stopping && _idle,
                    minLines: 2,
                    maxLines: 5,
                    maxLength: _sampleLimit,
                    decoration: InputDecoration(labelText: s.speechSample),
                  ),
                  if (blocked) Text(s.speechStopToChange),
                  if (state.phase == SpeechPhase.failed)
                    Text(state.serverIssue?.message(s) ?? s.speechUnavailable),
                  FilledButton.icon(
                    onPressed: audition,
                    icon: Icon(
                      playingSample
                          ? Icons.stop_rounded
                          : Icons.play_arrow_rounded,
                    ),
                    label: Text(playingSample ? s.stop : s.play),
                  ),
                  VoiceAdjustments(
                    state: state,
                    server: server,
                    awaiting:
                        !widget.enabled ||
                        _busy ||
                        _stopping ||
                        blocked ||
                        playingSample ||
                        _draft.comparing,
                    repository: speechRepository,
                    run: (adjust) async {
                      if (current() && !_draft.comparing) await _run(adjust);
                    },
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

class SpeechKeyTile extends StatefulWidget {
  const SpeechKeyTile({super.key, required this.server});
  final SpeechServer server;

  @override
  State<SpeechKeyTile> createState() => _SpeechKeyTileState();
}

class _SpeechKeyTileState extends State<SpeechKeyTile> {
  late Future<bool> _saved = speechKeys.has(widget.server);

  @override
  void didUpdateWidget(SpeechKeyTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.server != oldWidget.server) {
      _saved = speechKeys.has(widget.server);
    }
  }

  Future<void> _edit(bool saved) async {
    final server = widget.server;
    final owner = SecurityScope.maybeOf(context);
    final session = owner?.coverSession;
    final route = ModalRoute.of(context);
    bool current() =>
        mounted &&
        widget.server == server &&
        route?.isCurrent == true &&
        owner?.sealed != true &&
        owner?.coverSession == session;
    if (!current()) return;
    final s = context.l10n;
    var secret = '';
    try {
      final remove = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(s.listeningKey),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(server.address, textDirection: TextDirection.ltr),
              Text(s.listeningKeyScope),
              TextField(
                onChanged: (value) => secret = value,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                maxLength: 4096,
                decoration: InputDecoration(labelText: s.listeningKey),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s.cancel),
            ),
            if (saved)
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(s.remove),
              ),
            FilledButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(s.save),
            ),
          ],
        ),
      );
      if (!current() || remove == null) return;
      await speechKeys.replace(server, remove ? null : secret.trim());
      if (current()) setState(() => _saved = speechKeys.has(server));
    } on SynthesisFailure catch (failure) {
      if (mounted && current()) notify(context, failure.issue.message(s));
    } finally {
      secret = '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    if (!speechKeys.supports(widget.server)) {
      return Text(s.listeningKeyUnavailable);
    }
    return FutureBuilder<bool>(
      future: _saved,
      builder: (context, snapshot) => ActionTile(
        icon: Icons.key_rounded,
        title: s.listeningKey,
        subtitle: snapshot.hasError
            ? s.speechStorage
            : snapshot.data == true
            ? s.listeningKeySaved
            : s.listeningKeyScope,
        onTap:
            snapshot.connectionState == ConnectionState.done && snapshot.hasData
            ? () => _edit(snapshot.requireData)
            : null,
      ),
    );
  }
}
