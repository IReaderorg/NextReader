import 'dart:convert';

enum ReadingMode { continuous, paged }

enum ProseAlignment { left, center, right, justify }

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
    this.transitions = true,
    this.scrollSpeed = 1,
  });

  final int scrollSpeed;
  final ReadingMode mode;
  final ProseAlignment alignment;
  final int? margin, verticalMargin;
  final bool tapZones, invertTaps, volumeKeys, invertVolume, transitions;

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
    bool? transitions,
    int? scrollSpeed,
  }) => ReaderOptions(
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
    transitions: transitions ?? this.transitions,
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
    'mode': mode.name,
    'alignment': alignment.name,
    'margin': margin,
    'verticalMargin': verticalMargin,
    'tapZones': tapZones,
    'invertTaps': invertTaps,
    'volumeKeys': volumeKeys,
    'invertVolume': invertVolume,
    'transitions': transitions,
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

      final speed = data['scrollSpeed'];
      return ReaderOptions(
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
      );
    } catch (_) {
      return const ReaderOptions();
    }
  }
}
