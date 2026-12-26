import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/speech.dart';
import '../domain/speech_server.dart';
import '../speech_services.dart';
import 'server_picker.dart';
import 'speech_messages.dart';
import 'voice_adjustments.dart';
import 'voice_picker.dart';

Future<void> showVoiceBench(BuildContext context, SpeechServer? server) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => StudioVoiceBench(server: server)),
    );

class StudioVoiceBench extends StatefulWidget {
  const StudioVoiceBench({
    super.key,
    this.name,
    required this.server,
    this.enabled = true,
  });
  final SpeechServer? server;
  final String? name;
  final bool enabled;

  @override
  State<StudioVoiceBench> createState() => _VoiceBenchState();
}

class _VoiceBenchState extends State<StudioVoiceBench> {
  final _filters = VoicePickerFilters();
  Completer<void>? _starting;
  late final TextEditingController _sample;
  late final StreamSubscription<SpeechState> _subscription;
  SpeechState? _state;
  String? _preview;
  bool _busy = false;
  bool _stopping = false;
  bool _initialized = false;

  @override
  void initState() {
    super.initState();
    _subscription = speechRepository.changes.listen(
      (state) {
        final starting = _starting;
        if (starting != null &&
            !starting.isCompleted &&
            state.phase != SpeechPhase.idle &&
            (state.chapterId == _preview || state.phase == SpeechPhase.failed)) {
          starting.complete();
        }
        final before = _state;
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
            if (_ours && (state.chapterId != _preview ||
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
          setState(() => _state = const SpeechState(phase: SpeechPhase.failed));
        }
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _sample = TextEditingController(text: context.l10n.speechSampleText);
      _initialized = true;
    }
  }

  bool get _ours => _preview != null && _state?.chapterId == _preview;
  bool get _idle =>
      _state?.phase == SpeechPhase.idle || _state?.phase == SpeechPhase.failed;

  void _stopPreview() {
    if (_ours && !_idle) {
      _preview = null;
      unawaited(
        speechRepository.command(SpeechAction.stop).catchError((Object _) {}),
      );
    }
  }

  @override
  void didUpdateWidget(StudioVoiceBench oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.server != oldWidget.server || !widget.enabled) _stopPreview();
  }

  @override
  void dispose() {
    _stopPreview();
    unawaited(_subscription.cancel());
    _sample.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() task) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await task();
    } catch (_) {
      if (mounted) notify(context, context.l10n.speechUnavailable);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancelSample() async {
    if (!_ours || _idle || _stopping) return;
    setState(() => _stopping = true);
    try {
      await speechRepository.command(SpeechAction.stop);
    } on Exception {
      if (mounted) notify(context, context.l10n.speechUnavailable);
    } finally {
      if (mounted) setState(() => _stopping = false);
    }
  }

  Future<void> _previewVoice() async {
    final server = widget.server;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final route = ModalRoute.of(context);
    final engine = _state?.engine;
    final voice = _state?.voice;
    final online = _state?.online;
    if (!_idle || security?.sealed == true || !widget.enabled) return;
    final s = context.l10n;
    final text = _sample.text.trim();
    if (text.isEmpty || text.length > 320) {
      notify(context, s.speechSampleHint);
      return;
    }
    if (server != null) {
      if (!await confirmSynthesis(context, server, sample: true)) return;
    } else if (_state?.online == true) {
      if (!await confirmReaderAction(
        context,
        s.listeningBench,
        s.speechShareSample,
        action: s.play,
      )) {
        return;
      }
    }
    // A consent dialog can outlive a profile, voice or foreground session.
    // Never redirect an approved sample to the newly selected destination.
    if (!mounted ||
        !_idle ||
        !widget.enabled ||
        route?.isCurrent != true ||
        security?.sealed == true ||
        security?.coverSession != session ||
        _sample.text.trim() != text ||
        widget.server != server ||
        _state?.engine != engine ||
        _state?.voice != voice ||
        _state?.online != online) {
      return;
    }
    final sample = Narration(
      title: s.listeningBench,
      text: text,
      remember: false,
      server: server,
    );
    // Platform command completion can precede the first playback event.
    // Keep voice changes and repeat taps locked across that gap.
    final starting = Completer<void>();
    _starting = starting;
    _preview = sample.id;
    try {
      await speechRepository.play(sample, offset: 0);
      if (mounted && _idle) {
        await starting.future.timeout(const Duration(seconds: 5));
      }
    } finally {
      _starting = null;
      if (!_ours || _idle) _preview = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final state = _state;
    final voices = voiceRepository;
    final server = widget.server;
    final blocked = !_idle && !_ours;
    final playingSample = _ours && !_idle;
    final VoidCallback? audition = !widget.enabled || _stopping || state == null
        ? null
        : playingSample
        ? _cancelSample
        : _busy || blocked
        ? null
        : () => _run(_previewVoice);
    final voiceName = state == null || state.voice.isEmpty
        ? s.systemDefault
        : state.voices[state.voice] ?? state.voice;
    final pickVoice = !widget.enabled || _busy || !_idle ||
            state == null || voices == null || server != null
        ? null
        : () => showVoicePicker(
            context,
            repository: voices,
            engine: state.engine,
            voice: state.voice,
            filters: _filters,
            active: () => mounted && widget.enabled &&
                widget.server == null && _idle,
          );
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
              Text(
                name,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: colors.onPrimary,
                ),
              ),
              if (server == null && voices != null && state != null)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: colors.onPrimary,
                    ),
                    onPressed: pickVoice,
                    icon: const Icon(Icons.record_voice_over_outlined),
                    label: Text(voiceName),
                  ),
                ),
              const SizedBox(height: Space.sm),
              TextField(
                controller: _sample,
                enabled: !_busy && _idle && widget.enabled,
                minLines: 1,
                maxLines: 3,
                maxLength: 320,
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
                      playingSample ? Icons.stop_rounded : Icons.play_arrow_rounded,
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
                  if (server == null && voices != null)
                    ActionTile(
                      icon: Icons.record_voice_over_outlined,
                      title: s.voice,
                      subtitle: voiceName,
                      onTap: pickVoice,
                    )
                  else if (server != null)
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
                    enabled: !_busy && _idle,
                    minLines: 2,
                    maxLines: 5,
                    maxLength: 320,
                    decoration: InputDecoration(labelText: s.speechSample),
                  ),
                  if (blocked) Text(s.speechStopToChange),
                  if (state.phase == SpeechPhase.failed)
                    Text(state.serverIssue?.message(s) ?? s.speechUnavailable),
                  FilledButton.icon(
                    onPressed: audition,
                    icon: Icon(
                      playingSample ? Icons.stop_rounded : Icons.play_arrow_rounded,
                    ),
                    label: Text(playingSample ? s.stop : s.play),
                  ),
                  VoiceAdjustments(
                    state: state,
                    server: server,
                    awaiting: _busy || blocked,
                    repository: speechRepository,
                    run: _run,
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
    if (widget.server != oldWidget.server) _saved = speechKeys.has(widget.server);
  }

  Future<void> _edit(bool saved) async {
    final server = widget.server;
    final owner = SecurityScope.maybeOf(context);
    final session = owner?.coverSession;
    final route = ModalRoute.of(context);
    bool current() => mounted && widget.server == server &&
        route?.isCurrent == true && owner?.sealed != true &&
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
              SelectableText(
                        server.address,
                textDirection: TextDirection.ltr,
              ),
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
        onTap: snapshot.connectionState == ConnectionState.done && snapshot.hasData
            ? () => _edit(snapshot.requireData)
            : null,
      ),
    );
  }
}
