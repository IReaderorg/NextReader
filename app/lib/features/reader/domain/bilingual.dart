/// Reading presets.
enum ReaderPresetId {
  standard,
  comfortable,
  compact,
  novel,
  manga,
  minimal,
  eInk,
  nightFocus,
}

/// Display layout when bilingual reading mode is enabled.
enum BilingualLayout { interleaved, sideBySide }

/// The engine supplies compact UTF-16 ranges. Materialize text for the rows
/// that a viewport needs, without keeping two more copies of the chapter.
final class BilingualRows {
  const BilingualRows(this.original, this.translated, this._bounds);
  final String original, translated;
  final List<int> _bounds;
  int get length => _bounds.length ~/ 4;

  ({String original, String translated}) operator [](int row) {
    final i = row * 4;
    return (
      original: original.substring(_bounds[i], _bounds[i + 1]),
      translated: translated.substring(_bounds[i + 2], _bounds[i + 3]),
    );
  }
}

/// IReader keeps typography presets separate from the page and its colors.
/// The two NextReader display presets retain their independent behavior.
final class ReaderPreset {
  const ReaderPreset({
    required this.id,
    required this.fontSize,
    required this.lineHeight,
    required this.margin,
    required this.serif,
    this.fontName,
    this.paragraphGap,
    this.indent,
    this.weight,
    this.letterSpacing,
    this.eInk = false,
    this.oled = false,
  });

  final ReaderPresetId id;
  final double fontSize;
  final double lineHeight;
  final int margin;
  final bool serif;
  final String? fontName;
  final int? paragraphGap, indent, weight, letterSpacing;
  final bool eInk;
  final bool oled;

  static const minSize = 8.0, maxSize = 180.0;
  static const minLine = 20.0, maxLine = 100.0;
  static double boundedSize(double value) =>
      value.isFinite ? value.clamp(minSize, maxSize).toDouble() : 18;
  static double boundedLine(double value, double size) =>
      (value.isFinite ? value : 28.0)
          .clamp(
            size > minLine ? size : minLine,
            size > maxLine ? size : maxLine,
          )
          .toDouble();

  static final all = _presets(false);
  static final tablet = _presets(true);

  static List<ReaderPreset> _presets(bool tablet) {
    ReaderPreset type(
      ReaderPresetId id,
      String family,
      bool serif,
      int phoneSize,
      int tabletSize,
      int height,
      int gap,
      int indent, {
      int weight = 400,
      int tracking = 0,
    }) {
      final size = tablet ? tabletSize : phoneSize;
      return ReaderPreset(
        id: id,
        fontName: family,
        fontSize: size.toDouble(),
        lineHeight: height / size,
        margin: size,
        serif: serif,
        paragraphGap: gap,
        indent: indent,
        weight: weight,
        // Existing reader files represent letter spacing in quarter pixels.
        letterSpacing: tracking * 4,
      );
    }

    return List.unmodifiable([
      type(
        ReaderPresetId.standard,
        'Lora',
        true,
        18,
        20,
        tablet ? 30 : 28,
        4,
        8,
      ),
      type(
        ReaderPresetId.comfortable,
        'Open Sans',
        false,
        22,
        24,
        30,
        4,
        12,
        tracking: 1,
      ),
      type(ReaderPresetId.compact, 'Roboto', false, 14, 16, 20, 1, 4),
      type(ReaderPresetId.novel, 'Merriweather', true, 20, 22, 28, 3, 16),
      type(
        ReaderPresetId.manga,
        'Noto Sans',
        false,
        16,
        18,
        22,
        1,
        0,
        weight: 500,
      ),
      type(
        ReaderPresetId.minimal,
        'Lato',
        false,
        18,
        20,
        24,
        2,
        0,
        weight: 300,
        tracking: 1,
      ),
      const ReaderPreset(
        id: ReaderPresetId.eInk,
        fontSize: 21,
        lineHeight: 1.65,
        margin: 22,
        serif: true,
        eInk: true,
      ),
      const ReaderPreset(
        id: ReaderPresetId.nightFocus,
        fontSize: 20,
        lineHeight: 1.6,
        margin: 20,
        serif: true,
        oled: true,
      ),
    ]);
  }
}
