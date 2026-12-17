import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/voices.dart';
import '../domain/listening_preferences.dart';
import 'voice_picker.dart';
import 'sleep_timer.dart';
import '../domain/narration_sequence.dart';
import '../domain/playback.dart';
import '../domain/speech.dart';
import '../speech_services.dart';

export '../domain/speech.dart' show Narration, NarrationLoader;
export '../speech_services.dart' show speechSupported, leavingSpeechReader;
export 'spoken_paragraph.dart' show spokenParagraphs;

Future<void> showSpeechSheet(
  BuildContext context, {
  required String title,
  required String text,
  NarrationLoader? loadNextChapter,
  bool Function(int offset)? chapterAvailable,
}) async {
  if (!speechSupported) return;
  await listeningPreferences.load();
  if (!context.mounted) return;
  await sheet<void>(
    context,
    SpeechSheet(
      chapter: Narration(title: title, text: text),
      repository: speechRepository,
      sequence: speechSequence,
      voiceManager: voiceRepository,
      preferences: listeningPreferences,
      loadNextChapter: loadNextChapter,
      chapterAvailable: chapterAvailable,
    ),
  );
}

class SpeechSheet extends StatefulWidget {
  const SpeechSheet({
    super.key,
    required this.chapter,
    required this.repository,
    this.loadNextChapter,
    this.chapterAvailable,
    this.sequence,
    this.voiceManager,
    this.preferences,
  });
  final Narration chapter;
  final SpeechRepository repository;
  final NarrationLoader? loadNextChapter;
  final bool Function(int offset)? chapterAvailable;
  final NarrationSequence? sequence;
  final VoiceRepository? voiceManager;
  final ListeningPreferences? preferences;

  @override
  State<SpeechSheet> createState() => _SpeechSheetState();
}

class _SpeechSheetState extends State<SpeechSheet> {
  String? _failure;
  bool _busy = false;
  bool? _continue;
  late final _sequence =
      widget.sequence ?? NarrationSequence(widget.repository);
  late final StreamSubscription<void> _updates;

  @override
  void initState() {
    super.initState();
    _continue = widget.preferences?.value.autoNext;
    _updates = _sequence.updates.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    unawaited(_updates.cancel());
    super.dispose();
  }

  Future<void> _toggle(SpeechState state, bool continued) async {
    final chapter = widget.chapter;
    final loader = widget.loadNextChapter;
    final toggle = ToggleNarration(widget.repository);
    final starting =
        state.actionFor(chapter, continued: continued) == SpeechAction.start;
    if (starting) await _sequence.disable();
    await toggle(chapter, state, continued: continued);
    if (starting && _continue == true && loader != null) {
      unawaited(_sequence.enable(chapter.id, loader));
    }
  }

  Future<void> _setContinuous(bool value, SpeechState state, bool same) async {
    await widget.preferences?.update(autoNext: value);
    _continue = value;
    if (!same) return;
    final offset = _sequence.offsetFor(widget.chapter.id, state.chapterId);
    if (value || offset != 0) {
      await _sequence.enable(
        state.chapterId!,
        widget.loadNextChapter!,
        current: state,
        origin: widget.chapter.id,
        offset: offset,
        automatic: value,
      );
    } else {
      await _sequence.disable();
    }
  }

  Future<void> _jump(SpeechState state, int direction) async {
    final moved = await _sequence.jump(
      origin: widget.chapter.id,
      after: state.chapterId!,
      direction: direction,
      load: widget.loadNextChapter!,
      available: widget.chapterAvailable!,
      automatic: _continue ?? _sequence.automatic,
      active: () => mounted,
    );
    if (!moved && mounted) {
      _failure = 'This chapter is no longer available for playback.';
    }
  }

  Future<void> _run(Future<void> Function() command) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      await command();
    } on ListeningSaveFailure {
      _failure = 'Could not save this listening preference.';
    } on PlatformException catch (error) {
      _failure = error.message ?? 'Couldn’t reach the speech engine.';
    } on ArgumentError {
      _failure = 'This chapter has no readable text.';
    } on MissingPluginException {
      _failure = 'Speech is unavailable on this device.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: StreamBuilder<SpeechState>(
      stream: widget.repository.changes,
      initialData: _sequence.latest,
      builder: (context, event) {
        final theme = Theme.of(context);
        final labels = context.l10n;
        final prefs = widget.preferences;
        final state = event.data ?? const SpeechState();
        final continued = _sequence.owns(widget.chapter.id, state.chapterId);
        final action = state.actionFor(widget.chapter, continued: continued);
        final same = continued || state.chapterId == widget.chapter.id;
        final playing = action == SpeechAction.pause;
        final awaiting = !event.hasData || _busy;
        final offset = _sequence.offsetFor(widget.chapter.id, state.chapterId);
        bool canJump(int direction) =>
            same &&
            state.chapterId != null &&
            widget.loadNextChapter != null &&
            widget.chapterAvailable?.call(offset + direction) == true;

        final error =
            _failure ??
            state.error ??
            (event.hasError ? 'Speech is unavailable on this device.' : null);
        final label = switch (action) {
          SpeechAction.pause => labels.pause,
          SpeechAction.resume => labels.resume,
          _ => 'Listen',
        };

        return SingleChildScrollView(
          padding: Space.sheet,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      continued && state.title.isNotEmpty
                          ? state.title
                          : widget.chapter.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  if (state.chapterId != null &&
                      state.phase != SpeechPhase.idle &&
                      state.phase != SpeechPhase.failed)
                    IconButton.outlined(
                      tooltip: labels.stop,
                      style: IconButton.styleFrom(
                        minimumSize: const Size.square(Space.target),
                      ),
                      icon: const Icon(Icons.stop_rounded),
                      onPressed: awaiting
                          ? null
                          : () => _run(
                              () =>
                                  widget.repository.command(SpeechAction.stop),
                            ),
                    ),
                ],
              ),
              const SizedBox(height: Space.md),
              if (!same &&
                  state.title.isNotEmpty &&
                  state.phase != SpeechPhase.idle)
                Text(
                  'Listening to ${state.title}. Starting here will replace it.',
                  textAlign: TextAlign.center,
                ),
              if (same && state.phase == SpeechPhase.preparing)
                const Text('Preparing voice…', textAlign: TextAlign.center),
              if (error != null)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    error,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              const SizedBox(height: Space.md),
              LinearProgressIndicator(
                value: same ? state.progress : 0,
                semanticsLabel: 'Chapter narration',
                borderRadius: BorderRadius.circular(4),
              ),
              const SizedBox(height: Space.lg),
              Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: Space.xs,
                children: [
                  if (canJump(-1))
                    _step(
                      labels.previousChapter,
                      Icons.skip_previous_rounded,
                      () => _jump(state, -1),
                      !awaiting,
                    ),
                  if (same)
                    _step(
                      labels.previousParagraph,
                      Icons.fast_rewind_rounded,
                      () => widget.repository.command(SpeechAction.previous),
                      state.canPrevious && !awaiting,
                    ),
                  IconButton.filled(
                    tooltip: label,
                    iconSize: 34,
                    style: IconButton.styleFrom(
                      minimumSize: const Size.square(68),
                    ),
                    icon: Icon(
                      playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    ),
                    onPressed: awaiting
                        ? null
                        : () => _run(() => _toggle(state, continued)),
                  ),
                  if (same)
                    _step(
                      labels.nextParagraph,
                      Icons.fast_forward_rounded,
                      () => widget.repository.command(SpeechAction.next),
                      state.canNext && !awaiting,
                    ),
                  if (canJump(1))
                    _step(
                      labels.nextChapter,
                      Icons.skip_next_rounded,
                      () => _jump(state, 1),
                      !awaiting,
                    ),
                ],
              ),
              const SizedBox(height: Space.lg),
              _VoiceSlider(
                label: labels.readingSpeed,
                value: state.rate,
                onChanged: awaiting
                    ? null
                    : (v) => _run(() => widget.repository.configure(rate: v)),
              ),
              _VoiceSlider(
                label: labels.pitch,
                value: state.pitch,
                onChanged: awaiting
                    ? null
                    : (v) => _run(() => widget.repository.configure(pitch: v)),
              ),
              if (widget.voiceManager case final manager?)
                ActionTile(
                  icon: Icons.record_voice_over_outlined,
                  title: labels.voice,
                  subtitle: state.voice.isEmpty
                      ? labels.systemDefault
                      : '${state.voices[state.voice] ?? state.voice} · ${state.online ? labels.online : labels.offline}',
                  onTap: awaiting
                      ? null
                      : () => showVoicePicker(
                          context,
                          repository: manager,
                          engine: state.engine,
                          voice: state.voice,
                        ),
                ),
              if (state.hasPosition)
                ActionTile(
                  icon: Icons.history_rounded,
                  title: 'Clear listening position',
                  subtitle: 'Forget the last saved spot on this device',
                  onTap: awaiting ? null : _clearResume,
                ),
              if (widget.loadNextChapter != null)
                SwitchListTile(
                  title: const Text('Continue to next chapter'),
                  value: _continue ?? (continued && _sequence.automatic),
                  subtitle: continued && _sequence.loadFailed
                      ? const Text('The next chapter could not be loaded.')
                      : continued && _sequence.lastChapter
                      ? const Text('This is the last chapter.')
                      : null,
                  onChanged: awaiting
                      ? null
                      : (value) =>
                            _run(() => _setContinuous(value, state, same)),
                ),
              if (prefs != null) ...[
                SwitchListTile(
                  title: Text(labels.ttsPauseOnExit),
                  subtitle: Text(labels.ttsPauseOnExitSummary),
                  value: prefs.value.pauseOnExit,
                  onChanged: awaiting
                      ? null
                      : (v) => _run(() => prefs.update(pauseOnExit: v)),
                ),
                SwitchListTile(
                  title: Text(labels.currentParagraphHighlight),
                  value: prefs.value.highlight,
                  onChanged: awaiting
                      ? null
                      : (v) => _run(() => prefs.update(highlight: v)),
                ),
                if (prefs.value.highlight)
                  SwitchListTile(
                    title: Text(labels.sentenceHighlighting),
                    value: prefs.value.sentences,
                    onChanged: awaiting
                        ? null
                        : (v) => _run(() => prefs.update(sentences: v)),
                  ),
              ],
              SleepTimerTile(
                minutes: state.minutes,
                deadline: state.sleepDeadline,
                onChanged: awaiting
                    ? null
                    : (value) => _run(
                        () => widget.repository.configure(minutes: value),
                      ),
              ),
            ],
          ),
        );
      },
    ),
  );

  Future<void> _clearResume() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear listening position?'),
        content: const Text(
          'The last saved spot will be removed. Your voice settings and reading progress will stay the same.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true) {
      await _run(() => widget.repository.command(SpeechAction.clearResume));
    }
  }

  Widget _step(
    String label,
    IconData icon,
    Future<void> Function() action,
    bool enabled,
  ) => IconButton(
    tooltip: label,
    icon: Icon(icon),
    style: IconButton.styleFrom(minimumSize: const Size.square(Space.target)),
    onPressed: enabled ? () => _run(action) : null,
  );
}

class _VoiceSlider extends StatefulWidget {
  const _VoiceSlider({
    required this.label,
    required this.value,
    required this.onChanged,
  });
  final String label;
  final double value;
  final Future<void> Function(double)? onChanged;

  @override
  State<_VoiceSlider> createState() => _VoiceSliderState();
}

class _VoiceSliderState extends State<_VoiceSlider> {
  double? _drag;
  @override
  Widget build(BuildContext context) {
    final value = _drag ?? widget.value;
    final type = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          children: [
            Text(widget.label, style: type.titleMedium),
            Text('${value.toStringAsFixed(1)}×', style: type.labelLarge),
          ],
        ),
        Semantics(
          label: widget.label,
          child: Slider(
            min: .5,
            max: 2,
            divisions: 15,
            value: value,
            semanticFormatterCallback: (v) => '${v.toStringAsFixed(1)} times',
            onChanged: widget.onChanged == null
                ? null
                : (v) => setState(() => _drag = v),
            onChangeEnd: (v) async {
              await widget.onChanged?.call(v);
              if (mounted) setState(() => _drag = null);
            },
          ),
        ),
      ],
    );
  }
}
