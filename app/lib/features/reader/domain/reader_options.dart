import 'dart:convert';

enum ReadingMode { continuous, paged, infinite }

enum ProseAlignment { left, center, right, justify }

enum DragMode { full, thumb, disabled }

enum ReaderScrollbarSide { automatic, left, right }

enum ImageTintBlend { normal, multiply, screen }

enum ImageTapZones { inherit, horizontal, vertical, disabled }

enum ReadingAction { forward, backward, controls }

final class ReaderOptions {
  const ReaderOptions({
    this.mode = ReadingMode.continuous,
    this.alignment = ProseAlignment.left,
    this.margin,
    this.verticalMargin,
    this.contentTop = 0,
    this.contentBottom = 0,
    this.rightMargin,
    this.bottomMargin,
    this.pageTapZones = ImageTapZones.inherit,
    this.stripTapZones = ImageTapZones.inherit,
    this.invertPageTaps = false,
    this.invertStripTaps = false,
    this.tapZones = true,
    this.invertTaps = false,
    this.volumeKeys = false,
    this.invertVolume = false,
    this.skipReadChapters = false,
    this.offlineChapterSteps = false,
    this.skipRepeatedTitles = false,
    this.customBrightness = false,
    this.brightness = maxBrightness,
    String imagePageFit = 'contain',
    int stripPageGap = 0,
    int imageBackgroundRgb = -1,
    this.showImagePageNumber = false,
    this.imageGrayscale = false,
    this.imageInverted = false,
    this.imageTintRgb = 0xffe0aa,
    this.imageTintStrength = 0,
    this.imageTintBlend = ImageTintBlend.normal,
    this.trimPageBorders = false,
    this.trimStripBorders = false,
    this.imageQuarterTurn = 0,
    this.stripQuarterTurn = 0,
    this.splitWidePage = false,
    this.splitWideReversed = false,
    this.splitWideStrip = false,
    this.splitWideStripReversed = false,
    this.stripDoubleTapZoom = true,
    this.doubleTapZoomMs = 170,
    this.stripSidePadding = 0,
    this.textShadow = false,
    this.transitions = true,
    this.showScrollbar = true,
    this.selectable = false,
    this.paragraphTranslation = false,
    this.immersiveMode = false,
    this.paragraphIndent = 8,
    this.bionic = false,
    this.showReadingTime = false,
    this.readingBreakReminderEnabled = false,
    this._readingBreakInterval = defaultBreakInterval,
    this.readingBreakPluginKey,
    this.reducedMotion = false,
    this.dragMode = DragMode.full,
    this.scrollbarSide = ReaderScrollbarSide.automatic,
    this.scrollSpeed = 1,
    this.autoScrollIntervalMs = 16,
    this.weight = 400,
    this.letterSpacing = 0,
    this.readingSpeedWpm = 225,
    this.scrollbarWidth = 2,
    this.scrollbarPadding = 4,
    this.paragraphGap,
    this.ink,
    this.paper,
  }) : imagePageFit = imagePageFit == 'width' || imagePageFit == 'height'
           ? imagePageFit
           : 'contain',
       stripPageGap = stripPageGap < 0
           ? 0
           : stripPageGap > 32
           ? 32
           : stripPageGap,
       imageBackgroundRgb =
           imageBackgroundRgb >= 0 && imageBackgroundRgb <= 0xffffff
           ? imageBackgroundRgb
           : -1;

  final bool showScrollbar, selectable, bionic, showReadingTime, reducedMotion;
  static const defaultBreakInterval = 60;
  static const readingBreakIntervals = [30, 45, 60, 90, 120];
  final bool readingBreakReminderEnabled;
  final String? readingBreakPluginKey;
  static final _timerIdentity = RegExp(r'^[0-9a-f]{64}$');
  static String? _timerKey(Object? value) =>
      value is String && value.length == 64 && _timerIdentity.hasMatch(value)
      ? value
      : null;
  final int _readingBreakInterval;
  int get readingBreakInterval => _breakInterval(_readingBreakInterval);
  static int _breakInterval(Object? value) =>
      value is int && readingBreakIntervals.contains(value)
      ? value
      : defaultBreakInterval;

  final String imagePageFit;
  final int stripPageGap;

  // A negative value follows the reader surface. Zero is opaque black.
  final int imageBackgroundRgb;
  final bool showImagePageNumber;
  final bool imageGrayscale, imageInverted, stripDoubleTapZoom;
  final int imageTintRgb, imageTintStrength;
  final ImageTintBlend imageTintBlend;
  final int doubleTapZoomMs;
  final bool trimPageBorders, trimStripBorders;

  /// Rotate a landscape page on a portrait screen (-1 left, 1 right).
  final int imageQuarterTurn;
  final int stripQuarterTurn;
  final bool splitWidePage, splitWideReversed;
  final bool splitWideStrip, splitWideStripReversed;
  final int stripSidePadding;

  final bool skipReadChapters, offlineChapterSteps, skipRepeatedTitles;
  bool get filteredSteps =>
      skipReadChapters || offlineChapterSteps || skipRepeatedTitles;

  final bool textShadow;
  final bool paragraphTranslation;
  final bool immersiveMode;
  final int paragraphIndent;
  final DragMode dragMode;
  final ReaderScrollbarSide scrollbarSide;
  bool get animate => transitions && !reducedMotion;
  final int scrollSpeed,
      autoScrollIntervalMs,
      weight,
      letterSpacing,
      readingSpeedWpm,
      scrollbarWidth,
      scrollbarPadding;
  double get letterSpacingPx => letterSpacing * 0.25;
  final int? paragraphGap, ink, paper;
  double spacing(double size) =>
      paragraphGap?.toDouble() ?? (size / 2).floorToDouble().clamp(4, 24);
  final ReadingMode mode;
  final ProseAlignment alignment;
  final int contentTop, contentBottom;
  static const maxScrollOffset = 20;
  final int? margin, verticalMargin, rightMargin, bottomMargin;
  bool get separateMargins => rightMargin != null || bottomMargin != null;
  final ImageTapZones pageTapZones, stripTapZones;
  final bool invertPageTaps, invertStripTaps;
  final bool tapZones, invertTaps, volumeKeys, invertVolume, transitions;
  // Percent of the Android window range. Zero is a valid override.
  static const minBrightness = 0;
  static const minControlsBrightness = 10;
  static const maxBrightness = 50;
  final bool customBrightness;
  final int brightness;
  int? get windowBrightness =>
      customBrightness &&
          brightness >= minBrightness &&
          brightness <= maxBrightness
      ? brightness
      : null;

  ReaderOptions copyWith({
    ReadingMode? mode,
    ProseAlignment? alignment,
    int? margin,
    int? verticalMargin,
    int? contentTop,
    int? contentBottom,
    int? rightMargin,
    int? bottomMargin,
    bool linkMargins = false,
    bool automaticMargins = false,
    ImageTapZones? pageTapZones,
    ImageTapZones? stripTapZones,
    bool? invertPageTaps,
    bool? invertStripTaps,
    bool? tapZones,
    bool? invertTaps,
    bool? volumeKeys,
    bool? invertVolume,
    bool? skipReadChapters,
    bool? offlineChapterSteps,
    bool? skipRepeatedTitles,
    bool? customBrightness,
    int? brightness,
    String? imagePageFit,
    int? stripPageGap,
    int? imageBackgroundRgb,
    bool? showImagePageNumber,
    bool? imageGrayscale,
    bool? imageInverted,
    int? imageTintRgb,
    int? imageTintStrength,
    ImageTintBlend? imageTintBlend,
    bool? trimPageBorders,
    bool? trimStripBorders,
    int? imageQuarterTurn,
    int? stripQuarterTurn,
    bool? splitWidePage,
    bool? splitWideReversed,
    bool? splitWideStrip,
    bool? splitWideStripReversed,
    bool? stripDoubleTapZoom,
    int? doubleTapZoomMs,
    int? stripSidePadding,
    bool? textShadow,
    bool? transitions,
    bool? showScrollbar,
    bool? selectable,
    bool? paragraphTranslation,
    bool? immersiveMode,
    int? paragraphIndent,
    bool? bionic,
    bool? showReadingTime,
    bool? readingBreakReminderEnabled,
    int? readingBreakInterval,
    String? readingBreakPluginKey,
    bool? reducedMotion,
    DragMode? dragMode,
    ReaderScrollbarSide? scrollbarSide,
    int? scrollSpeed,
    int? autoScrollIntervalMs,
    int? weight,
    int? letterSpacing,
    int? readingSpeedWpm,
    int? scrollbarWidth,
    int? scrollbarPadding,
    int? paragraphGap,
    int? ink,
    int? paper,
    bool resetType = false,
    bool resetInk = false,
    bool resetPaper = false,
  }) => ReaderOptions(
    weight: resetType ? 400 : (weight ?? this.weight).clamp(1, 900),
    letterSpacing: resetType
        ? 0
        : (letterSpacing ?? this.letterSpacing).clamp(-2, 8),
    readingSpeedWpm: (readingSpeedWpm ?? this.readingSpeedWpm).clamp(100, 600),
    scrollbarWidth: (scrollbarWidth ?? this.scrollbarWidth).clamp(2, 12),
    scrollbarPadding: (scrollbarPadding ?? this.scrollbarPadding).clamp(0, 16),
    paragraphGap: resetType
        ? null
        : paragraphGap?.clamp(0, 24) ?? this.paragraphGap,
    ink: resetInk ? null : ink ?? this.ink,
    paper: resetPaper ? null : paper ?? this.paper,
    mode: mode ?? this.mode,
    alignment: alignment ?? this.alignment,
    margin: automaticMargins ? null : margin ?? this.margin,
    verticalMargin: automaticMargins
        ? null
        : verticalMargin ?? this.verticalMargin,
    contentTop: (contentTop ?? this.contentTop).clamp(0, 64),
    contentBottom: (contentBottom ?? this.contentBottom).clamp(0, 64),
    rightMargin: automaticMargins || linkMargins
        ? null
        : rightMargin ?? this.rightMargin,
    bottomMargin: automaticMargins || linkMargins
        ? null
        : bottomMargin ?? this.bottomMargin,
    pageTapZones: pageTapZones ?? this.pageTapZones,
    stripTapZones: stripTapZones ?? this.stripTapZones,
    invertPageTaps: invertPageTaps ?? this.invertPageTaps,
    invertStripTaps: invertStripTaps ?? this.invertStripTaps,
    tapZones: tapZones ?? this.tapZones,
    invertTaps: invertTaps ?? this.invertTaps,
    volumeKeys: volumeKeys ?? this.volumeKeys,
    invertVolume: invertVolume ?? this.invertVolume,
    skipReadChapters: skipReadChapters ?? this.skipReadChapters,
    offlineChapterSteps: offlineChapterSteps ?? this.offlineChapterSteps,
    skipRepeatedTitles: skipRepeatedTitles ?? this.skipRepeatedTitles,
    customBrightness: customBrightness ?? this.customBrightness,
    brightness: (brightness ?? this.brightness).clamp(
      minBrightness,
      maxBrightness,
    ),
    imagePageFit: imagePageFit ?? this.imagePageFit,
    stripPageGap: stripPageGap ?? this.stripPageGap,
    imageBackgroundRgb: imageBackgroundRgb ?? this.imageBackgroundRgb,
    showImagePageNumber: showImagePageNumber ?? this.showImagePageNumber,
    imageGrayscale: imageGrayscale ?? this.imageGrayscale,
    imageInverted: imageInverted ?? this.imageInverted,
    imageTintRgb: (imageTintRgb ?? this.imageTintRgb).clamp(0, 0xffffff),
    imageTintStrength: (imageTintStrength ?? this.imageTintStrength).clamp(
      0,
      80,
    ),
    imageTintBlend: imageTintBlend ?? this.imageTintBlend,
    trimPageBorders: trimPageBorders ?? this.trimPageBorders,
    trimStripBorders: trimStripBorders ?? this.trimStripBorders,
    imageQuarterTurn: (imageQuarterTurn ?? this.imageQuarterTurn).clamp(-1, 1),
    stripQuarterTurn: (stripQuarterTurn ?? this.stripQuarterTurn).clamp(-1, 1),
    splitWidePage: splitWidePage ?? this.splitWidePage,
    splitWideReversed: splitWideReversed ?? this.splitWideReversed,
    splitWideStrip: splitWideStrip ?? this.splitWideStrip,
    splitWideStripReversed:
        splitWideStripReversed ?? this.splitWideStripReversed,
    stripDoubleTapZoom: stripDoubleTapZoom ?? this.stripDoubleTapZoom,
    doubleTapZoomMs: (doubleTapZoomMs ?? this.doubleTapZoomMs).clamp(0, 500),
    stripSidePadding: (stripSidePadding ?? this.stripSidePadding).clamp(0, 25),
    textShadow: textShadow ?? this.textShadow,
    transitions: transitions ?? this.transitions,
    showScrollbar: showScrollbar ?? this.showScrollbar,
    selectable: selectable ?? this.selectable,
    paragraphTranslation: paragraphTranslation ?? this.paragraphTranslation,
    immersiveMode: immersiveMode ?? this.immersiveMode,
    paragraphIndent: resetType
        ? 8
        : paragraphIndent?.clamp(0, 100) ?? this.paragraphIndent,
    bionic: bionic ?? this.bionic,
    showReadingTime: showReadingTime ?? this.showReadingTime,
    readingBreakReminderEnabled:
        readingBreakReminderEnabled ?? this.readingBreakReminderEnabled,
    readingBreakInterval: readingBreakInterval ?? this.readingBreakInterval,
    // Choosing a fixed interval explicitly leaves the optional timer.
    readingBreakPluginKey: readingBreakInterval == null
        ? readingBreakPluginKey ?? this.readingBreakPluginKey
        : null,
    reducedMotion: reducedMotion ?? this.reducedMotion,
    dragMode: dragMode ?? this.dragMode,
    scrollbarSide: scrollbarSide ?? this.scrollbarSide,
    scrollSpeed: (scrollSpeed ?? this.scrollSpeed).clamp(1, maxScrollOffset),
    autoScrollIntervalMs: (autoScrollIntervalMs ?? this.autoScrollIntervalMs)
        .clamp(8, 40),
  );

  /// IReader advances one speed unit per interval (default 16 ms) in physical pixels.
  Duration scrollDuration(double distance, double devicePixelRatio) => Duration(
    microseconds:
        (distance *
                devicePixelRatio *
                autoScrollIntervalMs.clamp(8, 40) *
                1000 /
                scrollSpeed.clamp(1, maxScrollOffset))
            .ceil(),
  );

  static ReadingAction _tapAt(double position, bool invert) {
    if (!position.isFinite ||
        position < 0 ||
        position > 1 ||
        (position >= .3 && position <= .7)) {
      return ReadingAction.controls;
    }
    return (position > .7) != invert
        ? ReadingAction.forward
        : ReadingAction.backward;
  }

  ReadingAction tap(double x) => mode == ReadingMode.paged && tapZones
      ? _tapAt(x, invertTaps)
      : ReadingAction.controls;

  ReadingAction imageTap({
    required double x,
    required double y,
    required bool strip,
    required bool rtl,
  }) {
    final zones = strip ? stripTapZones : pageTapZones;
    final invert = strip ? invertStripTaps : invertPageTaps;
    final across = rtl ? 1 - x : x;
    return switch (zones) {
      ImageTapZones.inherit =>
        !strip && tapZones
            ? _tapAt(across, invertTaps)
            : ReadingAction.controls,
      ImageTapZones.horizontal => _tapAt(across, invert),
      ImageTapZones.vertical => _tapAt(y, invert),
      ImageTapZones.disabled => ReadingAction.controls,
    };
  }

  ReadingAction? volume({required bool up}) {
    if (!volumeKeys) return null;
    return up == invertVolume ? ReadingAction.forward : ReadingAction.backward;
  }

  String encode() => jsonEncode({
    'weight': weight,
    'letterSpacing': letterSpacing,
    'readingSpeedWpm': readingSpeedWpm,
    'scrollbarWidth': scrollbarWidth,
    'scrollbarPadding': scrollbarPadding,
    'paragraphGap': paragraphGap,
    'paper': paper,
    'ink': ink,
    'mode': mode.name,
    'alignment': alignment.name,
    'margin': margin,
    'verticalMargin': verticalMargin,
    if (contentTop != 0) 'contentTop': contentTop,
    if (contentBottom != 0) 'contentBottom': contentBottom,
    if (rightMargin != null) 'rightMargin': rightMargin,
    if (bottomMargin != null) 'bottomMargin': bottomMargin,
    if (pageTapZones != ImageTapZones.inherit)
      'pageTapZones': pageTapZones.name,
    if (stripTapZones != ImageTapZones.inherit)
      'stripTapZones': stripTapZones.name,
    if (invertPageTaps) 'invertPageTaps': true,
    if (invertStripTaps) 'invertStripTaps': true,
    'tapZones': tapZones,
    'invertTaps': invertTaps,
    'volumeKeys': volumeKeys,
    'invertVolume': invertVolume,
    if (skipReadChapters) 'skipReadChapters': true,
    if (offlineChapterSteps) 'offlineChapterSteps': true,
    if (skipRepeatedTitles) 'skipRepeatedTitles': true,
    'customBrightness': customBrightness,
    'brightness': brightness,
    if (imagePageFit != 'contain') 'imagePageFit': imagePageFit,
    if (stripPageGap != 0) 'stripPageGap': stripPageGap,
    if (imageBackgroundRgb >= 0) 'imageBackgroundRgb': imageBackgroundRgb,
    if (showImagePageNumber) 'showImagePageNumber': true,
    if (imageGrayscale) 'imageGrayscale': true,
    if (imageInverted) 'imageInverted': true,
    if (imageTintRgb != 0xffe0aa) 'imageTintRgb': imageTintRgb,
    if (imageTintStrength != 0) 'imageTintStrength': imageTintStrength,
    if (imageTintBlend != ImageTintBlend.normal)
      'imageTintBlend': imageTintBlend.name,
    if (trimPageBorders) 'trimPageBorders': true,
    if (trimStripBorders) 'trimStripBorders': true,
    if (imageQuarterTurn != 0) 'imageQuarterTurn': imageQuarterTurn,
    if (stripQuarterTurn != 0) 'stripQuarterTurn': stripQuarterTurn,
    if (splitWidePage) 'splitWidePage': true,
    if (splitWideReversed) 'splitWideReversed': true,
    if (splitWideStrip) 'splitWideStrip': true,
    if (splitWideStripReversed) 'splitWideStripReversed': true,
    if (!stripDoubleTapZoom) 'stripDoubleTapZoom': false,
    if (doubleTapZoomMs != 170) 'doubleTapZoomMs': doubleTapZoomMs,
    if (stripSidePadding != 0) 'stripSidePadding': stripSidePadding,
    'textShadow': textShadow,
    'transitions': transitions,
    'showScrollbar': showScrollbar,
    'selectable': selectable,
    if (paragraphTranslation) 'paragraphTranslation': true,
    if (immersiveMode) 'immersiveMode': true,
    if (paragraphIndent != 8) 'paragraphIndent': paragraphIndent,
    'bionic': bionic,
    'showReadingTime': showReadingTime,
    if (readingBreakReminderEnabled) 'readingBreakReminderEnabled': true,
    if (readingBreakInterval != defaultBreakInterval)
      'readingBreakInterval': readingBreakInterval,
    if (readingBreakPluginKey != null)
      'readingBreakPluginKey': readingBreakPluginKey,
    'reducedMotion': reducedMotion,
    'dragMode': dragMode.name,
    if (scrollbarSide != ReaderScrollbarSide.automatic)
      'scrollbarSide': scrollbarSide.name,
    'scrollSpeed': scrollSpeed,
    'autoScrollIntervalMs': autoScrollIntervalMs,
  });

  factory ReaderOptions.restore(Object? value) {
    if (value is! String || value.length > 2048) return const ReaderOptions();
    try {
      final data = jsonDecode(value) as Map<String, Object?>;
      int? margin(String key) {
        final size = data[key] as int?;
        if (size != null && (size < 0 || size > 64)) {
          throw const FormatException();
        }
        return size;
      }

      int? bounded(String key, int min, int max) {
        final value = data[key];
        return value is int && value >= min && value <= max ? value : null;
      }

      ImageTapZones zones(String key) => ImageTapZones.values.firstWhere(
        (choice) => choice.name == data[key],
        orElse: () => ImageTapZones.inherit,
      );

      final speed = data['scrollSpeed'];
      final brightness = bounded('brightness', minBrightness, maxBrightness);
      final fit = data['imagePageFit'];
      return ReaderOptions(
        customBrightness:
            brightness != null && data['customBrightness'] == true,
        brightness: brightness ?? maxBrightness,
        imagePageFit: fit is String ? fit : 'contain',
        stripPageGap: bounded('stripPageGap', 0, 32) ?? 0,
        imageBackgroundRgb: bounded('imageBackgroundRgb', 0, 0xffffff) ?? -1,
        showImagePageNumber: data['showImagePageNumber'] == true,
        imageGrayscale: data['imageGrayscale'] == true,
        imageInverted: data['imageInverted'] == true,
        imageTintRgb: bounded('imageTintRgb', 0, 0xffffff) ?? 0xffe0aa,
        imageTintStrength: bounded('imageTintStrength', 0, 80) ?? 0,
        imageTintBlend: ImageTintBlend.values.firstWhere(
          (mode) => mode.name == data['imageTintBlend'],
          orElse: () => ImageTintBlend.normal,
        ),
        trimPageBorders: data['trimPageBorders'] == true,
        trimStripBorders: data['trimStripBorders'] == true,
        imageQuarterTurn: bounded('imageQuarterTurn', -1, 1) ?? 0,
        stripQuarterTurn: bounded('stripQuarterTurn', -1, 1) ?? 0,
        splitWidePage: data['splitWidePage'] == true,
        splitWideReversed: data['splitWideReversed'] == true,
        splitWideStrip: data['splitWideStrip'] == true,
        splitWideStripReversed: data['splitWideStripReversed'] == true,
        stripDoubleTapZoom: data['stripDoubleTapZoom'] != false,
        doubleTapZoomMs: bounded('doubleTapZoomMs', 0, 500) ?? 170,
        stripSidePadding: bounded('stripSidePadding', 0, 25) ?? 0,
        textShadow: data['textShadow'] == true,
        weight: bounded('weight', 1, 900) ?? 400,
        letterSpacing: bounded('letterSpacing', -2, 8) ?? 0,
        readingSpeedWpm: bounded('readingSpeedWpm', 100, 600) ?? 225,
        scrollbarWidth: bounded('scrollbarWidth', 2, 12) ?? 2,
        scrollbarPadding: bounded('scrollbarPadding', 0, 16) ?? 4,
        paragraphGap: bounded('paragraphGap', 0, 24),
        ink: bounded('ink', 0xff000000, 0xffffffff),
        paper: bounded('paper', 0xff000000, 0xffffffff),
        scrollSpeed: speed is int && speed >= 1 && speed <= maxScrollOffset
            ? speed
            : 1,
        autoScrollIntervalMs: bounded('autoScrollIntervalMs', 8, 40) ?? 16,
        mode: ReadingMode.values.byName(data['mode'] as String),
        alignment: ProseAlignment.values.byName(data['alignment'] as String),
        margin: margin('margin'),
        verticalMargin: margin('verticalMargin'),
        contentTop: bounded('contentTop', 0, 64) ?? 0,
        contentBottom: bounded('contentBottom', 0, 64) ?? 0,
        rightMargin: bounded('rightMargin', 0, 64),
        bottomMargin: bounded('bottomMargin', 0, 64),
        pageTapZones: zones('pageTapZones'),
        stripTapZones: zones('stripTapZones'),
        invertPageTaps: data['invertPageTaps'] == true,
        invertStripTaps: data['invertStripTaps'] == true,
        tapZones: data['tapZones'] as bool,
        invertTaps: data['invertTaps'] as bool,
        volumeKeys: data['volumeKeys'] as bool,
        invertVolume: data['invertVolume'] as bool,
        skipReadChapters: data['skipReadChapters'] == true,
        offlineChapterSteps: data['offlineChapterSteps'] == true,
        skipRepeatedTitles: data['skipRepeatedTitles'] == true,
        transitions: data['transitions'] as bool,
        showScrollbar: data['showScrollbar'] != false,
        selectable: data['selectable'] == true,
        paragraphTranslation: data['paragraphTranslation'] == true,
        immersiveMode: data['immersiveMode'] == true,
        paragraphIndent: bounded('paragraphIndent', 0, 100) ?? 8,
        bionic: data['bionic'] == true,
        showReadingTime: data['showReadingTime'] == true,
        readingBreakReminderEnabled:
            data['readingBreakReminderEnabled'] == true,
        readingBreakInterval: _breakInterval(data['readingBreakInterval']),
        readingBreakPluginKey: _timerKey(data['readingBreakPluginKey']),
        reducedMotion: data['reducedMotion'] == true,
        scrollbarSide: ReaderScrollbarSide.values.firstWhere(
          (side) => side.name == data['scrollbarSide'],
          orElse: () => ReaderScrollbarSide.automatic,
        ),
        dragMode: DragMode.values.firstWhere(
          (mode) => mode.name == data['dragMode'],
          orElse: () => DragMode.full,
        ),
      );
    } catch (_) {
      return const ReaderOptions();
    }
  }
}

final _cjkChar = RegExp(
  r'[\u3040-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uac00-\ud7af]',
);
final _wordToken = RegExp(
  r'[^\s\u3040-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uac00-\ud7af]+',
);

/// Estimates reading duration in minutes from whitespace-delimited words and
/// CJK characters at [wpm]. Returns `0` for blank text and at least `1` otherwise.
int estimateReadingMinutes(String text, {int wpm = 225}) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return 0;
  final rate = wpm.clamp(100, 600);
  final cjk = _cjkChar.allMatches(trimmed).length;
  final words = _wordToken.allMatches(trimmed).length;
  final total = words + cjk;
  if (total == 0) return 0;
  final minutes = (total / rate).ceil();
  return minutes < 1 ? 1 : minutes;
}
