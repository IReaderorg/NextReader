import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../../preferences/presentation/reader_controls.dart';
import '../domain/reader_options.dart';

/// Shared between the quick reading sheet and full preferences page.
class ReaderNavigationControls extends StatefulWidget {
  const ReaderNavigationControls({super.key, required this.settings});
  final ReadingPreferences settings;
  @override
  State<ReaderNavigationControls> createState() =>
      _ReaderNavigationControlsState();
}

class _ReaderNavigationControlsState extends State<ReaderNavigationControls> {
  double? _horizontal, _vertical;

  void _save(ReaderOptions next) {
    savePreference(context, () => widget.settings.saveReaderOptions(next));
  }

  Widget _toggle(String title, bool value, ReaderOptions next) =>
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: Text(title),
        value: value,
        onChanged: (_) => _save(next),
      );

  Widget _margin(bool horizontal) {
    final settings = widget.settings;
    final value = horizontal
        ? _horizontal ?? settings.sideMargin
        : _vertical ?? settings.verticalMargin;
    return Row(
      children: [
        Icon(horizontal ? Icons.swap_horiz_rounded : Icons.swap_vert_rounded),
        Expanded(
          child: Slider(
            value: value.clamp(0.0, 64.0),
            min: 0,
            max: 64,
            divisions: 64,
            label: context.l10n.formatNumber(value.round()),
            onChanged: (n) => setState(() {
              if (horizontal) {
                _horizontal = n;
              } else {
                _vertical = n;
              }
            }),
            onChangeEnd: (n) {
              setState(() {
                _horizontal = null;
                _vertical = null;
              });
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
    final alignments = {
      ProseAlignment.left: (
        Icons.format_align_left_rounded,
        strings.textAlignLeft,
      ),
      ProseAlignment.center: (
        Icons.format_align_center_rounded,
        strings.textAlignCenter,
      ),
      ProseAlignment.right: (
        Icons.format_align_right_rounded,
        strings.textAlignRight,
      ),
      ProseAlignment.justify: (
        Icons.format_align_justify_rounded,
        strings.textAlignJustify,
      ),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(strings.readingMode, style: heading),
        const SizedBox(height: Space.sm),
        Wrap(
          spacing: Space.sm,
          children: [
            for (final mode in ReadingMode.values)
              ChoiceChip(
                label: Text(
                  mode == ReadingMode.paged
                      ? strings.pageMode
                      : strings.scrollMode,
                ),
                selected: mode == options.mode,
                onSelected: (selected) {
                  if (selected) _save(options.copyWith(mode: mode));
                },
              ),
          ],
        ),
        const SizedBox(height: Space.lg),
        Text(strings.textAlignment, style: heading),
        Wrap(
          spacing: Space.sm,
          children: [
            for (final item in alignments.entries)
              IconButton.filledTonal(
                tooltip: item.value.$2,
                icon: Icon(item.value.$1),
                isSelected: options.alignment == item.key,
                onPressed: () => _save(options.copyWith(alignment: item.key)),
              ),
          ],
        ),
        const SizedBox(height: Space.lg),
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
        _margin(true),
        _margin(false),
        const SizedBox(height: Space.lg),
        Text(strings.navigationControls, style: heading),
        _toggle(
          strings.pageTransitions,
          options.transitions,
          options.copyWith(transitions: !options.transitions),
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
