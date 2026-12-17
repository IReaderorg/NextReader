import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/playback.dart';
import '../domain/speech.dart';
import '../speech_services.dart';

export '../speech_services.dart' show speechSupported;

Future<void> showSpeechSheet(
  BuildContext context, {
  required String title,
  required String text,
}) async {
  if (!speechSupported) return;
  await showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (_) => SpeechSheet(
      chapter: Narration(title: title, text: text),
      repository: createSpeechRepository(),
    ),
  );
}

class SpeechSheet extends StatefulWidget {
  const SpeechSheet({
    super.key,
    required this.chapter,
    required this.repository,
  });
  final Narration chapter;
  final SpeechRepository repository;

  @override
  State<SpeechSheet> createState() => _SpeechSheetState();
}

class _SpeechSheetState extends State<SpeechSheet> {
  double? _dragRate;
  String? _failure;
  bool _busy = false;

  Future<void> _run(Future<void> Function() command) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      await command();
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
      builder: (context, event) {
        final theme = Theme.of(context);
        final state = event.data ?? const SpeechState();
        final action = state.actionFor(widget.chapter);
        final same = state.chapterId == widget.chapter.id;
        final playing = action == SpeechAction.pause;
        final awaiting = !event.hasData || _busy;
        final rate = _dragRate ?? state.rate;
        final error =
            _failure ??
            state.error ??
            (event.hasError ? 'Speech is unavailable on this device.' : null);
        final label = switch (action) {
          SpeechAction.pause => 'Pause',
          SpeechAction.resume => 'Resume',
          _ => 'Listen',
        };

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.chapter.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleLarge,
              ),
              const SizedBox(height: 12),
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
              const SizedBox(height: 12),
              LinearProgressIndicator(
                value: same ? state.progress : 0,
                semanticsLabel: 'Chapter narration',
                borderRadius: BorderRadius.circular(4),
              ),
              const SizedBox(height: 18),
              Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 16,
                children: [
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
                        : () => _run(
                            () => ToggleNarration(widget.repository)(
                              widget.chapter,
                              state,
                            ),
                          ),
                  ),
                  if (state.chapterId != null &&
                      state.phase != SpeechPhase.idle &&
                      state.phase != SpeechPhase.failed)
                    IconButton.outlined(
                      tooltip: 'Stop',
                      style: IconButton.styleFrom(
                        minimumSize: const Size.square(48),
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
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                children: [
                  Text('Reading speed', style: theme.textTheme.titleMedium),
                  Text(
                    '${rate.toStringAsFixed(2)}×',
                    style: theme.textTheme.labelLarge,
                  ),
                ],
              ),
              Slider(
                min: .5,
                max: 2,
                divisions: 15,
                value: rate,
                semanticFormatterCallback: (v) =>
                    '${v.toStringAsFixed(1)} times',
                onChanged: awaiting
                    ? null
                    : (v) => setState(() => _dragRate = v),
                onChangeEnd: (v) async {
                  await _run(() => widget.repository.configure(rate: v));
                  if (mounted) setState(() => _dragRate = null);
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.record_voice_over_outlined),
                title: const Text('Voice'),
                subtitle: Text(
                  state.voices[state.voice] ??
                      (state.voices.isEmpty
                          ? 'Start listening to load voices'
                          : 'System default'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right),
                enabled: !awaiting && state.voices.isNotEmpty,
                onTap: () async {
                  final value = await _pick(
                    context,
                    'Voice',
                    state.voices,
                    state.voice,
                  );
                  if (mounted && value != null) {
                    await _run(() => widget.repository.configure(voice: value));
                  }
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.bedtime_outlined),
                title: const Text('Sleep timer'),
                subtitle: Text(
                  state.minutes == 0 ? 'Off' : '${state.minutes} min',
                ),
                trailing: const Icon(Icons.chevron_right),
                enabled: !awaiting,
                onTap: () async {
                  final value = await _pick(context, 'Sleep timer', {
                    0: 'Off',
                    for (final n in [5, 10, 15, 30, 45, 60, 90]) n: '$n min',
                  }, state.minutes);
                  if (mounted && value != null) {
                    await _run(
                      () => widget.repository.configure(minutes: value),
                    );
                  }
                },
              ),
            ],
          ),
        );
      },
    ),
  );

  Future<T?> _pick<T>(
    BuildContext context,
    String title,
    Map<T, String> choices,
    T current,
  ) {
    final keys = choices.keys.toList();
    return showModalBottomSheet<T>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView.builder(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          shrinkWrap: true,
          itemCount: keys.length + 1,
          itemBuilder: (context, i) {
            if (i == 0) {
              return Text(title, style: Theme.of(context).textTheme.titleLarge);
            }
            final value = keys[i - 1];
            return ListTile(
              title: Text(choices[value]!),
              selected: value == current,
              trailing: value == current
                  ? const Icon(Icons.check_rounded)
                  : null,
              onTap: () => Navigator.pop(context, value),
            );
          },
        ),
      ),
    );
  }
}
