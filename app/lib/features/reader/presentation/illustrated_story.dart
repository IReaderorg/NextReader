part of 'source_illustrated_action.dart';

/// Each leaf keeps its illustration's identity for bookmarks and the gallery.
/// Long runs of prose are lazy list rows, never one chapter-sized text layout.
class _IllustratedStory extends StatefulWidget {
  const _IllustratedStory({
    super.key,
    required this.plan,
    required this.pictures,
    required this.initialPage,
    required this.rtl,
    required this.chrome,
    required this.options,
    required this.firstChapter,
    required this.lastChapter,
    required this.onPage,
    required this.onGallery,
    required this.onAction,
    required this.onBoundary,
    required this.onChapters,
    required this.isActive,
  });

  final IllustratedPlan plan;
  final ChapterIllustrations pictures;
  final int initialPage;
  final bool rtl, chrome, firstChapter, lastChapter;
  final ReaderOptions options;
  final ValueChanged<int> onPage;
  final VoidCallback onGallery, onChapters;
  final bool Function() isActive;
  final ValueChanged<ReadingAction> onAction, onBoundary;

  @override
  State<_IllustratedStory> createState() => _IllustratedStoryState();
}

class _IllustratedStoryState extends State<_IllustratedStory> {
  late int _current = widget.initialPage;
  late final _pages = PageController(initialPage: _current, keepPage: false);
  int? _turningTo;
  final _column = ScrollController();
  final _drag = ValueNotifier<double?>(null);
  final _jump = ImagePageJump();
  final _ratios = <int, double>{};

  void _learnAspect(
    int page,
    double ratio,
    BuildContext slot,
    StateSetter redraw,
  ) {
    if (!ratio.isFinite || ratio <= 0 || _ratios.containsKey(page)) return;
    _ratios[page] = ratio;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          slot.mounted &&
          _current == page &&
          (ratio - 4 / 3).abs() > .001) {
        redraw(() {});
      }
    });
  }

  int get _last => widget.plan.pages.length - 1;
  bool get _animate =>
      widget.options.animate && !MediaQuery.disableAnimationsOf(context);

  @override
  void dispose() {
    _jump.dismiss();
    _pages.dispose();
    _column.dispose();
    _drag.dispose();
    super.dispose();
  }

  void seek(int index) {
    if (_pages.hasClients && index >= 0 && index <= _last) {
      _turningTo = null;
      _pages.jumpToPage(index);
    }
  }

  void _changed(int page) {
    if (!mounted || page == _current) return;
    setState(() => _current = page);
    widget.onPage(page);
  }

  Future<void> jumpToPage() async {
    if (!widget.isActive() || _drag.value != null || !_pages.hasClients) return;
    final plan = widget.plan;
    final result = await _jump.show(
      context,
      current: _current + 1,
      total: plan.pages.length,
    );
    if (result != null && mounted && plan == widget.plan && widget.isActive()) {
      seek(result - 1);
    }
  }

  void step(bool forward, {bool scroll = false}) {
    if (!_pages.hasClients || _drag.value != null || !widget.isActive()) return;
    const duration = Duration(milliseconds: 220);
    // A repeat should advance from the requested leaf, not restart the same
    // animation. Wait for a settled page before crossing a chapter boundary.
    final pending = _turningTo;
    if (pending != null) {
      seek(pending + (forward ? 1 : -1));
      return;
    }
    // Volume keys and Page Up/Down read a screen at a time before turning
    // the page. Horizontal arrows and the bottom bar turn a whole leaf.
    if (scroll && _column.positions.length == 1) {
      final current = _column.position;
      if (current.hasContentDimensions) {
        final delta = current.viewportDimension * (forward ? .85 : -.85);
        final offset = (current.pixels + delta).clamp(
          0.0,
          current.maxScrollExtent,
        );
        if ((offset - current.pixels).abs() >= .5) {
          if (_animate) {
            unawaited(
              current.animateTo(
                offset,
                duration: duration,
                curve: Curves.easeOutCubic,
              ),
            );
          } else {
            current.jumpTo(offset);
          }
          return;
        }
      }
    }
    final next = _current + (forward ? 1 : -1);
    if (next < 0 || next > _last) {
      widget.onBoundary(
        forward ? ReadingAction.forward : ReadingAction.backward,
      );
    } else if (_animate) {
      _turningTo = next;
      unawaited(
        _pages
            .animateToPage(next, duration: duration, curve: Curves.easeOutCubic)
            .whenComplete(() {
              if (mounted && _turningTo == next) _turningTo = null;
            }),
      );
    } else {
      seek(next);
    }
  }

  Widget _page(BuildContext context, int index) {
    final page = widget.plan.pages[index];
    final active = index == _current;
    final image = page.beforeText.length;
    final settings = ReadingScope.maybeOf(context);
    final side = settings?.sideMargin ?? Space.page;
    final top = settings?.verticalMargin ?? Space.lg;
    final right = widget.options.rightMargin?.toDouble() ?? side;
    final gap = ChapterBody.spacingOf(context);
    // Image visibility uses the nearest scrollable. A neighbouring page's
    // vertical list must not request images during a horizontal drag.
    return TickerMode(
      enabled: active,
      child: ListView.builder(
        key: PageStorageKey<int>(index),
        primary: false,
        controller: active ? _column : null,
        addAutomaticKeepAlives: false,
        padding: EdgeInsets.only(
          top: top,
          bottom: widget.options.bottomMargin?.toDouble() ?? top,
        ),
        itemCount: image + 1 + page.afterText.length,
        itemBuilder: (context, row) {
          if (row == image) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.md),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: Space.rail,
                    minHeight: Space.target,
                    maxHeight: 2048,
                  ),
                  child: StatefulBuilder(
                    builder: (slot, redraw) => AspectRatio(
                      aspectRatio: page.width > 0 && page.height > 0
                          ? page.width / page.height
                          : 1 / (_ratios[index] ?? 4 / 3),
                      child: ReaderTouchSurface.action(
                        child: Semantics(
                          button: true,
                          label: context.l10n.imageReaderImagesOnly,
                          child: InkWell(
                            onTap: active ? widget.onGallery : null,
                            child: widget.pictures.page(
                              index,
                              onAspect:
                                  active &&
                                      (page.width <= 0 || page.height <= 0) &&
                                      !_ratios.containsKey(index)
                                  ? (page, ratio) =>
                                        _learnAspect(page, ratio, slot, redraw)
                                  : null,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          }
          final text = row < image
              ? page.beforeText[row]
              : page.afterText[row - image - 1];
          return Padding(
            padding: EdgeInsets.fromLTRB(
              side,
              row == 0 || row == image + 1 ? 0 : gap,
              right,
              0,
            ),
            child: ChapterBody(text: text),
          );
        },
      ),
    );
  }

  Widget _slider(BuildContext context, double? drag, Widget? _) {
    final s = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final value = drag ?? (_last == 0 ? 0.0 : _current / _last);
    int number(double at) => (at * _last).round() + 1;
    final shown = number(value);
    final ratio = s.chapterRatio(shown, _last + 1);
    final count = Text(
      ratio,
      semanticsLabel: s.imageReaderPage(shown, _last + 1),
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
        color: _last == 0
            ? colors.onSurfaceVariant
            : colors.onSecondaryContainer,
        fontWeight: FontWeight.w600,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    if (_last == 0) return Center(child: count);
    return Row(
      children: [
        Expanded(
          child: SliderTheme(
            data: readingSliderTheme(context),
            child: Slider(
              key: const Key('reader-image-pages'),
              value: value,
              divisions: _last < 40 ? _last : null,
              label: ratio,
              semanticFormatterCallback: (v) =>
                  s.imageReaderPage(number(v), _last + 1),
              onChanged: (v) => _drag.value = v,
              onChangeEnd: (v) {
                _drag.value = null;
                if (widget.isActive()) seek(number(v) - 1);
              },
            ),
          ),
        ),
        if (MediaQuery.sizeOf(context).width >= 340)
          Tooltip(
            message: s.imageReaderJump,
            child: TextButton(
              key: const Key('reader-story-jump'),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.standard,
                minimumSize: const Size(0, Space.target),
                padding: EdgeInsets.zero,
                shape: const RoundedRectangleBorder(borderRadius: Space.pill),
              ),
              onPressed: jumpToPage,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 88),
                child: ReadingPillBadge(
                  padding: const EdgeInsets.symmetric(
                    horizontal: Space.md,
                    vertical: 6,
                  ),
                  child: count,
                ),
              ),
            ),
          )
        else
          IconButton(
            key: const Key('reader-story-jump'),
            tooltip: s.imageReaderJump,
            onPressed: jumpToPage,
            icon: const Icon(Icons.pin_outlined),
          ),
      ],
    );
  }

  Widget _controls(BuildContext context) {
    final s = context.l10n;
    final first = _current == 0;
    final last = _current == _last;
    final compact = MediaQuery.sizeOf(context).width < 360;
    final horizontal = compact ? Space.sm : Space.md;
    return ReadingBottomBar(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          horizontal,
          Space.sm,
          horizontal,
          Space.md,
        ),
        child: ReadingControlTray(
          padding: const EdgeInsets.symmetric(horizontal: Space.xs),
          child: Directionality(
            textDirection: widget.rtl ? TextDirection.rtl : TextDirection.ltr,
            child: Row(
              children: [
                IconButton(
                  key: const Key('reader-chapters'),
                  tooltip: s.chapters,
                  onPressed: widget.onChapters,
                  icon: const Icon(Icons.format_list_bulleted_rounded),
                ),
                IconButton(
                  tooltip: first ? s.previousChapter : s.imageReaderPrevious,
                  onPressed: first && widget.firstChapter
                      ? null
                      : () => step(false),
                  icon: const Icon(Icons.arrow_back_rounded, size: 20),
                ),
                Expanded(
                  child: ValueListenableBuilder<double?>(
                    valueListenable: _drag,
                    builder: _slider,
                  ),
                ),
                IconButton(
                  tooltip: !last
                      ? s.nextPage
                      : widget.lastChapter
                      ? s.bookFinish
                      : s.nextChapter,
                  onPressed: () => step(true),
                  icon: Icon(
                    last && widget.lastChapter
                        ? Icons.done_rounded
                        : Icons.arrow_forward_rounded,
                    size: 20,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = ReadingScope.maybeOf(context);
    final body = SafeArea(
      bottom: !widget.chrome,
      child: ReaderTouchSurface(
        options: widget.options.copyWith(
          mode: ReadingMode.paged,
          invertTaps: widget.rtl != widget.options.invertTaps,
        ),
        onAction: widget.onAction,
        child: PageView.builder(
          controller: _pages,
          reverse:
              widget.rtl != (Directionality.of(context) == TextDirection.rtl),
          itemCount: _last + 1,
          onPageChanged: _changed,
          itemBuilder: _page,
        ),
      ),
    );
    return Column(
      children: [
        Expanded(
          child: settings == null
              ? body
              : ReaderPaper(settings: settings, child: body),
        ),
        if (widget.chrome) _controls(context),
      ],
    );
  }
}
