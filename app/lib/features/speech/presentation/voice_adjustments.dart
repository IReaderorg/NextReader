import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/playback.dart';
import '../domain/speech.dart';
import '../domain/speech_server.dart';

typedef RateShortcut = ({double rate, VoidCallback apply});

class VoiceAdjustments extends StatelessWidget {
  const VoiceAdjustments({
    super.key,
    required this.state,
    required this.server,
    required this.awaiting,
    required this.repository,
    required this.run,
    this.rateShortcut,
  });

  final SpeechState state;
  final SpeechServer? server;
  final bool awaiting;
  final SpeechRepository repository;
  final Future<void> Function(Future<void> Function()) run;
  final RateShortcut? rateShortcut;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final pitch =
        server == null || Theme.of(context).platform == TargetPlatform.android;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _VoiceSlider(
          label: s.readingSpeed,
          value: state.rate,
          onChanged: awaiting
              ? null
              : (v) => run(() => repository.configure(rate: v)),
        ),
        if (rateShortcut case final shortcut?)
          TextButton.icon(
            onPressed: awaiting ? null : shortcut.apply,
            style: TextButton.styleFrom(
              minimumSize: const Size.square(Space.target),
            ),
            icon: const Icon(Icons.swap_horiz_rounded),
            label: Text(
              shortcut.rate == 1
                  ? s.listeningResetRate
                  : s.listeningRestoreRate(s.voiceMultiplier(shortcut.rate)),
            ),
          ),
        if (pitch)
          _VoiceSlider(
            label: s.pitch,
            value: state.pitch,
            onChanged: awaiting
                ? null
                : (v) => run(() => repository.configure(pitch: v)),
          ),
        if (pitch || rateShortcut == null)
          TextButton.icon(
            onPressed:
                awaiting || (state.rate == 1 && (!pitch || state.pitch == 1))
                ? null
                : () => run(
                    () =>
                        repository.configure(rate: 1, pitch: pitch ? 1 : null),
                  ),
            icon: const Icon(Icons.restore_rounded),
            label: Text(pitch ? s.listeningReset : s.listeningResetRate),
          ),
      ],
    );
  }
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
  bool _saving = false;

  Future<void> _commit(double value) async {
    final save = widget.onChanged;
    if (save == null || _saving) return;
    setState(() {
      _saving = true;
      _drag = value;
    });
    try {
      await save(value);
    } finally {
      if (mounted) {
        setState(() {
          _drag = null;
          _saving = false;
        });
      }
    }
  }

  @override
  void didUpdateWidget(_VoiceSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_saving && widget.onChanged == null) _drag = null;
  }

  @override
  Widget build(BuildContext context) {
    final value = (_drag ?? widget.value).clamp(.5, 2.0).toDouble();
    final enabled = widget.onChanged != null && !_saving;
    final labels = context.l10n;
    Widget step(int direction) {
      final next = ((value * 10).round() + direction).clamp(5, 20) / 10;
      return IconButton(
        tooltip: labels.readerOptionValue(
          widget.label,
          labels.speechTimes(next),
        ),
        style: IconButton.styleFrom(
          minimumSize: const Size.square(Space.target),
        ),
        icon: Icon(direction < 0 ? Icons.remove : Icons.add),
        onPressed: enabled && next != value ? () => _commit(next) : null,
      );
    }

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: Space.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Space.sm,
            children: [
              Text(
                widget.label,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.primaryContainer.withValues(alpha: .65),
                  borderRadius: Space.pill,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 3,
                  ),
                  child: Text(
                    context.l10n.voiceMultiplier(value),
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.onPrimaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
          Row(
            children: [
              step(-1),
              Expanded(
                child: Semantics(
                  label: widget.label,
                  child: Slider(
                    min: .5,
                    max: 2,
                    divisions: 15,
                    value: value,
                    semanticFormatterCallback: labels.speechTimes,
                    onChanged: enabled
                        ? (v) => setState(() => _drag = v)
                        : null,
                    onChangeEnd: enabled ? _commit : null,
                  ),
                ),
              ),
              step(1),
            ],
          ),
        ],
      ),
    );
  }
}
