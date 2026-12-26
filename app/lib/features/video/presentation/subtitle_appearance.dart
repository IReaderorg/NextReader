part of 'subtitle_controls.dart';

class _SubtitleAppearance extends StatefulWidget {
  const _SubtitleAppearance({required this.view, required this.enabled});
  final VideoControls view;
  final bool enabled;

  @override
  State<_SubtitleAppearance> createState() => _SubtitleAppearanceState();
}

class _SubtitleAppearanceState extends State<_SubtitleAppearance> {
  bool _expanded = false;
  bool _sending = false;

  Future<void> _apply(CaptionAppearance next) async {
    final view = widget.view;
    if (!widget.enabled || _sending || !view.ready || view.appearance == next ||
        ModalRoute.isCurrentOf(context) == false ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
    setState(() => _sending = true);
    try {
      await view.styleCaptions(next);
    } catch (_) {
      if (mounted && widget.enabled && ModalRoute.isCurrentOf(context) == true) {
        notify(context, context.l10n.videoUnavailable);
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Widget _choices<T>(String label, Map<T, String> options, T current, ValueChanged<T> apply) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.labelLarge),
          Wrap(
            spacing: Space.sm,
            runSpacing: Space.xs,
            children: [
              for (final option in options.entries)
                ChoiceChip(
                  label: Text(option.value),
                  selected: current == option.key,
                  onSelected: !widget.enabled || _sending ? null : (_) => apply(option.key),
                ),
            ],
          ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final value = widget.view.appearance;
    final sizes = {
      CaptionSize.standard: s.systemDefault,
      CaptionSize.compact: s.readerPresetCompact,
      CaptionSize.large: s.listeningCaptionLarge,
      CaptionSize.extraLarge: s.listeningCaptionExtraLarge,
    };
    final backgrounds = {
      CaptionContrast.standard: s.systemDefault,
      CaptionContrast.solid: s.listeningCaptionBlack,
      CaptionContrast.yellow: s.listeningCaptionYellow,
    };
    final rem = MediaQuery.textScalerOf(context).scale(16);
    return SettingsGroup(
      children: [
        Semantics(
          expanded: _expanded,
          child: ListTile(
            leading: const Icon(Icons.text_format_rounded),
            title: Text(s.appearance),
            subtitle: value == defaultCaptions ? null : Text([
              sizes[value.size]!, backgrounds[value.contrast]!,
            ].join(' · ')),
            trailing: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
            onTap: () => setState(() => _expanded = !_expanded),
          ),
        ),
        if (_expanded)
          Padding(
            padding: const EdgeInsets.all(Space.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: theme.colorScheme.secondaryContainer,
                    borderRadius: Space.card,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(Space.lg),
                    child: ValueListenableBuilder<double>(
                      valueListenable: widget.view.captionViewport,
                      builder: (context, viewport, _) => Text(
                        s.listeningCaptionSample,
                        textAlign: TextAlign.center,
                        // The document root already incorporates text scaling.
                        textScaler: TextScaler.noScaling,
                        style: TextStyle(
                          inherit: false,
                          fontSize: value.size.preview(
                            viewport > 0 ? viewport : MediaQuery.sizeOf(context).shortestSide,
                            rem,
                          ),
                          color: value.contrast.foreground,
                          backgroundColor: value.contrast.background,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: Space.md),
                _choices(s.fontSize, sizes, value.size,
                    (size) => _apply((size: size, contrast: value.contrast))),
                const SizedBox(height: Space.sm),
                _choices(s.background, backgrounds, value.contrast,
                    (contrast) => _apply((size: value.size, contrast: contrast))),
                const SizedBox(height: Space.sm),
                Text(s.listeningCaptionScope, style: theme.textTheme.bodySmall),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextButton.icon(
                    onPressed: !widget.enabled || _sending || value == defaultCaptions
                        ? null : () => _apply(defaultCaptions),
                    icon: const Icon(Icons.restart_alt_rounded),
                    label: Text(s.reset),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
