part of 'image_viewer.dart';

typedef _ImageDisplay = ({
  bool grayscale,
  bool inverted,
  bool trimPageBorders,
  bool trimStripBorders,
  int quarterTurn,
  bool splitWidePage,
  bool splitWideReversed,
  int stripQuarterTurn,
  bool splitWideStrip,
  bool splitWideStripReversed,
  ImageTapZones pageTapZones,
  ImageTapZones stripTapZones,
  bool invertPageTaps,
  bool invertStripTaps,
  bool doubleTap,
  int doubleTapZoomMs,
  int padding,
});

// Luminance and inversion share one pass. Alpha stays unchanged, including
// transparent pixels in the margins of a page.
ColorFilter? _imageFilter(ReaderOptions options) =>
    switch ((options.imageGrayscale, options.imageInverted)) {
      (false, false) => null,
      (false, true) => const ColorFilter.matrix([
        -1, 0, 0, 0, 255,
        0, -1, 0, 0, 255,
        0, 0, -1, 0, 255,
        0, 0, 0, 1, 0,
      ]),
      (true, false) => const ColorFilter.matrix([
        .2126, .7152, .0722, 0, 0,
        .2126, .7152, .0722, 0, 0,
        .2126, .7152, .0722, 0, 0,
        0, 0, 0, 1, 0,
      ]),
      (true, true) => const ColorFilter.matrix([
        -.2126, -.7152, -.0722, 0, 255,
        -.2126, -.7152, -.0722, 0, 255,
        -.2126, -.7152, -.0722, 0, 255,
        0, 0, 0, 1, 0,
      ]),
    };

/// One reader route owns private adjustments across chapter changes.
class ImageDisplaySession {
  _ImageDisplay? _temporary;
  bool _open = false;

  _ImageDisplay _values(ReaderOptions options) => (
    grayscale: options.imageGrayscale,
    inverted: options.imageInverted,
    trimPageBorders: options.trimPageBorders,
    trimStripBorders: options.trimStripBorders,
    quarterTurn: options.splitWidePage ? 0 : options.imageQuarterTurn,
    splitWidePage: options.splitWidePage,
    splitWideReversed: options.splitWideReversed,
    stripQuarterTurn: options.splitWideStrip ? 0 : options.stripQuarterTurn,
    splitWideStrip: options.splitWideStrip,
    splitWideStripReversed: options.splitWideStripReversed,
    pageTapZones: options.pageTapZones,
    stripTapZones: options.stripTapZones,
    invertPageTaps: options.invertPageTaps,
    invertStripTaps: options.invertStripTaps,
    doubleTap: options.stripDoubleTapZoom,
    doubleTapZoomMs: options.doubleTapZoomMs,
    padding: options.stripSidePadding,
  );

  ReaderOptions _merge(ReaderOptions options, _ImageDisplay choice) => options.copyWith(
    imageGrayscale: choice.grayscale,
    imageInverted: choice.inverted,
    trimPageBorders: choice.trimPageBorders,
    trimStripBorders: choice.trimStripBorders,
    imageQuarterTurn: choice.splitWidePage ? 0 : choice.quarterTurn,
    splitWidePage: choice.splitWidePage,
    splitWideReversed: choice.splitWideReversed,
    stripQuarterTurn: choice.splitWideStrip ? 0 : choice.stripQuarterTurn,
    splitWideStrip: choice.splitWideStrip,
    splitWideStripReversed: choice.splitWideStripReversed,
    pageTapZones: choice.pageTapZones,
    stripTapZones: choice.stripTapZones,
    invertPageTaps: choice.invertPageTaps,
    invertStripTaps: choice.invertStripTaps,
    stripDoubleTapZoom: choice.doubleTap,
    doubleTapZoomMs: choice.doubleTapZoomMs,
    stripSidePadding: choice.padding,
  );

  ReaderOptions options(ReadingPreferences settings) {
    final temporary = _temporary;
    return settings.incognito && temporary != null
        ? _merge(settings.readerOptions, temporary)
        : settings.readerOptions;
  }

  Future<void> edit(
    BuildContext context,
    ReadingPreferences settings, {
    required bool Function() current,
    required VoidCallback refresh,
    bool canTrim = false,
  }) async {
    if (_open || !context.mounted) return;
    final route = ModalRoute.of(context);
    final private = settings.incognito;
    final initial = _values(options(settings));
    bool active() => context.mounted && route?.isCurrent == true &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        current() && settings.incognito == private;
    if (!active()) return;
    _open = true;
    try {
      final choice = await _showImageDisplay(
        context,
        initial,
        options: options(settings),
        private: private,
        canTrim: canTrim,
      );
      if (choice == null || choice == initial || !context.mounted ||
          !active() || initial != _values(options(settings))) return;
      if (private) {
        _temporary = choice;
        refresh();
      } else {
        await savePreference(context, () => settings.saveReaderOptions(
          _merge(settings.readerOptions, choice),
        ));
      }
    } finally {
      _open = false;
    }
  }
}

Future<_ImageDisplay?> _showImageDisplay(
  BuildContext context,
  _ImageDisplay initial, {
  required ReaderOptions options,
  required bool private,
  required bool canTrim,
}) {
  var grayscale = initial.grayscale;
  var inverted = initial.inverted;
  var trimPageBorders = initial.trimPageBorders;
  var trimStripBorders = initial.trimStripBorders;
  var wide = (
    initial.quarterTurn,
    initial.splitWidePage ? initial.splitWideReversed : null,
  );
  var stripWide = (
    initial.stripQuarterTurn,
    initial.splitWideStrip ? initial.splitWideStripReversed : null,
  );
  var pageTapZones = initial.pageTapZones;
  var stripTapZones = initial.stripTapZones;
  var invertPageTaps = initial.invertPageTaps;
  var invertStripTaps = initial.invertStripTaps;
  var doubleTap = initial.doubleTap;
  final defaultZoomMs = const ReaderOptions().doubleTapZoomMs;
  var zoomMs = initial.doubleTapZoomMs.clamp(0, 500);
  var padding = initial.padding.clamp(0, 25);
  return sheet<_ImageDisplay>(
    context,
    StatefulBuilder(
      builder: (context, update) {
        final s = context.l10n;
        final theme = Theme.of(context);
        void close([_ImageDisplay? result]) {
          if (ModalRoute.isCurrentOf(context) == true) {
            Navigator.pop(context, result);
          }
        }

        final preview = options.copyWith(
          pageTapZones: pageTapZones,
          stripTapZones: stripTapZones,
          invertPageTaps: invertPageTaps,
          invertStripTaps: invertStripTaps,
        );
        Widget taps({required bool strip}) {
          final zones = strip ? stripTapZones : pageTapZones;
          final vertical = zones == ImageTapZones.vertical;
          final explicit = vertical || zones == ImageTapZones.horizontal;
          final title = strip ? s.readingFlowStripTaps : s.readingFlowPageTaps;
          // A book or an online chapter can override the default direction.
          // Give a labeled LTR example for pages and explain the RTL swap.
          ReadingAction edge(double at) => preview.imageTap(
            x: vertical ? .5 : at,
            y: vertical ? at : .5,
            strip: strip,
            rtl: strip && Directionality.of(context) == TextDirection.rtl,
          );
          String movement(ReadingAction action) => switch (action) {
            ReadingAction.forward => strip ? s.imageReaderScreenDown : s.nextPage,
            ReadingAction.backward => strip ? s.imageReaderScreenUp : s.imageReaderPrevious,
            ReadingAction.controls => s.navigationControls,
          };
          final start = edge(0), end = edge(1);
          final controlsOnly = start == ReadingAction.controls && end == start;
          final showDirection = !strip && !controlsOnly && !vertical;
          final hint = theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButtonFormField<ImageTapZones>(
                key: ValueKey(('image-tap-zones', strip)),
                initialValue: zones,
                decoration: InputDecoration(labelText: title),
                isExpanded: true,
                itemHeight: null,
                items: [
                  for (final choice in ImageTapZones.values)
                    DropdownMenuItem(
                      value: choice,
                      child: Text(switch (choice) {
                        ImageTapZones.inherit => strip ? s.readingFlowTapDefault : s.readingFlowTapText,
                        ImageTapZones.horizontal => s.readingFlowTapHorizontal,
                        ImageTapZones.vertical => s.readingFlowTapVertical,
                        ImageTapZones.disabled => s.disabled,
                      }),
                    ),
                ],
                onChanged: (choice) {
                  if (choice == null || choice == zones) return;
                  update(() {
                    if (strip) {
                      stripTapZones = choice;
                    } else {
                      pageTapZones = choice;
                    }
                  });
                },
              ),
              if (explicit)
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: Text(s.invertTapping),
                  value: strip ? invertStripTaps : invertPageTaps,
                  onChanged: (value) => update(() {
                    if (strip) {
                      invertStripTaps = value;
                    } else {
                      invertPageTaps = value;
                    }
                  }),
                )
              else
                const SizedBox(height: Space.xs),
              if (showDirection)
                Text(s.imageReaderLtr, style: theme.textTheme.labelMedium),
              Semantics(
                liveRegion: true,
                child: Text(
                  controlsOnly
                      ? s.readingFlowTapControlsOnly
                      : vertical
                      ? s.readingFlowVerticalTapGuide(movement(start), movement(end))
                      : s.readingFlowTapGuide(movement(start), movement(end)),
                  style: hint,
                ),
              ),
              if (showDirection)
                Text(s.readingFlowTapSidesRtl, style: hint),
            ],
          );
        }

        Widget wideChoices({required bool strip}) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(
                strip ? s.readingFlowStripWideDisplay : s.readingFlowWideDisplay,
                style: theme.textTheme.titleSmall,
              ),
            ),
            Text(
              strip ? s.readingFlowStripWideHint : s.readingFlowWideHint,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: Space.xs),
            Wrap(
              spacing: Space.sm,
              runSpacing: Space.xs,
              children: [
                for (final (choice, label) in [
                  ((0, null), strip ? s.readingFlowStripWhole : s.readingFlowWideFit),
                  ((1, null), s.readingFlowRotateClockwise),
                  ((-1, null), s.readingFlowRotateCounterclockwise),
                  ((0, false), s.readingFlowSplitOrder),
                  ((0, true), s.readingFlowSplitReverse),
                ])
                  ChoiceChip(
                    label: Text(label),
                    selected: (strip ? stripWide : wide) == choice,
                    onSelected: (selected) {
                      if (!selected) return;
                      update(() {
                        if (strip) {
                          stripWide = choice;
                        } else {
                          wide = choice;
                        }
                      });
                    },
                  ),
              ],
            ),
          ],
        );

        return SingleChildScrollView(
          padding: Space.sheet,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child: Text(s.readingFlowImageDisplay, style: theme.textTheme.titleLarge),
              ),
              const SizedBox(height: Space.sm),
              Text(
                private ? s.readingFlowImageSession : s.readingFlowImageDefaults,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: Space.sm),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: Text(s.readingFlowGrayscale),
                value: grayscale,
                onChanged: (value) => update(() => grayscale = value),
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: Text(s.readingFlowInvertImages),
                value: inverted,
                onChanged: (value) => update(() => inverted = value),
              ),
              Row(
                children: [
                  Expanded(
                    child: ReaderOptionSlider(
                      label: s.readingFlowDoubleTapDuration,
                      value: zoomMs.toDouble(),
                      max: 500,
                      divisions: 50,
                      format: (ms) => ms == 0 ? s.readingFlowInstantZoom : s.optionsMsValue(ms),
                      onCommit: (value) => update(() => zoomMs = value.round()),
                    ),
                  ),
                  IconButton(
                    tooltip: s.readingFlowRestoreZoomDuration(s.optionsMsValue(defaultZoomMs)),
                    icon: const Icon(Icons.restore_rounded),
                    onPressed: zoomMs == defaultZoomMs
                        ? null
                        : () => update(() => zoomMs = defaultZoomMs),
                  ),
                ],
              ),
              if (!options.animate ||
                  MediaQuery.disableAnimationsOf(context) ||
                  !activeMotion(context))
                Text(
                  s.readingFlowZoomNoMotion,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              if (canTrim)
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: Text(s.readingFlowTrimPages),
                  value: trimPageBorders,
                  onChanged: (value) => update(() => trimPageBorders = value),
                ),
              const SizedBox(height: Space.sm),
              wideChoices(strip: false),
              const SizedBox(height: Space.md),
              taps(strip: false),
              const Divider(),
              const SizedBox(height: Space.sm),
              taps(strip: true),
              if (canTrim)
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: Text(s.readingFlowTrimStrip),
                  value: trimStripBorders,
                  onChanged: (value) => update(() => trimStripBorders = value),
                ),
              const SizedBox(height: Space.sm),
              wideChoices(strip: true),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: Text(s.readingFlowStripDoubleTap),
                value: doubleTap,
                onChanged: (value) => update(() => doubleTap = value),
              ),
              ReaderOptionSlider(
                label: s.imageReaderWebtoon,
                format: s.readingFlowStripPadding,
                value: padding.toDouble(),
                max: 25,
                divisions: 25,
                onCommit: (value) => update(() => padding = value.round()),
              ),
              const SizedBox(height: Space.sm),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: Space.sm,
                runSpacing: Space.xs,
                children: [
                  TextButton(onPressed: close, child: Text(s.cancel)),
                  FilledButton(
                    onPressed: () => close((
                      grayscale: grayscale,
                      inverted: inverted,
                      trimPageBorders: trimPageBorders,
                      trimStripBorders: trimStripBorders,
                      quarterTurn: wide.$1,
                      splitWidePage: wide.$2 != null,
                      splitWideReversed: wide.$2 ?? initial.splitWideReversed,
                      stripQuarterTurn: stripWide.$1,
                      splitWideStrip: stripWide.$2 != null,
                      splitWideStripReversed: stripWide.$2 ?? initial.splitWideStripReversed,
                      pageTapZones: pageTapZones,
                      stripTapZones: stripTapZones,
                      invertPageTaps: invertPageTaps,
                      invertStripTaps: invertStripTaps,
                      doubleTap: doubleTap,
                      doubleTapZoomMs: zoomMs,
                      padding: padding,
                    )),
                    child: Text(s.apply),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    ),
  );
}
