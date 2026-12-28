part of 'image_viewer.dart';

typedef _ImageColors = ({
  bool grayscale,
  bool inverted,
  int rgb,
  int strength,
  ImageTintBlend blend,
});

_ImageColors _imageColors(ReaderOptions options) => (
  grayscale: options.imageGrayscale,
  inverted: options.imageInverted,
  rgb: options.imageTintRgb,
  strength: options.imageTintStrength,
  blend: options.imageTintBlend,
);

typedef _ImageDisplay = ({
  _ImageColors colors,
  String pageFit,
  int backgroundRgb,
  int stripGap,
  bool showPageNumber,
  bool immersive,
  bool volume,
  bool invertVolume,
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

// Each blend with a fixed tint is a scale and offset per channel. Compose
// it after grayscale and inversion, leaving the original alpha untouched.
ColorFilter? _imageFilter(_ImageColors colors) {
  final amount = colors.strength / 100;
  if (!colors.grayscale &&
      !colors.inverted &&
      (amount == 0 ||
          colors.blend == ImageTintBlend.multiply && colors.rgb == 0xffffff ||
          colors.blend == ImageTintBlend.screen && colors.rgb == 0)) {
    return null;
  }
  final matrix = List<double>.filled(20, 0)..[18] = 1;
  for (var channel = 0; channel < 3; channel++) {
    final tint = (colors.rgb >> (16 - channel * 8)) & 0xff;
    final (gain, bias) = switch (colors.blend) {
      ImageTintBlend.normal => (1.0 - amount, amount * tint),
      ImageTintBlend.multiply => (1.0 - amount * (1 - tint / 255), 0.0),
      ImageTintBlend.screen => (1.0 - amount * tint / 255, amount * tint),
    };
    final row = channel * 5;
    final scale = colors.inverted ? -gain : gain;
    if (colors.grayscale) {
      matrix[row] = .2126 * scale;
      matrix[row + 1] = .7152 * scale;
      matrix[row + 2] = .0722 * scale;
    } else {
      matrix[row + channel] = scale;
    }
    matrix[row + 4] = colors.inverted ? gain * 255 + bias : bias;
  }
  return ColorFilter.matrix(matrix);
}

/// One reader route owns private adjustments across chapter changes.
class ImageDisplaySession {
  _ImageDisplay? _temporary;
  bool _open = false;

  _ImageDisplay _values(ReaderOptions options) => (
    colors: _imageColors(options),
    pageFit: options.imagePageFit,
    backgroundRgb: options.imageBackgroundRgb,
    stripGap: options.stripPageGap,
    showPageNumber: options.showImagePageNumber,
    immersive: options.immersiveMode,
    volume: options.volumeKeys,
    invertVolume: options.invertVolume,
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

  ReaderOptions _merge(ReaderOptions options, _ImageDisplay choice) =>
      options.copyWith(
        imagePageFit: choice.pageFit,
        imageBackgroundRgb: choice.backgroundRgb,
        stripPageGap: choice.stripGap,
        showImagePageNumber: choice.showPageNumber,
        immersiveMode: choice.immersive,
        volumeKeys: choice.volume,
        invertVolume: choice.invertVolume,
        imageGrayscale: choice.colors.grayscale,
        imageInverted: choice.colors.inverted,
        imageTintRgb: choice.colors.rgb,
        imageTintStrength: choice.colors.strength,
        imageTintBlend: choice.colors.blend,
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
    final initialMode = private ? null : settings.imageReadingDefault;
    bool active() =>
        context.mounted &&
        route?.isCurrent == true &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        current() &&
        settings.incognito == private;
    if (!active()) return;
    _open = true;
    try {
      final result = await _showImageDisplay(
        context,
        initial,
        options: options(settings),
        initialMode: initialMode,
        canTrim: canTrim,
      );
      if (result == null ||
          !context.mounted ||
          !active() ||
          initial != _values(options(settings)) ||
          !private && settings.imageReadingDefault != initialMode) {
        return;
      }
      final (choice, mode) = result;
      if (choice == initial && mode == initialMode) return;
      if (private) {
        _temporary = choice;
        refresh();
      } else {
        await savePreference(context, () async {
          if (choice != initial) {
            await settings.saveReaderOptions(
              _merge(settings.readerOptions, choice),
            );
          }
          // A reader can close or change privacy mode during the first save.
          if (mode != null &&
              mode != initialMode &&
              active() &&
              settings.imageReadingDefault == initialMode) {
            await settings.saveImageReadingMode(mode);
          }
        });
      }
    } finally {
      _open = false;
    }
  }
}

Future<(_ImageDisplay, String?)?> _showImageDisplay(
  BuildContext context,
  _ImageDisplay initial, {
  required ReaderOptions options,
  required String? initialMode,
  required bool canTrim,
}) {
  final private = initialMode == null;
  var mode = initialMode;
  var grayscale = initial.colors.grayscale;
  var inverted = initial.colors.inverted;
  var rgb = initial.colors.rgb;
  var strength = initial.colors.strength;
  var blend = initial.colors.blend;
  final warm = const ReaderOptions().imageTintRgb;
  var background = initial.backgroundRgb;
  var pageFit = _PageFit.fromLayout(initial.pageFit).name;
  var gap = initial.stripGap.clamp(0, 32);
  var showPageNumber = initial.showPageNumber;
  var immersive = initial.immersive;
  var volume = initial.volume;
  var invertVolume = initial.invertVolume;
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
  return sheet<(_ImageDisplay, String?)>(
    context,
    StatefulBuilder(
      builder: (context, update) {
        final s = context.l10n;
        final theme = Theme.of(context);
        final android =
            !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
        void close([_ImageDisplay? result]) {
          if (ModalRoute.isCurrentOf(context) == true) {
            Navigator.pop(context, result == null ? null : (result, mode));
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
            ReadingAction.forward =>
              strip ? s.imageReaderScreenDown : s.nextPage,
            ReadingAction.backward =>
              strip ? s.imageReaderScreenUp : s.imageReaderPrevious,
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
                        ImageTapZones.inherit =>
                          strip
                              ? s.readingFlowTapDefault
                              : s.readingFlowTapText,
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
                      ? s.readingFlowVerticalTapGuide(
                          movement(start),
                          movement(end),
                        )
                      : s.readingFlowTapGuide(movement(start), movement(end)),
                  style: hint,
                ),
              ),
              if (showDirection) Text(s.readingFlowTapSidesRtl, style: hint),
            ],
          );
        }

        Widget wideChoices({required bool strip}) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(
                strip
                    ? s.readingFlowStripWideDisplay
                    : s.readingFlowWideDisplay,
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
                  (
                    (0, null),
                    strip ? s.readingFlowStripWhole : s.readingFlowWideFit,
                  ),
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

        final fields = Padding(
          padding: Space.sheet.copyWith(bottom: Space.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child: Text(
                  s.readingFlowImageDisplay,
                  style: theme.textTheme.titleLarge,
                ),
              ),
              const SizedBox(height: Space.sm),
              Text(
                private
                    ? s.readingFlowImageSession
                    : s.readingFlowImageDefaults,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: Space.sm),
              if (!private) ...[
                DropdownButtonFormField<String>(
                  key: const Key('image-default-layout'),
                  initialValue: mode,
                  decoration: InputDecoration(
                    labelText: s.imageReaderDefaultMode,
                  ),
                  isExpanded: true,
                  itemHeight: null,
                  items: [
                    DropdownMenuItem(
                      value: 'source',
                      child: Text(s.imageReaderSourceLayout),
                    ),
                    for (final item in _imageModes(s).entries)
                      DropdownMenuItem(
                        value: item.key,
                        child: Text(item.value),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) update(() => mode = value);
                  },
                ),
                const SizedBox(height: Space.sm),
              ],
              DropdownButtonFormField<String>(
                key: const Key('image-default-fit'),
                initialValue: pageFit,
                decoration: InputDecoration(labelText: s.imageReaderDefaultFit),
                isExpanded: true,
                itemHeight: null,
                items: [
                  for (final fit in _PageFit.values)
                    DropdownMenuItem(
                      value: fit.name,
                      child: Text(fit.label(s)),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) update(() => pageFit = value);
                },
              ),
              if (!private) ...[
                const SizedBox(height: Space.xs),
                Text(
                  s.imageReaderLayoutHint,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: Text(s.showPageNumber),
                value: showPageNumber,
                onChanged: (value) => update(() => showPageNumber = value),
              ),
              if (android) ...[
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: Text(s.immersiveMode),
                  value: immersive,
                  onChanged: (value) => update(() => immersive = value),
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: Text(s.volumeKeyNavigation),
                  value: volume,
                  onChanged: (value) => update(() => volume = value),
                ),
                if (volume)
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.invertVolumeKeys),
                    value: invertVolume,
                    onChanged: (value) => update(() => invertVolume = value),
                  ),
              ],
              ReaderColorChoice(
                label: s.backgroundColor,
                value: background < 0 ? null : Color(0xff000000 | background),
                fallback: theme.colorScheme.surfaceContainerLowest,
                onChanged: (color) => update(() {
                  background = color == null ? -1 : color.toARGB32() & 0xffffff;
                }),
              ),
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
              ReaderOptionSlider(
                sliderKey: const Key('image-tint-strength'),
                label: s.readingFlowTintStrength,
                value: strength.toDouble(),
                max: 80,
                format: (value) =>
                    value == 0 ? s.off : s.readerProgressPercent(value),
                onCommit: (value) => update(() => strength = value.round()),
              ),
              Wrap(
                spacing: Space.sm,
                runSpacing: Space.xs,
                children: [
                  ActionChip(
                    avatar: const Icon(Icons.wb_sunny_outlined),
                    label: Text(s.readingFlowWarmTint),
                    onPressed: () => update(() {
                      rgb = warm;
                      strength = 40;
                      blend = ImageTintBlend.multiply;
                    }),
                  ),
                  if (strength > 0)
                    ActionChip(
                      label: Text(s.off),
                      onPressed: () => update(() => strength = 0),
                    ),
                ],
              ),
              if (strength > 0) ...[
                ReaderColorChoice(
                  label: s.readingFlowImageTint,
                  value: Color(0xff000000 | rgb),
                  fallback: Color(0xff000000 | warm),
                  onChanged: (color) => update(() {
                    rgb = color == null ? warm : color.toARGB32() & 0xffffff;
                  }),
                ),
                Text(s.readingFlowTintBlend, style: theme.textTheme.titleSmall),
                Wrap(
                  spacing: Space.sm,
                  runSpacing: Space.xs,
                  children: [
                    for (final mode in ImageTintBlend.values)
                      ChoiceChip(
                        label: Text(switch (mode) {
                          ImageTintBlend.normal => s.readingFlowRotateNormal,
                          ImageTintBlend.multiply => s.readingFlowTintMultiply,
                          ImageTintBlend.screen => s.readingFlowTintScreen,
                        }),
                        selected: blend == mode,
                        onSelected: (selected) {
                          if (selected) update(() => blend = mode);
                        },
                      ),
                  ],
                ),
              ],
              const SizedBox(height: Space.md),
              Row(
                children: [
                  Expanded(
                    child: ReaderOptionSlider(
                      label: s.readingFlowDoubleTapDuration,
                      value: zoomMs.toDouble(),
                      max: 500,
                      divisions: 50,
                      format: (ms) => ms == 0
                          ? s.readingFlowInstantZoom
                          : s.optionsMsValue(ms),
                      onCommit: (value) => update(() => zoomMs = value.round()),
                    ),
                  ),
                  IconButton(
                    tooltip: s.readingFlowRestoreZoomDuration(
                      s.optionsMsValue(defaultZoomMs),
                    ),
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
              ReaderOptionSlider(
                sliderKey: const Key('image-strip-gap'),
                label: s.imageReaderStripGap,
                value: gap.toDouble(),
                max: 32,
                format: (value) => value == 0
                    ? s.imageReaderSeamless
                    : s.readerSpacingPixels(s.formatNumber(value)),
                onCommit: (value) => update(() => gap = value.round()),
              ),
              ReaderOptionSlider(
                label: s.imageReaderWebtoon,
                format: s.readingFlowStripPadding,
                value: padding.toDouble(),
                max: 25,
                divisions: 25,
                onCommit: (value) => update(() => padding = value.round()),
              ),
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
            ],
          ),
        );
        void apply() => close((
          pageFit: pageFit,
          backgroundRgb: background,
          stripGap: gap,
          showPageNumber: showPageNumber,
          immersive: immersive,
          volume: volume,
          invertVolume: invertVolume,
          colors: (
            grayscale: grayscale,
            inverted: inverted,
            rgb: rgb,
            strength: strength,
            blend: blend,
          ),
          trimPageBorders: trimPageBorders,
          trimStripBorders: trimStripBorders,
          quarterTurn: wide.$1,
          splitWidePage: wide.$2 != null,
          splitWideReversed: wide.$2 ?? initial.splitWideReversed,
          stripQuarterTurn: stripWide.$1,
          splitWideStrip: stripWide.$2 != null,
          splitWideStripReversed:
              stripWide.$2 ?? initial.splitWideStripReversed,
          pageTapZones: pageTapZones,
          stripTapZones: stripTapZones,
          invertPageTaps: invertPageTaps,
          invertStripTaps: invertStripTaps,
          doubleTap: doubleTap,
          doubleTapZoomMs: zoomMs,
          padding: padding,
        ));

        final actions = Padding(
          padding: Space.sheet.copyWith(bottom: Space.md),
          child: Wrap(
            alignment: WrapAlignment.end,
            spacing: Space.sm,
            runSpacing: Space.xs,
            children: [
              TextButton(onPressed: close, child: Text(s.cancel)),
              FilledButton(onPressed: apply, child: Text(s.apply)),
            ],
          ),
        );
        return LayoutBuilder(
          builder: (context, constraints) {
            // Keep Apply in reach. With a short keyboard-inset sheet or very
            // large labels, let both actions flow with the settings instead.
            final label = MediaQuery.textScalerOf(context).scale(14);
            if (constraints.maxHeight <
                    math.max(Space.target * 5, label * 12) ||
                constraints.maxWidth < Space.target * 5) {
              return SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [fields, actions],
                ),
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(child: SingleChildScrollView(child: fields)),
                const Divider(height: 1),
                actions,
              ],
            );
          },
        );
      },
    ),
  );
}
