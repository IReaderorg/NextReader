import 'dart:convert';

enum ReadingMode { continuous, paged, infinite }

enum ProseAlignment { left, center, right, justify }

enum DragMode { full, thumb, disabled }

enum ReadingAction { forward, backward, controls }

final class ReaderOptions {
  const ReaderOptions({
    this.mode = ReadingMode.continuous,
    this.alignment = ProseAlignment.left,
    this.margin,
    this.verticalMargin,
    this.tapZones = true,
    this.invertTaps = false,
    this.volumeKeys = false,
    this.invertVolume = false,
    this.customBrightness = false,
    this.brightness = maxBrightness,
    this.textShadow = false,
    this.transitions = true,
    this.showScrollbar = true,
    this.selectable = false,
    this.bionic = false,
    this.showReadingTime = false,
    this.reducedMotion = false,
    this.dragMode = DragMode.full,
    this.scrollSpeed = 1,
    this.weight = 400,
    this.paragraphGap,
    this.ink,
    this.paper,
  });

  final bool showScrollbar, selectable, bionic, showReadingTime, reducedMotion;
  final bool textShadow;
  final DragMode dragMode;
  bool get animate => transitions && !reducedMotion;
  final int scrollSpeed, weight;
  final int? paragraphGap, ink, paper;
  double spacing(double size) =>
      paragraphGap?.toDouble() ?? (size / 2).floorToDouble().clamp(4, 24);
  final ReadingMode mode;
  final ProseAlignment alignment;
  final int? margin, verticalMargin;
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
    bool automaticMargins = false,
    bool? tapZones,
    bool? invertTaps,
    bool? volumeKeys,
    bool? invertVolume,
    bool? customBrightness,
    int? brightness,
    bool? textShadow,
    bool? transitions,
    bool? showScrollbar,
    bool? selectable,
    bool? bionic,
    bool? showReadingTime,
    bool? reducedMotion,
    DragMode? dragMode,
    int? scrollSpeed,
    int? weight,
    int? paragraphGap,
    int? ink,
    int? paper,
    bool resetType = false,
    bool resetInk = false,
    bool resetPaper = false,
  }) => ReaderOptions(
    weight: resetType ? 400 : (weight ?? this.weight).clamp(1, 900),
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
    tapZones: tapZones ?? this.tapZones,
    invertTaps: invertTaps ?? this.invertTaps,
    volumeKeys: volumeKeys ?? this.volumeKeys,
    invertVolume: invertVolume ?? this.invertVolume,
    customBrightness: customBrightness ?? this.customBrightness,
    brightness: (brightness ?? this.brightness).clamp(
      minBrightness,
      maxBrightness,
    ),
    textShadow: textShadow ?? this.textShadow,
    transitions: transitions ?? this.transitions,
    showScrollbar: showScrollbar ?? this.showScrollbar,
    selectable: selectable ?? this.selectable,
    bionic: bionic ?? this.bionic,
    showReadingTime: showReadingTime ?? this.showReadingTime,
    reducedMotion: reducedMotion ?? this.reducedMotion,
    dragMode: dragMode ?? this.dragMode,
    scrollSpeed: (scrollSpeed ?? this.scrollSpeed).clamp(1, 8),
  );

  /// IReader advances one speed unit per 16 ms in physical pixels.
  Duration scrollDuration(double distance, double devicePixelRatio) => Duration(
    microseconds:
        (distance * devicePixelRatio * 16000 / scrollSpeed.clamp(1, 8)).ceil(),
  );

  ReadingAction tap(double x) {
    if (mode != ReadingMode.paged || !tapZones || (x >= .3 && x <= .7)) {
      return ReadingAction.controls;
    }
    return (x > .7) != invertTaps
        ? ReadingAction.forward
        : ReadingAction.backward;
  }

  ReadingAction? volume({required bool up}) {
    if (!volumeKeys) return null;
    return up == invertVolume ? ReadingAction.forward : ReadingAction.backward;
  }

  String encode() => jsonEncode({
    'weight': weight,
    'paragraphGap': paragraphGap,
    'paper': paper,
    'ink': ink,
    'mode': mode.name,
    'alignment': alignment.name,
    'margin': margin,
    'verticalMargin': verticalMargin,
    'tapZones': tapZones,
    'invertTaps': invertTaps,
    'volumeKeys': volumeKeys,
    'invertVolume': invertVolume,
    'customBrightness': customBrightness,
    'brightness': brightness,
    'textShadow': textShadow,
    'transitions': transitions,
    'showScrollbar': showScrollbar,
    'selectable': selectable,
    'bionic': bionic,
    'showReadingTime': showReadingTime,
    'reducedMotion': reducedMotion,
    'dragMode': dragMode.name,
    'scrollSpeed': scrollSpeed,
  });

  factory ReaderOptions.restore(Object? value) {
    if (value is! String || value.length > 1024) return const ReaderOptions();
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

      final speed = data['scrollSpeed'];
      final brightness = bounded('brightness', minBrightness, maxBrightness);
      return ReaderOptions(
        customBrightness:
            brightness != null && data['customBrightness'] == true,
        brightness: brightness ?? maxBrightness,
        textShadow: data['textShadow'] == true,
        weight: bounded('weight', 1, 900) ?? 400,
        paragraphGap: bounded('paragraphGap', 0, 24),
        ink: bounded('ink', 0xff000000, 0xffffffff),
        paper: bounded('paper', 0xff000000, 0xffffffff),
        scrollSpeed: speed is int && speed >= 1 && speed <= 8 ? speed : 1,
        mode: ReadingMode.values.byName(data['mode'] as String),
        alignment: ProseAlignment.values.byName(data['alignment'] as String),
        margin: margin('margin'),
        verticalMargin: margin('verticalMargin'),
        tapZones: data['tapZones'] as bool,
        invertTaps: data['invertTaps'] as bool,
        volumeKeys: data['volumeKeys'] as bool,
        invertVolume: data['invertVolume'] as bool,
        transitions: data['transitions'] as bool,
        showScrollbar: data['showScrollbar'] != false,
        selectable: data['selectable'] == true,
        bionic: data['bionic'] == true,
        showReadingTime: data['showReadingTime'] == true,
        reducedMotion: data['reducedMotion'] == true,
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
