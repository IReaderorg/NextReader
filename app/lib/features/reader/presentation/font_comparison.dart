part of 'font_browser.dart';

class _FontComparison extends StatelessWidget {
  const _FontComparison({
    required this.face,
    required this.fonts,
    required this.family,
  });

  final ReaderFont face;
  final ReaderFonts fonts;
  final String family;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final reading = ReadingScope.maybeOf(context);
    final active = fonts.active;
    final builtin = reading?.serif == true ? serifReaderFamily : sansReaderFamily;
    final sample = s.readerFontExample;
    final style = TextStyle(
      color: theme.colorScheme.onSurface,
      fontFamilyFallback: ReaderDesign.proseFallback,
      fontSize: (reading?.size ?? 18.0).clamp(16.0, 24.0),
      height: 1.5,
    );

    Widget specimen(String label, String name, String font) => Semantics(
      container: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            label,
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
          Text(
            name,
            textDirection: context.labelDirection(name),
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: Space.xs),
          Text(
            sample,
            textDirection: context.labelDirection(sample),
            style: style.copyWith(fontFamily: font),
          ),
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        specimen(
          s.readingFlowActiveFont,
          active?.digest == face.digest ? family : active?.name ?? builtin,
          active?.family ?? builtin,
        ),
        if (active?.digest != face.digest) ...[
          const Divider(height: Space.lg),
          specimen(s.readingFlowFontLocal, family, face.family),
        ],
      ],
    );
  }
}
