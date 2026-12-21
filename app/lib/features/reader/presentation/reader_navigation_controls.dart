import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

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
    // The quick sheet already has one photo editor on the Colors tab.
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
          ReaderAppearanceControls(
            settings: settings,
            showBackdrop: showBackdrop,
          ),
          const SizedBox(height: Space.lg),
        ],
      ),
      _LayoutOptions(settings: settings),
    ];
  }
}

class _LayoutOptions extends StatefulWidget {
  const _LayoutOptions({required this.settings});
  final ReadingPreferences settings;
  @override
  State<_LayoutOptions> createState() => _LayoutOptionsState();
}

class _LayoutOptionsState extends State<_LayoutOptions> {
  double? _horizontal,
      _vertical,
      _scrollbarWidth,
      _scrollbarPadding,
      _scrollSpeed,
      _scrollInterval;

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

  Widget _margin(bool horizontal, StateSetter refresh) {
    final settings = widget.settings;
    final labels = context.l10n;
    final margin = horizontal
        ? labels.readerHorizontalMargin
        : labels.readerVerticalMargin;
    final value = horizontal
        ? _horizontal ?? settings.sideMargin
        : _vertical ?? settings.verticalMargin;
    void preview(double? next) => refresh(() {
      if (horizontal) {
        _horizontal = next;
      } else {
        _vertical = next;
      }
    });
    return Row(
      children: [
        Icon(horizontal ? Icons.swap_horiz_rounded : Icons.swap_vert_rounded),
        Expanded(
          child: Slider(
            value: value.clamp(0.0, 64.0),
            min: 0,
            max: 64,
            divisions: 64,
            label: labels.formatNumber(value.round()),
            semanticFormatterCallback: (n) => labels.readerOptionSemantics(
              margin,
              labels.formatNumber(n.round()),
            ),
            onChanged: preview,
            onChangeEnd: (n) {
              preview(null);
              _save(
                settings.readerOptions.copyWith(
                  margin: horizontal ? n.round() : null,
                  verticalMargin: horizontal ? null : n.round(),
                ),
              );
            },
          ),
        ),
        Text(context.l10n.formatNumber(value.round())),
      ],
    );
  }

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
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(strings.margins, style: heading),
            if (options.margin != null || options.verticalMargin != null)
              TextButton(
                onPressed: () =>
                    _save(options.copyWith(automaticMargins: true)),
                child: Text(strings.reset),
              ),
          ],
        ),
        for (final horizontal in [true, false])
          StatefulBuilder(
            builder: (_, refresh) => _margin(horizontal, refresh),
          ),
        const SizedBox(height: Space.lg),
        Text(strings.displaySettings, style: heading),
        _toggle(
          strings.bionicReading,
          options.bionic,
          options.copyWith(bionic: !options.bionic),
        ),
        _toggle(
          strings.selectableMode,
          options.selectable,
          options.copyWith(selectable: !options.selectable),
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
          _toggle(
            strings.showScrollbar,
            options.showScrollbar,
            options.copyWith(showScrollbar: !options.showScrollbar),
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
            max: 8,
            divisions: 7,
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
