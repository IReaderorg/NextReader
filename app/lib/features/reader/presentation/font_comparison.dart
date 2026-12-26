part of 'font_browser.dart';

class _FontComparison extends StatefulWidget {
  const _FontComparison({
    super.key,
    required this.face,
    required this.fonts,
    required this.family,
  });

  final ReaderFont face;
  final ReaderFonts fonts;
  final String family;

  @override
  State<_FontComparison> createState() => _FontComparisonState();
}

class _FontComparisonState extends State<_FontComparison>
    with WidgetsBindingObserver {
  static const _limit = 256;
  // TextField.maxLength counts graphemes. Reject a long edit as a whole,
  // without slicing a surrogate pair or changing an IME's selection.
  static final _lengthLimit = TextInputFormatter.withFunction(
    (before, after) => after.text.length <= _limit ? after : before,
  );
  String? _draft;
  double? _size;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  void _reset() {
    if (_draft == null) return;
    setState(() {
      _draft = null;
      _size = null;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _reset();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final reading = ReadingScope.maybeOf(context);
    final active = widget.fonts.active;
    final face = widget.face;
    final family = widget.family;
    final builtin = reading?.serif == true
        ? serifReaderFamily
        : sansReaderFamily;
    final draft = _draft;
    final sample = draft == null || draft.trim().isEmpty
        ? s.readerFontExample
        : draft;
    final direction = context.labelDirection(sample);
    final size = _size ?? ReaderPreset.boundedSize(reading?.size ?? 18.0);
    final large = MediaQuery.textScalerOf(context).scale(size) > 48;
    final style = TextStyle(
      color: theme.colorScheme.onSurface,
      fontFamilyFallback: ReaderDesign.proseFallback,
      fontSize: size,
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
            textDirection: direction,
            maxLines: large ? 3 : 8,
            overflow: TextOverflow.ellipsis,
            style: style.copyWith(fontFamily: font),
          ),
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (draft == null)
          TextButton.icon(
            onPressed: () => setState(() => _draft = ''),
            icon: const Icon(Icons.edit_outlined),
            label: Text(s.readingFlowCustomizeFontSample),
          )
        else ...[
          TextField(
            key: const Key('reader-font-sample'),
            textDirection: direction,
            maxLines: 3,
            minLines: 1,
            textInputAction: TextInputAction.done,
            autofillHints: null,
            enableIMEPersonalizedLearning: false,
            enableInteractiveSelection: false,
            autocorrect: false,
            enableSuggestions: false,
            inputFormatters: [_lengthLimit],
            decoration: InputDecoration(
              labelText: s.cleanupSample,
              hintText: s.readerFontExample,
              counterText: s.chapterRatio(draft.length, _limit),
            ),
            onChanged: (value) {
              if (_draft != null) setState(() => _draft = value);
            },
          ),
          Text(
            s.readingFlowFontSampleHint,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: Space.sm),
          Row(
            children: [
              Expanded(
                child: ReaderOptionSlider(
                  sliderKey: const Key('reader-font-sample-size'),
                  label: s.readingFlowFontSampleSize,
                  value: size,
                  min: ReaderPreset.minSize,
                  max: ReaderPreset.maxSize,
                  onCommit: (value) => setState(() => _size = value),
                ),
              ),
              IconButton(
                tooltip: s.reset,
                icon: const Icon(Icons.restore_rounded),
                onPressed: _reset,
              ),
            ],
          ),
        ],
        const SizedBox(height: Space.sm),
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
