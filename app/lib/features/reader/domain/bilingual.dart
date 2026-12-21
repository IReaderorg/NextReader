/// Reading presets.
enum ReaderPresetId { standard, comfortable, compact, eInk, nightFocus }

/// Display layout when bilingual reading mode is enabled.
enum BilingualLayout { interleaved, sideBySide }

final _paragraphBreak = RegExp(r'\r?\n+');

/// Pairs non-empty paragraphs from [original] and [translated] by index.
/// When one text has fewer paragraphs, the missing side uses an empty string.
List<({String original, String translated})> pairBilingualParagraphs(
  String original,
  String translated,
) {
  final left = original
      .split(_paragraphBreak)
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
  final right = translated
      .split(_paragraphBreak)
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
  final count = left.length > right.length ? left.length : right.length;
  return [
    for (var i = 0; i < count; i++)
      (
        original: i < left.length ? left[i] : '',
        translated: i < right.length ? right[i] : '',
      ),
  ];
}

final class ReaderPreset {
  const ReaderPreset({
    required this.id,
    required this.fontSize,
    required this.lineHeight,
    required this.margin,
    required this.serif,
    this.eInk = false,
    this.oled = false,
  });

  final ReaderPresetId id;
  final double fontSize;
  final double lineHeight;
  final int margin;
  final bool serif;
  final bool eInk;
  final bool oled;

  static const List<ReaderPreset> all = [
    ReaderPreset(
      id: ReaderPresetId.standard,
      fontSize: 20,
      lineHeight: 1.55,
      margin: 20,
      serif: true,
    ),
    ReaderPreset(
      id: ReaderPresetId.comfortable,
      fontSize: 23,
      lineHeight: 1.75,
      margin: 24,
      serif: true,
    ),
    ReaderPreset(
      id: ReaderPresetId.compact,
      fontSize: 17,
      lineHeight: 1.35,
      margin: 14,
      serif: false,
    ),
    ReaderPreset(
      id: ReaderPresetId.eInk,
      fontSize: 21,
      lineHeight: 1.65,
      margin: 22,
      serif: true,
      eInk: true,
    ),
    ReaderPreset(
      id: ReaderPresetId.nightFocus,
      fontSize: 20,
      lineHeight: 1.6,
      margin: 20,
      serif: true,
      oled: true,
    ),
  ];
}
