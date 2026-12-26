part of 'image_viewer.dart';

typedef _ImageDisplay = ({
  bool grayscale,
  bool inverted,
  bool trimPageBorders,
  bool trimStripBorders,
  int quarterTurn,
  bool splitWidePage,
  bool splitWideReversed,
  bool splitWideStrip,
  bool splitWideStripReversed,
  bool doubleTap,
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
    splitWideStrip: options.splitWideStrip,
    splitWideStripReversed: options.splitWideStripReversed,
    doubleTap: options.stripDoubleTapZoom,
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
    splitWideStrip: choice.splitWideStrip,
    splitWideStripReversed: choice.splitWideStripReversed,
    stripDoubleTapZoom: choice.doubleTap,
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
  var splitStrip = initial.splitWideStrip;
  var reverseStrip = initial.splitWideStripReversed;
  var doubleTap = initial.doubleTap;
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
              if (canTrim)
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: Text(s.readingFlowTrimPages),
                  value: trimPageBorders,
                  onChanged: (value) => update(() => trimPageBorders = value),
                ),
              const SizedBox(height: Space.sm),
              Semantics(
                header: true,
                child: Text(s.readingFlowWideDisplay, style: theme.textTheme.titleSmall),
              ),
              Text(
                s.readingFlowWideHint,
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
                    ((0, null), s.readingFlowWideFit),
                    ((1, null), s.readingFlowRotateClockwise),
                    ((-1, null), s.readingFlowRotateCounterclockwise),
                    ((0, false), s.readingFlowSplitOrder),
                    ((0, true), s.readingFlowSplitReverse),
                  ])
                    ChoiceChip(
                      label: Text(label),
                      selected: wide == choice,
                      onSelected: (selected) {
                        if (selected) update(() => wide = choice);
                      },
                    ),
                ],
              ),
              const Divider(),
              if (canTrim)
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: Text(s.readingFlowTrimStrip),
                  value: trimStripBorders,
                  onChanged: (value) => update(() => trimStripBorders = value),
                ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: Text(s.readingFlowSplitStrip),
                value: splitStrip,
                onChanged: (value) => update(() => splitStrip = value),
              ),
              if (splitStrip)
                SwitchListTile.adaptive(
                  contentPadding: const EdgeInsetsDirectional.only(start: Space.md),
                  title: Text(s.readingFlowReverseStrip),
                  value: reverseStrip,
                  onChanged: (value) => update(() => reverseStrip = value),
                ),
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
                      splitWideStrip: splitStrip,
                      splitWideStripReversed: reverseStrip,
                      doubleTap: doubleTap,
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
