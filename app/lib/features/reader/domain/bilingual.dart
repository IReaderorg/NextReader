/// Pure-domain reading presets and bilingual paragraph interleaving.
enum ReaderPresetId { standard, comfortable, compact, eInk, nightFocus }

final class ReaderPreset {
  const ReaderPreset({
    required this.id,
    required this.name,
    required this.description,
    required this.fontSize,
    required this.lineHeight,
    required this.margin,
    required this.serif,
    this.eInk = false,
    this.oled = false,
  });

  final ReaderPresetId id;
  final String name;
  final String description;
  final double fontSize;
  final double lineHeight;
  final int margin;
  final bool serif;
  final bool eInk;
  final bool oled;

  static const List<ReaderPreset> all = [
    ReaderPreset(
      id: ReaderPresetId.standard,
      name: 'Default',
      description: 'Balanced settings for everyday reading',
      fontSize: 20,
      lineHeight: 1.55,
      margin: 20,
      serif: true,
    ),
    ReaderPreset(
      id: ReaderPresetId.comfortable,
      name: 'Comfortable',
      description: 'Larger text with more spacing for relaxed reading',
      fontSize: 23,
      lineHeight: 1.75,
      margin: 24,
      serif: true,
    ),
    ReaderPreset(
      id: ReaderPresetId.compact,
      name: 'Compact',
      description: 'Tighter layout showing more text per screen',
      fontSize: 17,
      lineHeight: 1.35,
      margin: 14,
      serif: false,
    ),
    ReaderPreset(
      id: ReaderPresetId.eInk,
      name: 'E-Ink',
      description: 'High-contrast monochrome paper with zero animations',
      fontSize: 21,
      lineHeight: 1.65,
      margin: 22,
      serif: true,
      eInk: true,
    ),
    ReaderPreset(
      id: ReaderPresetId.nightFocus,
      name: 'Night Focus',
      description: 'Pure AMOLED black surface for low-light reading',
      fontSize: 20,
      lineHeight: 1.6,
      margin: 20,
      serif: true,
      oled: true,
    ),
  ];
}

/// Interleaves original and translated paragraphs so readers can compare both
/// texts paragraph-by-paragraph in Bilingual Mode.
String interleaveBilingualText(String original, String translated) {
  final origParts = original
      .split(RegExp(r'\r?\n\s*\r?\n'))
      .map((p) => p.trim())
      .where((p) => p.isNotEmpty)
      .toList();
  final transParts = translated
      .split(RegExp(r'\r?\n\s*\r?\n'))
      .map((p) => p.trim())
      .where((p) => p.isNotEmpty)
      .toList();
  if (origParts.isEmpty) return translated;
  if (transParts.isEmpty) return original;
  final count = origParts.length > transParts.length
      ? origParts.length
      : transParts.length;
  final out = <String>[];
  for (var i = 0; i < count; i++) {
    if (i < origParts.length) out.add(origParts[i]);
    if (i < transParts.length) out.add(transParts[i]);
  }
  return out.join('\n\n');
}
