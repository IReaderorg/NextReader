import 'package:material_ui/material_ui.dart';

/// Paint a stationary tint without reading or blurring the content behind it.
class FloatingSurface extends StatelessWidget {
  const FloatingSurface({
    super.key,
    required this.child,
    this.overText = false,
    this.shape = const StadiumBorder(),
  });

  final Widget child;
  final bool overText;
  final OutlinedBorder shape;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final solid =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.highContrastOf(context);
    final base = overText ? colors.surfaceContainerLow : colors.surface;
    // Keep the Material hit target across the full shape, including padding.
    return Material(
      color: solid ? base : Colors.transparent,
      shape: shape.copyWith(
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: .42)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Ink(
        decoration: solid ? null : BoxDecoration(gradient: _tint(colors)),
        child: child,
      ),
    );
  }

  LinearGradient _tint(ColorScheme colors) {
    // Keep moving titles out of the labels and protect small accents over prose.
    final opacity = overText ? .99 : .97;
    final base = overText
        ? colors.surfaceContainerLow
        : colors.surfaceContainerHigh;
    final tint = Color.lerp(
      colors.surface,
      colors.primary,
      colors.brightness == Brightness.dark ? .18 : .08,
    )!.withValues(alpha: opacity);
    final surface = base.withValues(alpha: opacity);
    return LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [tint, surface, tint, surface],
      stops: const [0, .42, .78, 1],
    );
  }
}
