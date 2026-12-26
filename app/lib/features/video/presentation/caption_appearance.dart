import 'package:material_ui/material_ui.dart';

/// Shared by the sheet preview and the bundled player's fixed cue rules.
/// The default leaves font sizing to the WebVTT renderer.
enum CaptionSize {
  standard(5, 1, 2),
  compact(4, .875, 1.5),
  large(6, 1.25, 2.5),
  extraLarge(7.5, 1.5, 3);

  const CaptionSize(this.viewport, this.minimum, this.maximum);
  final double viewport, minimum, maximum;

  double preview(double shortSide, double rem) => (shortSide * viewport / 100)
      .clamp(minimum * rem, maximum * rem)
      .toDouble();
}

enum CaptionContrast {
  standard(Colors.white, Color(0xc2000000)),
  solid(Colors.white, Colors.black),
  yellow(Color(0xffffeb3b), Colors.black);

  const CaptionContrast(this.foreground, this.background);
  final Color foreground, background;
}

typedef CaptionAppearance = ({CaptionSize size, CaptionContrast contrast});
const defaultCaptions = (
  size: CaptionSize.standard,
  contrast: CaptionContrast.standard,
);
