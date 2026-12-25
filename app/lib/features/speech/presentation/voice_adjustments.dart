import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/playback.dart';
import '../domain/speech.dart';
import '../domain/speech_server.dart';

class VoiceAdjustments extends StatelessWidget {
  const VoiceAdjustments({
    super.key,
    required this.state,
    required this.server,
    required this.awaiting,
    required this.repository,
    required this.run,
  });

  final SpeechState state;
  final SpeechServer? server;
  final bool awaiting;
  final SpeechRepository repository;
  final Future<void> Function(Future<void> Function()) run;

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
        if (pitch)
          _VoiceSlider(
            label: s.pitch,
            value: state.pitch,
            onChanged: awaiting
                ? null
                : (v) => run(() => repository.configure(pitch: v)),
          ),
        TextButton.icon(
          onPressed:
              awaiting || (state.rate == 1 && (!pitch || state.pitch == 1))
              ? null
              : () => run(
                  () => repository.configure(rate: 1, pitch: pitch ? 1 : null),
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
  @override
  Widget build(BuildContext context) {
    final value = _drag ?? widget.value;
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
          Semantics(
            label: widget.label,
            child: Slider(
              min: .5,
              max: 2,
              divisions: 15,
              value: value,
              semanticFormatterCallback: context.l10n.speechTimes,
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
      ),
    );
  }
}
