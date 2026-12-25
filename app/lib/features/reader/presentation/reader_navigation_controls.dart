import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../../plugins/plugin_scope.dart';
import '../../preferences/presentation/reader_controls.dart';
import '../domain/reader_options.dart';
import 'reader_appearance_controls.dart';

/// Shared between the quick reading sheet and full preferences page.
class ReaderNavigationControls extends StatelessWidget {
  const ReaderNavigationControls({super.key, required this.settings});
  final ReadingPreferences settings;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: sections(context, settings, showBackdrop: true),
  );

  /// Let the sheet's list mount margins and switches as they come into view.
  static List<Widget> sections(
    BuildContext context,
    ReadingPreferences settings, {
    // The quick sheet has its own Colors tab. Full settings show it inline.
    bool showBackdrop = false,
  }) {
    final strings = context.l10n;
    final options = settings.readerOptions;
    final heading = Theme.of(context).textTheme.titleMedium;

    return [
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(strings.readingMode, style: heading),
          const SizedBox(height: Space.sm),
          Wrap(
            spacing: Space.sm,
            children: [
              for (final mode in ReadingMode.values)
                ChoiceChip(
                  key: Key('reader-mode-${mode.name}'),
                  label: switch (mode) {
                    ReadingMode.paged => Text(strings.pageMode),
                    ReadingMode.continuous => Text(strings.scrollMode),
                    ReadingMode.infinite => Text(
                      strings.readerInfinite,
                      semanticsLabel: strings.readerInfiniteLabel,
                    ),
                  },
                  tooltip: mode == ReadingMode.infinite
                      ? strings.allChapters
                      : null,
                  selected: mode == options.mode,
                  onSelected: (selected) {
                    if (!selected) return;
                    savePreference(
                      context,
                      () => settings.saveReaderOptions(
                        options.copyWith(mode: mode),
                      ),
                    );
                  },
                ),
            ],
          ),
          const SizedBox(height: Space.lg),
          if (showBackdrop) ReaderAppearanceControls(settings: settings),
        ],
      ),
      _LayoutOptions(settings: settings),
      _ReadingBreakSettings(settings: settings, compact: !showBackdrop),
    ];
  }
}

class _ReadingBreakSettings extends StatelessWidget {
  const _ReadingBreakSettings({required this.settings, required this.compact});

  final ReadingPreferences settings;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final options = settings.readerOptions;
    final theme = Theme.of(context);
    final enabled = options.readingBreakReminderEnabled;
    final timers = enabled
        ? PluginScope.enabledOf(context)
              .where((p) => p.timer.isNotEmpty)
              .toList(growable: false)
        : const <InstalledPlugin>[];
    final selected = timers
        .where((p) => p.selectionKey == options.readingBreakPluginKey)
        .firstOrNull;

    void intervalChanged(int? minutes) {
      if (minutes == null ||
          (minutes == options.readingBreakInterval &&
              options.readingBreakPluginKey == null)) {
        return;
      }
      savePreference(
        context,
        () => settings.saveReaderOptions(
          settings.readerOptions.copyWith(readingBreakInterval: minutes),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: Space.lg),
        if (!compact)
          Row(
            children: [
              Icon(Icons.timer_outlined, color: theme.colorScheme.primary),
              const SizedBox(width: Space.sm),
              Expanded(
                child: Text(
                  s.readingBreakTitle,
                  style: theme.textTheme.titleMedium,
                ),
              ),
            ],
          ),
        SwitchListTile.adaptive(
          key: const Key('reader-break-toggle'),
          contentPadding: EdgeInsets.zero,
          title: Text(compact ? s.readingBreakTitle : s.readingBreakEnable),
          subtitle: compact ? null : Text(s.readingBreakHint),
          value: enabled,
          onChanged: (value) => savePreference(
            context,
            () => settings.saveReaderOptions(
              settings.readerOptions.copyWith(
                readingBreakReminderEnabled: value,
              ),
            ),
          ),
        ),
        if (timers.isNotEmpty)
          DropdownButtonFormField<String>(
            key: ValueKey(('reading-timer', selected?.selectionKey)),
            initialValue: selected?.selectionKey ?? '',
            isExpanded: true,
            itemHeight: null,
            decoration: InputDecoration(labelText: s.pluginPresets),
            items: [
              DropdownMenuItem(value: '', child: Text(s.pluginTimerDefault)),
              for (final timer in timers)
                DropdownMenuItem(
                  value: timer.selectionKey,
                  child: Text(
                    timer.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: (key) {
              if (key == null) return;
              if (key.isEmpty) {
                intervalChanged(settings.readerOptions.readingBreakInterval);
                return;
              }
              savePreference(
                context,
                () => settings.saveReaderOptions(
                  settings.readerOptions.copyWith(readingBreakPluginKey: key),
                ),
              );
            },
          ),
        if (selected != null) ...[
          const SizedBox(height: Space.sm),
          Text(
            s.pluginTimerInterval(
              selected.timer.first.focusMinutes,
              selected.timer.first.restMinutes,
            ),
          ),
          if (selected.timer.last.restMinutes !=
              selected.timer.first.restMinutes)
            Text(
              s.pluginTimerLast(
                selected.timer.length,
                selected.timer.last.restMinutes,
              ),
            ),
          Text(s.readingBreakActive, style: theme.textTheme.bodySmall),
        ] else if (enabled && compact)
          DropdownButtonFormField<int>(
            key: ValueKey(options.readingBreakInterval),
            initialValue: options.readingBreakInterval,
            isExpanded: true,
            itemHeight: null,
            decoration: InputDecoration(labelText: s.readingBreakInterval),
            items: [
              for (final minutes in ReaderOptions.readingBreakIntervals)
                DropdownMenuItem(
                  value: minutes,
                  child: Text(s.readingBreakMinutes(minutes)),
                ),
            ],
            onChanged: intervalChanged,
          ),
        if (enabled && !compact && selected == null) ...[
          const Divider(),
          Text(s.readingBreakInterval, style: theme.textTheme.titleSmall),
          RadioGroup<int>(
            groupValue: options.readingBreakInterval,
            onChanged: intervalChanged,
            child: Column(
              children: [
                for (final minutes in ReaderOptions.readingBreakIntervals)
                  RadioListTile<int>(
                    contentPadding: EdgeInsets.zero,
                    value: minutes,
                    title: Text(s.readingBreakMinutes(minutes)),
                  ),
              ],
            ),
          ),
          Text(s.readingBreakActive, style: theme.textTheme.bodySmall),
        ],
      ],
    );
  }
}

class _LayoutOptions extends StatefulWidget {
  const _LayoutOptions({required this.settings});
  final ReadingPreferences settings;
  @override
  State<_LayoutOptions> createState() => _LayoutOptionsState();
}

class _LayoutOptionsState extends State<_LayoutOptions> {
  double? _scrollSpeed, _scrollInterval;

  void _save(ReaderOptions next) {
    savePreference(context, () => widget.settings.saveReaderOptions(next));
  }

  Widget _toggle(
    String title,
    bool value,
    ReaderOptions? next, {
    String? subtitle,
  }) => SwitchListTile.adaptive(
    contentPadding: EdgeInsets.zero,
    title: Text(title),
    subtitle: subtitle == null ? null : Text(subtitle),
    value: value,
    onChanged: next == null ? null : (_) => _save(next),
  );

  Widget _margin(
    String label,
    IconData icon,
    double current,
    ReaderOptions Function(int) update,
  ) => _MarginControl(
    key: ValueKey(icon),
    label: label,
    icon: icon,
    value: current,
    onCommit: (n) => _save(update(n)),
  );

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final options = widget.settings.readerOptions;
    final heading = Theme.of(context).textTheme.titleMedium;
    final paged = options.mode == ReadingMode.paged;
    final ink = widget.settings.palette == Palette.ink;
    final constrained = ink || MediaQuery.disableAnimationsOf(context);
    final reduced = constrained || options.reducedMotion;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ReaderAlignmentControl(options: options, onChanged: _save),
        const SizedBox(height: Space.lg),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(strings.margins, style: heading),
            if (options.margin != null ||
                options.verticalMargin != null ||
                options.separateMargins)
              TextButton(
                onPressed: () =>
                    _save(options.copyWith(automaticMargins: true)),
                child: Text(strings.reset),
              ),
          ],
        ),
        _toggle(
          strings.readerSeparateMargins,
          options.separateMargins,
          options.separateMargins
              ? options.copyWith(linkMargins: true)
              : options.copyWith(
                  margin: widget.settings.sideMargin.round(),
                  verticalMargin: widget.settings.verticalMargin.round(),
                  rightMargin: widget.settings.sideMargin.round(),
                  bottomMargin: widget.settings.verticalMargin.round(),
                ),
        ),
        _margin(
          options.separateMargins
              ? strings.readerLeftMargin
              : strings.readerHorizontalMargin,
          options.separateMargins
              ? Icons.border_left_rounded
              : Icons.swap_horiz_rounded,
          widget.settings.sideMargin,
          (n) => widget.settings.readerOptions.copyWith(margin: n),
        ),
        if (options.separateMargins)
          _margin(
            strings.readerRightMargin,
            Icons.border_right_rounded,
            options.rightMargin?.toDouble() ?? widget.settings.sideMargin,
            (n) => widget.settings.readerOptions.copyWith(rightMargin: n),
          ),
        _margin(
          options.separateMargins
              ? strings.readerTopMargin
              : strings.readerVerticalMargin,
          options.separateMargins
              ? Icons.border_top_rounded
              : Icons.swap_vert_rounded,
          widget.settings.verticalMargin,
          (n) => widget.settings.readerOptions.copyWith(verticalMargin: n),
        ),
        if (options.separateMargins)
          _margin(
            strings.readerBottomMargin,
            Icons.border_bottom_rounded,
            options.bottomMargin?.toDouble() ?? widget.settings.verticalMargin,
            (n) => widget.settings.readerOptions.copyWith(bottomMargin: n),
          ),
        const SizedBox(height: Space.lg),
        Text(strings.readerContentPadding, style: heading),
        _margin(
          strings.readerContentTop,
          Icons.vertical_align_top_rounded,
          options.contentTop.toDouble(),
          (n) => widget.settings.readerOptions.copyWith(contentTop: n),
        ),
        _margin(
          strings.readerContentBottom,
          Icons.vertical_align_bottom_rounded,
          options.contentBottom.toDouble(),
          (n) => widget.settings.readerOptions.copyWith(contentBottom: n),
        ),
        const SizedBox(height: Space.lg),
        Text(strings.displaySettings, style: heading),
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
          _toggle(
            strings.immersiveMode,
            options.immersiveMode,
            options.copyWith(immersiveMode: !options.immersiveMode),
          ),
        _toggle(
          strings.bionicReading,
          options.bionic,
          options.copyWith(bionic: !options.bionic),
        ),
        _toggle(
          strings.selectableMode,
          options.selectable,
          options.copyWith(
            selectable: !options.selectable,
            paragraphTranslation: options.selectable ? false : null,
          ),
        ),
        _toggle(
          strings.paragraphTranslationMenu,
          options.paragraphTranslation,
          options.copyWith(
            paragraphTranslation: !options.paragraphTranslation,
            selectable: !options.paragraphTranslation ? true : null,
          ),
          subtitle: strings.readerParagraphHint,
        ),
        _toggle(
          strings.showReadingTime,
          options.showReadingTime,
          options.copyWith(showReadingTime: !options.showReadingTime),
        ),
        _toggle(
          strings.reducedAnimations,
          reduced,
          constrained
              ? null
              : options.copyWith(reducedMotion: !options.reducedMotion),
          subtitle: ink
              ? strings.readerMotionInk
              : constrained
              ? strings.readerMotionDevice
              : strings.disableAnimationsForBetterPerformance,
        ),
        if (!paged) ...[
          ReaderScrollbarControls(settings: widget.settings),
          const SizedBox(height: Space.lg),
          Text(strings.autoScroll, style: heading),
          Text(
            strings.readerOptionValue(
              strings.optionsAutoScrollSpeed,
              strings.formatNumber(
                (_scrollSpeed ?? options.scrollSpeed).round(),
              ),
            ),
          ),
          Slider(
            key: const Key('reader-autoscroll-speed'),
            min: 1,
            max: ReaderOptions.maxScrollOffset.toDouble(),
            divisions: ReaderOptions.maxScrollOffset - 1,
            value: (_scrollSpeed ?? options.scrollSpeed).toDouble(),
            semanticFormatterCallback: (n) => strings.readerOptionSemantics(
              strings.optionsAutoScrollSpeed,
              strings.formatNumber(n.round()),
            ),
            onChanged: (n) => setState(() => _scrollSpeed = n),
            onChangeEnd: (n) {
              setState(() => _scrollSpeed = null);
              _save(options.copyWith(scrollSpeed: n.round()));
            },
          ),
          Text(
            strings.readerOffsetHint,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          Text(
            strings.readerOptionValue(
              strings.optionsAutoScrollInterval,
              strings.optionsMsValue(
                (_scrollInterval ?? options.autoScrollIntervalMs).round(),
              ),
            ),
          ),
          Slider(
            key: const Key('reader-autoscroll-interval'),
            min: 8,
            max: 40,
            divisions: 8,
            value: (_scrollInterval ?? options.autoScrollIntervalMs).toDouble(),
            semanticFormatterCallback: (n) => strings.readerOptionSemantics(
              strings.optionsAutoScrollInterval,
              strings.optionsMsValue(n.round()),
            ),
            onChanged: (n) => setState(() => _scrollInterval = n),
            onChangeEnd: (n) {
              setState(() => _scrollInterval = null);
              _save(options.copyWith(autoScrollIntervalMs: n.round()));
            },
          ),
        ],
        const SizedBox(height: Space.lg),
        Text(strings.navigationControls, style: heading),
        _toggle(
          strings.pageTransitions,
          !constrained && options.animate,
          reduced ? null : options.copyWith(transitions: !options.transitions),
          subtitle: reduced ? strings.readerMotionTransitions : null,
        ),
        if (paged) ...[
          _toggle(
            strings.tapZones,
            options.tapZones,
            options.copyWith(tapZones: !options.tapZones),
          ),
          if (options.tapZones)
            _toggle(
              strings.invertTapping,
              options.invertTaps,
              options.copyWith(invertTaps: !options.invertTaps),
            ),
        ],
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) ...[
          _toggle(
            strings.volumeKeyNavigation,
            options.volumeKeys,
            options.copyWith(volumeKeys: !options.volumeKeys),
          ),
          if (options.volumeKeys)
            _toggle(
              strings.invertVolumeKeys,
              options.invertVolume,
              options.copyWith(invertVolume: !options.invertVolume),
            ),
        ],
      ],
    );
  }
}

/// Reader and listening share drag behavior, thumb dimensions and visibility.
class ReaderScrollbarControls extends StatefulWidget {
  const ReaderScrollbarControls({super.key, required this.settings});
  final ReadingPreferences settings;

  @override
  State<ReaderScrollbarControls> createState() =>
      _ReaderScrollbarControlsState();
}

class _ReaderScrollbarControlsState extends State<ReaderScrollbarControls> {
  double? _scrollbarWidth, _scrollbarPadding;

  void _save(ReaderOptions next) {
    savePreference(context, () => widget.settings.saveReaderOptions(next));
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final options = widget.settings.readerOptions;
    final heading = Theme.of(context).textTheme.titleMedium;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: Text(strings.showScrollbar),
          value: options.showScrollbar,
          onChanged: (value) => _save(options.copyWith(showScrollbar: value)),
        ),
        if (options.showScrollbar) ...[
          Text(strings.scrollbarMode, style: heading),
          Wrap(
            spacing: Space.sm,
            children: [
              for (final choice in DragMode.values)
                ChoiceChip(
                  label: Text(switch (choice) {
                    DragMode.full => strings.full,
                    DragMode.thumb => strings.partial,
                    DragMode.disabled => strings.disable,
                  }),
                  selected: options.dragMode == choice,
                  onSelected: (selected) {
                    if (selected) _save(options.copyWith(dragMode: choice));
                  },
                ),
            ],
          ),
          const SizedBox(height: Space.sm),
          Text(
            strings.readerOptionValue(
              strings.optionsScrollbarWidth,
              strings.formatNumber(
                (_scrollbarWidth ?? options.scrollbarWidth).round(),
              ),
            ),
          ),
          Slider(
            key: const Key('reader-scrollbar-width'),
            min: 2,
            max: 12,
            divisions: 10,
            value: (_scrollbarWidth ?? options.scrollbarWidth).toDouble(),
            semanticFormatterCallback: (n) => strings.readerOptionSemantics(
              strings.optionsScrollbarWidth,
              strings.formatNumber(n.round()),
            ),
            onChanged: (n) => setState(() => _scrollbarWidth = n),
            onChangeEnd: (n) {
              setState(() => _scrollbarWidth = null);
              _save(options.copyWith(scrollbarWidth: n.round()));
            },
          ),
          Text(
            strings.readerOptionValue(
              strings.optionsScrollbarPadding,
              strings.formatNumber(
                (_scrollbarPadding ?? options.scrollbarPadding).round(),
              ),
            ),
          ),
          Slider(
            key: const Key('reader-scrollbar-padding'),
            min: 0,
            max: 16,
            divisions: 16,
            value: (_scrollbarPadding ?? options.scrollbarPadding).toDouble(),
            semanticFormatterCallback: (n) => strings.readerOptionSemantics(
              strings.optionsScrollbarPadding,
              strings.formatNumber(n.round()),
            ),
            onChanged: (n) => setState(() => _scrollbarPadding = n),
            onChangeEnd: (n) {
              setState(() => _scrollbarPadding = null);
              _save(options.copyWith(scrollbarPadding: n.round()));
            },
          ),
        ],
      ],
    );
  }
}

/// A rebuild caused by another control must not cancel an in-progress drag.
class _MarginControl extends StatefulWidget {
  const _MarginControl({
    required super.key,
    required this.label,
    required this.icon,
    required this.value,
    required this.onCommit,
  });

  final String label;
  final IconData icon;
  final double value;
  final ValueChanged<int> onCommit;

  @override
  State<_MarginControl> createState() => _MarginControlState();
}

class _MarginControlState extends State<_MarginControl> {
  double? _draft;

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final value = _draft ?? widget.value;
    final displayed = labels.formatNumber(value.round());
    return Row(
      children: [
        Tooltip(message: widget.label, child: Icon(widget.icon)),
        Expanded(
          child: Slider(
            value: value.clamp(0.0, 64.0),
            max: 64,
            divisions: 64,
            label: displayed,
            semanticFormatterCallback: (n) => labels.readerOptionSemantics(
              widget.label,
              labels.formatNumber(n.round()),
            ),
            onChanged: (n) => setState(() => _draft = n),
            onChangeEnd: (n) {
              setState(() => _draft = null);
              widget.onCommit(n.round());
            },
          ),
        ),
        Text(displayed),
      ],
    );
  }
}
