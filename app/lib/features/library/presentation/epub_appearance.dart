part of 'epub_transfer_sheet.dart';

class _EpubSample extends StatelessWidget {
  const _EpubSample(this.style);

  final EpubTypography style;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final size = style.fontSize.toDouble();
    final body = (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
      color: theme.colorScheme.onSurface,
      fontFamily: switch (style.family) {
        'serif' => serifReaderFamily,
        'sans-serif' => sansReaderFamily,
        _ => 'monospace',
      },
      fontSize: size,
    );
    final em = MediaQuery.textScalerOf(context).scale(size);
    return Semantics(
      container: true,
      label: s.fontPreview,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerLow,
          borderRadius: Space.control,
        ),
        child: Padding(
          padding: const EdgeInsets.all(Space.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child: Text(
                  s.bookFlowEpubSampleTitle,
                  style: body.copyWith(
                    fontSize: size * style.headingPercent / 100,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(height: Space.sm),
              Text(s.bookFlowEpubSampleFirst, style: body),
              SizedBox(height: em * style.paragraphSpacing / 100),
              Text(s.bookFlowEpubSampleSecond, style: body),
            ],
          ),
        ),
      ),
    );
  }
}
