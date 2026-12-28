import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/reading_bottom_bar.dart';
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
  static const _modeKey = ValueKey('reader-navigation-mode');

  static List<String> searchLabels(BuildContext context, Widget item) {
    final s = context.l10n;
    if (item is _ReaderSwitch) return [item.title];
    if (item is Column && item.key == _modeKey) {
      return [
        s.readingMode,
        s.pageMode,
        s.scrollMode,
        s.readerInfinite,
        s.readerInfiniteLabel,
      ];
    }
    if (item is ReaderAppearanceControls) {
      return [s.appearance, s.quotePaper, s.backgroundColor, s.textColor];
    }
    if (item is _LayoutOptions) {
      return [
        s.margins,
        s.textAlignment,
        s.readerSeparateMargins,
        s.readerContentPadding,
      ];
    }
    if (item is ReaderScrollbarControls) {
      return [
        s.scrollbarMode,
        s.showScrollbar,
        if (item.settings.readerOptions.showScrollbar) ...[
          s.readingFlowScrollbarSide,
          s.readerScrollbarDrag,
          s.optionsScrollbarWidth,
          s.optionsScrollbarPadding,
        ],
      ];
    }
    if (item is _ScrollOptions) {
      return [
        s.autoScroll,
        s.optionsAutoScrollSpeed,
        s.optionsAutoScrollInterval,
      ];
    }
    if (item is _NavigationOptions) {
      final options = item.settings.readerOptions;
      return [
        s.navigationControls,
        s.stepFilters,
        s.stepUnread,
        s.stepOffline,
        s.stepDifferent,
        s.pageTransitions,
        if (options.mode == ReadingMode.paged) ...[
          s.tapZones,
          if (options.tapZones) s.invertTapping,
        ],
        if (_NavigationOptions.supportsVolume) ...[
          s.volumeKeyNavigation,
          if (options.volumeKeys) s.invertVolumeKeys,
        ],
      ];
    }
    if (item is _ReadingBreakSettings) {
      return [
        s.readingBreakTitle,
        if (!item.compact) s.readingBreakEnable,
        if (item.settings.readerOptions.readingBreakReminderEnabled)
          s.readingBreakInterval,
      ];
    }
    return const [];
  }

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
        key: _modeKey,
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
                    if (!selected || mode == settings.readerOptions.mode) {
                      return;
                    }
                    savePreference(
                      context,
                      () => settings.saveReaderOptions(
                        settings.readerOptions.copyWith(mode: mode),
                      ),
                    );
                  },
                ),
            ],
          ),
          const SizedBox(height: Space.lg),
        ],
      ),
      if (showBackdrop) ReaderAppearanceControls(settings: settings),
      _LayoutOptions(settings: settings),
      if (showBackdrop) ...displayOptions(context, settings),
      if (options.mode != ReadingMode.paged) ...[
        ReaderScrollbarControls(settings: settings),
        _ScrollOptions(settings: settings),
      ],
      _NavigationOptions(settings: settings),
      _ReadingBreakSettings(settings: settings, compact: !showBackdrop),
    ];
  }

  /// In the quick sheet these share the General tab's Display section.
  static List<Widget> displayOptions(
    BuildContext context,
    ReadingPreferences settings,
  ) {
    final strings = context.l10n;
    final options = settings.readerOptions;
    final ink = settings.palette == Palette.ink;
    final constrained = ink || MediaQuery.disableAnimationsOf(context);
    return [
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
        _ReaderSwitch(
          settings,
          strings.immersiveMode,
          options.immersiveMode,
          (current, value) => current.copyWith(immersiveMode: value),
        ),
      _ReaderSwitch(
        settings,
        strings.bionicReading,
        options.bionic,
        (current, value) => current.copyWith(bionic: value),
      ),
      _ReaderSwitch(
        settings,
        strings.selectableMode,
        options.selectable,
        (current, value) => current.copyWith(
          selectable: value,
          paragraphTranslation: value ? null : false,
        ),
      ),
      _ReaderSwitch(
        settings,
        strings.paragraphTranslationMenu,
        options.paragraphTranslation,
        (current, value) => current.copyWith(
          paragraphTranslation: value,
          selectable: value ? true : null,
        ),
        subtitle: strings.readerParagraphHint,
      ),
      _ReaderSwitch(
        settings,
        strings.showReadingTime,
        options.showReadingTime,
        (current, value) => current.copyWith(showReadingTime: value),
      ),
      _ReaderSwitch(
        settings,
        strings.reducedAnimations,
        constrained || options.reducedMotion,
        constrained
            ? null
            : (current, value) => current.copyWith(reducedMotion: value),
        subtitle: ink
            ? strings.readerMotionInk
            : constrained
            ? strings.readerMotionDevice
            : strings.disableAnimationsForBetterPerformance,
      ),
    ];
  }
}

/// Read the latest options when the user changes a switch, including when
/// another setting finished saving while this row was on screen.
class _ReaderSwitch extends StatelessWidget {
  const _ReaderSwitch(
    this.settings,
    this.title,
    this.value,
    this.change, {
    this.subtitle,
  });
  final ReadingPreferences settings;
  final String title;
  final String? subtitle;
  final bool value;
  final ReaderOptions Function(ReaderOptions, bool)? change;

  @override
  Widget build(BuildContext context) {
    final update = change;
    return SwitchListTile.adaptive(
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle!),
      value: value,
      onChanged: update == null
          ? null
          : (next) => savePreference(
              context,
              () => settings.saveReaderOptions(
                update(settings.readerOptions, next),
              ),
            ),
    );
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

    final body = <Widget>[
      if (!compact && !CollapsibleSettingsScope.shouldCollapse(context))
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
            settings.readerOptions.copyWith(readingBreakReminderEnabled: value),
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
        if (selected.timer.last.restMinutes != selected.timer.first.restMinutes)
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
    ];
    if (CollapsibleSettingsScope.shouldCollapse(context)) {
      return Padding(
        padding: const EdgeInsets.only(top: Space.sm),
        child: CollapsibleSettingsCard(
          storageId: 'reader-section-break',
          icon: Icons.timer_outlined,
          title: s.readingBreakTitle,
          subtitle: enabled
              ? (selected?.name ??
                    s.readingBreakMinutes(options.readingBreakInterval))
              : s.disable,
          children: body,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: Space.lg),
        ...body,
      ],
    );
  }
}

class _LayoutOptions extends StatelessWidget {
  const _LayoutOptions({required this.settings});
  final ReadingPreferences settings;

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final options = settings.readerOptions;
    final heading = Theme.of(context).textTheme.titleMedium;

    void save(ReaderOptions next) =>
        savePreference(context, () => settings.saveReaderOptions(next));

    Widget margin(
      String label,
      IconData icon,
      double current,
      ReaderOptions Function(int) update,
    ) => ReaderOptionSlider(
      key: ValueKey(icon),
      label: label,
      icon: icon,
      value: current,
      max: 64,
      onCommit: (n) {
        final next = update(n.round());
        // Only the switch can unlink margins. A pending right or bottom
        // drag may end after the switch has linked the edges again.
        if (next.separateMargins == settings.readerOptions.separateMargins) {
          save(next);
        }
      },
    );

    final collapse = CollapsibleSettingsScope.shouldCollapse(context);
    final marginControls = <Widget>[
      if (options.margin != null ||
          options.verticalMargin != null ||
          options.separateMargins)
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TextButton(
            onPressed: () =>
                save(settings.readerOptions.copyWith(automaticMargins: true)),
            child: Text(strings.reset),
          ),
        ),
      _ReaderSwitch(
        settings,
        strings.readerSeparateMargins,
        options.separateMargins,
        (current, separate) => separate
            ? current.copyWith(
                margin: settings.sideMargin.round(),
                verticalMargin: settings.verticalMargin.round(),
                rightMargin: settings.sideMargin.round(),
                bottomMargin: settings.verticalMargin.round(),
              )
            : current.copyWith(linkMargins: true),
      ),
      margin(
        options.separateMargins
            ? strings.readerLeftMargin
            : strings.readerHorizontalMargin,
        options.separateMargins
            ? Icons.border_left_rounded
            : Icons.swap_horiz_rounded,
        settings.sideMargin,
        (n) => settings.readerOptions.copyWith(margin: n),
      ),
      if (options.separateMargins)
        margin(
          strings.readerRightMargin,
          Icons.border_right_rounded,
          options.rightMargin?.toDouble() ?? settings.sideMargin,
          (n) => settings.readerOptions.copyWith(rightMargin: n),
        ),
      margin(
        options.separateMargins
            ? strings.readerTopMargin
            : strings.readerVerticalMargin,
        options.separateMargins
            ? Icons.border_top_rounded
            : Icons.swap_vert_rounded,
        settings.verticalMargin,
        (n) => settings.readerOptions.copyWith(verticalMargin: n),
      ),
      if (options.separateMargins)
        margin(
          strings.readerBottomMargin,
          Icons.border_bottom_rounded,
          options.bottomMargin?.toDouble() ?? settings.verticalMargin,
          (n) => settings.readerOptions.copyWith(bottomMargin: n),
        ),
      const SizedBox(height: Space.md),
      Text(strings.readerContentPadding, style: heading),
      margin(
        strings.readerContentTop,
        Icons.vertical_align_top_rounded,
        options.contentTop.toDouble(),
        (n) => settings.readerOptions.copyWith(contentTop: n),
      ),
      margin(
        strings.readerContentBottom,
        Icons.vertical_align_bottom_rounded,
        options.contentBottom.toDouble(),
        (n) => settings.readerOptions.copyWith(contentBottom: n),
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ReaderAlignmentControl(
          options: options,
          onChanged: (next) =>
              save(settings.readerOptions.copyWith(alignment: next.alignment)),
        ),
        if (collapse) ...[
          const SizedBox(height: Space.sm),
          CollapsibleSettingsCard(
            storageId: 'reader-section-margins',
            icon: Icons.crop_free_rounded,
            title: strings.margins,
            subtitle:
                '${strings.formatNumber(settings.sideMargin.round())} × ${strings.formatNumber(settings.verticalMargin.round())}',
            children: marginControls,
          ),
        ] else ...[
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
                  onPressed: () => save(
                    settings.readerOptions.copyWith(automaticMargins: true),
                  ),
                  child: Text(strings.reset),
                ),
            ],
          ),
          ...marginControls.skip(
            options.margin != null ||
                    options.verticalMargin != null ||
                    options.separateMargins
                ? 1
                : 0,
          ),
          const SizedBox(height: Space.lg),
        ],
      ],
    );
  }
}

class _ScrollOptions extends StatelessWidget {
  const _ScrollOptions({required this.settings});
  final ReadingPreferences settings;

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final options = settings.readerOptions;
    final theme = Theme.of(context);
    final children = [
      ReaderOptionSlider(
        sliderKey: const Key('reader-autoscroll-speed'),
        label: strings.optionsAutoScrollSpeed,
        min: 1,
        max: ReaderOptions.maxScrollOffset.toDouble(),
        value: options.scrollSpeed.toDouble(),
        onCommit: (n) => savePreference(
          context,
          () => settings.saveReaderOptions(
            settings.readerOptions.copyWith(scrollSpeed: n.round()),
          ),
        ),
      ),
      Text(strings.readerOffsetHint, style: theme.textTheme.bodySmall),
      ReaderOptionSlider(
        sliderKey: const Key('reader-autoscroll-interval'),
        label: strings.optionsAutoScrollInterval,
        min: 8,
        max: 40,
        divisions: 8,
        value: options.autoScrollIntervalMs.toDouble(),
        format: strings.optionsMsValue,
        onCommit: (n) => savePreference(
          context,
          () => settings.saveReaderOptions(
            settings.readerOptions.copyWith(autoScrollIntervalMs: n.round()),
          ),
        ),
      ),
    ];
    if (CollapsibleSettingsScope.shouldCollapse(context)) {
      return Padding(
        padding: const EdgeInsets.only(top: Space.sm),
        child: CollapsibleSettingsCard(
          storageId: 'reader-section-autoscroll',
          icon: Icons.speed_rounded,
          title: strings.autoScroll,
          subtitle:
              '${strings.formatNumber(options.scrollSpeed)} · ${strings.optionsMsValue(options.autoScrollIntervalMs)}',
          children: children,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: Space.lg),
        Text(strings.autoScroll, style: theme.textTheme.titleMedium),
        ...children,
      ],
    );
  }
}

class _NavigationOptions extends StatelessWidget {
  const _NavigationOptions({required this.settings});
  static bool get supportsVolume =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  final ReadingPreferences settings;

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final options = settings.readerOptions;
    final constrained =
        settings.palette == Palette.ink ||
        MediaQuery.disableAnimationsOf(context);
    final reduced = constrained || options.reducedMotion;
    String movement(ReadingAction? action) => switch (action) {
      ReadingAction.forward =>
        options.mode == ReadingMode.paged
            ? strings.nextPage
            : strings.shortcutForward,
      ReadingAction.backward =>
        options.mode == ReadingMode.paged
            ? strings.imageReaderPrevious
            : strings.shortcutBackward,
      ReadingAction.controls || null => strings.navigationControls,
    };
    final body = <Widget>[
      _ReaderSwitch(
        settings,
        strings.pageTransitions,
        !constrained && options.animate,
        reduced
            ? null
            : (current, value) => current.copyWith(transitions: value),
        subtitle: reduced ? strings.readerMotionTransitions : null,
      ),
      if (options.mode == ReadingMode.paged) ...[
        _ReaderSwitch(
          settings,
          strings.tapZones,
          options.tapZones,
          (current, value) => current.copyWith(tapZones: value),
        ),
        if (options.tapZones)
          _ReaderSwitch(
            settings,
            strings.invertTapping,
            options.invertTaps,
            (current, value) => current.copyWith(invertTaps: value),
            subtitle: strings.readingFlowTapGuide(
              movement(options.tap(0)),
              movement(options.tap(1)),
            ),
          ),
      ],
      ExpansionTile(
        key: const PageStorageKey('chapter-step-filters'),
        tilePadding: EdgeInsets.zero,
        title: Text(strings.stepFilters),
        subtitle: options.filteredSteps
            ? Text(
                [
                  if (options.skipReadChapters) strings.stepUnread,
                  if (options.offlineChapterSteps) strings.stepOffline,
                  if (options.skipRepeatedTitles) strings.stepDifferent,
                ].join(' · '),
              )
            : null,
        children: [
          Text(strings.stepHint, style: Theme.of(context).textTheme.bodySmall),
          _ReaderSwitch(
            settings,
            strings.stepUnread,
            options.skipReadChapters,
            (current, value) => current.copyWith(skipReadChapters: value),
          ),
          _ReaderSwitch(
            settings,
            strings.stepOffline,
            options.offlineChapterSteps,
            (current, value) => current.copyWith(offlineChapterSteps: value),
          ),
          _ReaderSwitch(
            settings,
            strings.stepDifferent,
            options.skipRepeatedTitles,
            (current, value) => current.copyWith(skipRepeatedTitles: value),
          ),
        ],
      ),
      if (supportsVolume) ...[
        _ReaderSwitch(
          settings,
          strings.volumeKeyNavigation,
          options.volumeKeys,
          (current, value) => current.copyWith(volumeKeys: value),
        ),
        if (options.volumeKeys)
          _ReaderSwitch(
            settings,
            strings.invertVolumeKeys,
            options.invertVolume,
            (current, value) => current.copyWith(invertVolume: value),
            subtitle: strings.readingFlowVolumeGuide(
              movement(options.volume(up: true)),
              movement(options.volume(up: false)),
            ),
          ),
      ],
    ];
    if (CollapsibleSettingsScope.shouldCollapse(context)) {
      final active = [
        if (!constrained && options.animate) strings.pageTransitions,
        if (options.mode == ReadingMode.paged && options.tapZones)
          strings.tapZones,
        if (options.filteredSteps) strings.stepFilters,
        if (supportsVolume && options.volumeKeys) strings.volumeKeyNavigation,
      ];
      return Padding(
        padding: const EdgeInsets.only(top: Space.sm),
        child: CollapsibleSettingsCard(
          storageId: 'reader-section-navigation',
          icon: Icons.touch_app_rounded,
          title: strings.navigationControls,
          subtitle: active.isEmpty ? null : active.join(' · '),
          children: body,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: Space.lg),
        Semantics(
          header: true,
          child: Text(
            strings.navigationControls,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        ...body,
      ],
    );
  }
}

/// Reader and listening share drag behavior, thumb dimensions and visibility.
class ReaderScrollbarControls extends StatelessWidget {
  const ReaderScrollbarControls({super.key, required this.settings});
  final ReadingPreferences settings;

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final options = settings.readerOptions;
    final heading = Theme.of(context).textTheme.titleSmall;
    void save(ReaderOptions next) =>
        savePreference(context, () => settings.saveReaderOptions(next));

    final children = <Widget>[
      _ReaderSwitch(
        settings,
        strings.showScrollbar,
        options.showScrollbar,
        (current, value) => current.copyWith(showScrollbar: value),
      ),
      if (options.showScrollbar) ...[
        Semantics(
          header: true,
          child: Text(strings.readingFlowScrollbarSide, style: heading),
        ),
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.xs,
          children: [
            for (final side in ReaderScrollbarSide.values)
              ChoiceChip(
                label: Text(switch (side) {
                  ReaderScrollbarSide.automatic =>
                    strings.readingFlowScrollbarAuto,
                  ReaderScrollbarSide.left => strings.readingFlowScrollbarLeft,
                  ReaderScrollbarSide.right =>
                    strings.readingFlowScrollbarRight,
                }),
                selected: options.scrollbarSide == side,
                onSelected: (selected) {
                  final current = settings.readerOptions;
                  if (selected &&
                      current.showScrollbar &&
                      current.scrollbarSide != side) {
                    save(current.copyWith(scrollbarSide: side));
                  }
                },
              ),
          ],
        ),
        const SizedBox(height: Space.sm),
        Text(strings.readerScrollbarDrag, style: heading),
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
                  if (selected && settings.readerOptions.dragMode != choice) {
                    save(settings.readerOptions.copyWith(dragMode: choice));
                  }
                },
              ),
          ],
        ),
        const SizedBox(height: Space.sm),
        ReaderOptionSlider(
          sliderKey: const Key('reader-scrollbar-width'),
          label: strings.optionsScrollbarWidth,
          min: 2,
          max: 12,
          value: options.scrollbarWidth.toDouble(),
          onCommit: (n) =>
              save(settings.readerOptions.copyWith(scrollbarWidth: n.round())),
        ),
        ReaderOptionSlider(
          sliderKey: const Key('reader-scrollbar-padding'),
          label: strings.optionsScrollbarPadding,
          max: 16,
          value: options.scrollbarPadding.toDouble(),
          onCommit: (n) => save(
            settings.readerOptions.copyWith(scrollbarPadding: n.round()),
          ),
        ),
      ],
    ];
    if (CollapsibleSettingsScope.shouldCollapse(context)) {
      return Padding(
        padding: const EdgeInsets.only(top: Space.sm),
        child: CollapsibleSettingsCard(
          storageId: 'reader-section-scrollbar',
          icon: Icons.unfold_more_rounded,
          title: strings.scrollbarMode,
          subtitle: options.showScrollbar
              ? switch (options.dragMode) {
                  DragMode.full => strings.full,
                  DragMode.thumb => strings.partial,
                  DragMode.disabled => strings.disable,
                }
              : strings.disable,
          children: children,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}
