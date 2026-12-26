part of 'subtitle_controls.dart';

class _SubtitleAppearance extends StatefulWidget {
  const _SubtitleAppearance({
    required this.controls,
    required this.enabled,
    required this.canSave,
  });
  final SubtitleControls controls;
  final bool Function(BuildContext)? canSave;
  final bool enabled;
  VideoControls get view => controls._view;

  @override
  State<_SubtitleAppearance> createState() => _SubtitleAppearanceState();
}

class _SubtitleAppearanceState extends State<_SubtitleAppearance> {
  bool _expanded = false;

  bool _current(SubtitleControls state) =>
      mounted &&
      identical(widget.controls, state) &&
      !state._disposed &&
      state._view.ready &&
      ModalRoute.isCurrentOf(context) == true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      SecurityScope.maybeOf(context)?.sealed != true;

  Future<void> _apply(CaptionAppearance next, {bool save = false}) async {
    final state = widget.controls;
    final view = state._view;
    if (!widget.enabled ||
        state._savingAppearance ||
        view.styling.value ||
        !_current(state)) {
      return;
    }
    final reading = ReadingScope.maybeOf(context);
    if (save && (reading == null || widget.canSave?.call(context) != true)) {
      return;
    }
    if (save) state._setSavingAppearance(true);
    var writing = false;
    try {
      if (view.appearance != next) await view.styleCaptions(next);
      if (!save ||
          reading == null ||
          !mounted ||
          !_current(state) ||
          view.appearance != next ||
          view.styling.value ||
          !identical(reading, ReadingScope.maybeOf(context)) ||
          widget.canSave?.call(context) != true) {
        return;
      }
      if (reading.captionSize == next.size.name &&
          reading.captionContrast == next.contrast.name) {
        return;
      }
      writing = true;
      await reading.saveCaptionDefaults(
        size: next.size.name,
        contrast: next.contrast.name,
      );
      if (mounted &&
          _current(state) &&
          identical(reading, ReadingScope.maybeOf(context)) &&
          widget.canSave?.call(context) == true) {
        notify(context, context.l10n.listeningCaptionDefaultsSaved);
      }
    } catch (_) {
      if (mounted &&
          _current(state) &&
          (!save ||
              identical(reading, ReadingScope.maybeOf(context)) &&
                  widget.canSave?.call(context) == true)) {
        final s = context.l10n;
        notify(
          context,
          writing ? s.listeningCaptionDefaultsFailed : s.videoUnavailable,
        );
      }
    } finally {
      if (save) state._setSavingAppearance(false);
    }
  }

  Widget _choices<T>(
    String label,
    Map<T, String> options,
    T current,
    ValueChanged<T> apply,
  ) => Column(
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
              onSelected: widget.enabled ? (_) => apply(option.key) : null,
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
    final reading = widget.canSave?.call(context) == true
        ? ReadingScope.maybeOf(context)
        : null;
    bool saved(CaptionAppearance style) =>
        reading?.captionSize == style.size.name &&
        reading?.captionContrast == style.contrast.name;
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
            subtitle: value == defaultCaptions
                ? null
                : Text(
                    [
                      sizes[value.size]!,
                      backgrounds[value.contrast]!,
                    ].join(' · '),
                  ),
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
                            viewport > 0
                                ? viewport
                                : MediaQuery.sizeOf(context).shortestSide,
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
                _choices(
                  s.fontSize,
                  sizes,
                  value.size,
                  (size) => _apply((size: size, contrast: value.contrast)),
                ),
                const SizedBox(height: Space.sm),
                _choices(
                  s.background,
                  backgrounds,
                  value.contrast,
                  (contrast) => _apply((size: value.size, contrast: contrast)),
                ),
                const SizedBox(height: Space.sm),
                Text(
                  reading == null
                      ? s.listeningCaptionScope
                      : s.listeningCaptionDefaultScope,
                  style: theme.textTheme.bodySmall,
                ),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: Space.sm,
                  children: [
                    TextButton.icon(
                      onPressed:
                          !widget.enabled ||
                              value == defaultCaptions &&
                                  (reading == null || saved(defaultCaptions))
                          ? null
                          : () =>
                                _apply(defaultCaptions, save: reading != null),
                      icon: const Icon(Icons.restart_alt_rounded),
                      label: Text(
                        reading == null ? s.reset : s.listeningCaptionUseSystem,
                      ),
                    ),
                    if (reading != null)
                      FilledButton.tonal(
                        onPressed:
                            !widget.enabled ||
                                saved(value) ||
                                value == defaultCaptions
                            ? null
                            : () => _apply(value, save: true),
                        child: Text(s.listeningCaptionSaveDefault),
                      ),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }
}
