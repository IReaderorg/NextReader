part of 'paged_chapter.dart';

/// Whole rows use `[start, end)`. A split row carries two local UTF-16 ranges,
/// including an empty range when one language has already finished.
typedef BilingualPage = ({
  int start,
  int end,
  TextRange? original,
  TextRange? translated,
  bool stacked,
});
typedef _PairWindow = ({BilingualPage page, double fraction});

/// The same PageView, seek and turn queue can use either kind of page.
/// A published prefix has a fixed count while the backing list grows.
class _PageLayout {
  _PageLayout.single(ChapterPages pages)
    : prose = pages,
      pairs = null,
      count = pages.count,
      complete = pages.complete;
  _PageLayout.paired(List<_PairWindow> windows, this.complete)
    : prose = null,
      pairs = windows,
      count = windows.length;

  final ChapterPages? prose;
  final List<_PairWindow>? pairs;
  final int count;
  final bool complete;

  int? pairAt(double fraction) {
    final windows = pairs!;
    if (!complete && fraction > windows[count - 1].fraction) return null;
    var low = 0, high = count;
    while (high - low > 1) {
      final mid = (low + high) ~/ 2;
      if (windows[mid].fraction <= fraction) {
        low = mid;
      } else {
        high = mid;
      }
    }
    return low;
  }
}

Future<_PageLayout> _paginatePairs(
  BuildContext context,
  _Measure measure, {
  required bool Function() cancelled,
  required ValueChanged<_PageLayout> publish,
}) async {
  final rows = measure.rows!;
  final labels = context.l10n;
  final caption = measure.caption ?? measure.style;
  final width = measure.size.width;
  final column = (width - Space.lg) / 2;
  final em = measure.scaler.scale(measure.style.fontSize ?? 16);
  final stacked = column < 240 || column < em * 10;
  final cell = stacked ? width : column;
  final second = stacked ? cell - Space.md : cell;
  double height(String text, TextStyle style, double width, TextDirection dir) {
    if (text.isEmpty) return 0;
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: dir,
      textScaler: measure.scaler,
      locale: measure.locale,
    );
    try {
      painter.layout(maxWidth: width.clamp(1.0, 680.0));
      return painter.height;
    } finally {
      painter.dispose();
    }
  }

  // Start the first slice before shaping captions too. A superseded layout
  // can stop here without starting any paragraph painters.
  await Future<void>.value();
  if (cancelled() || !context.mounted) throw const PaginationCancelled();
  final slice = Stopwatch()..start();
  final notice = stacked
      ? height(
              labels.readingFlowPagedBilingualNarrow,
              caption,
              width,
              measure.direction,
            ) +
            Space.sm
      : 0.0;
  final available = measure.size.height - notice;
  final leftLabel =
      height(labels.readingFlowOriginal, caption, cell, measure.direction) +
      Space.xs;
  final rightLabel =
      height(labels.translated, caption, second, measure.direction) + Space.xs;
  final heading = leftLabel > rightLabel ? leftLabel : rightLabel;
  late final soloLeft = stacked
      ? leftLabel
      : height(labels.readingFlowOriginal, caption, width, measure.direction) +
            Space.xs;
  late final soloRight = stacked
      ? rightLabel
      : height(
              labels.translated,
              caption,
              width - Space.md,
              measure.direction,
            ) +
            Space.xs;
  final windows = <_PairWindow>[];
  var first = 0;
  var used = 0.0;
  var columnsLabelled = false;
  void finish(int end) {
    if (first == end) return;
    windows.add((
      page: (
        start: first,
        end: end,
        original: null,
        translated: null,
        stacked: stacked,
      ),
      fraction: first / rows.length,
    ));
    first = end;
    used = 0;
    columnsLabelled = false;
  }

  var published = 0;
  void publishPrefix() {
    if (windows.length > published) {
      published = windows.length;
      publish(_PageLayout.paired(windows, false));
    }
  }

  Future<void> yieldSlice() async {
    if (cancelled()) throw const PaginationCancelled();
    publishPrefix();
    await Future<void>.delayed(Duration.zero);
    if (cancelled()) throw const PaginationCancelled();
    slice.reset();
  }

  for (var i = 0; i < rows.length; i++) {
    if (cancelled()) throw const PaginationCancelled();
    if (slice.elapsedMicroseconds >= 3000 ||
        (published == 0 && windows.isNotEmpty)) {
      await yieldSlice();
    }
    if (!context.mounted) throw const PaginationCancelled();
    final pair = rows[i];
    final a = pair.original, b = pair.translated;
    final aDir = a.isEmpty
        ? measure.direction
        : ChapterBody(text: a).directionOf(context);
    final bDir = b.isEmpty
        ? measure.direction
        : ChapterBody(text: b).directionOf(context);
    final full = stacked || a.isEmpty || b.isEmpty;
    final leftWidth = full ? width : cell;
    final rightWidth = full ? width - Space.md : second;
    final units = a.length + b.length;
    final longRow = units > 4096;
    // Measure short cells once. Send oversized paragraphs straight through
    // the reader's bounded line layout instead of shaping them in full.
    if (!longRow) {
      final ah = height(a, measure.style, leftWidth - 4, aDir);
      final bh = height(b, measure.style, rightWidth - 4, bDir);
      final row = full
          ? ah +
                bh +
                (a.isEmpty ? 0 : soloLeft) +
                (b.isEmpty ? 0 : soloRight) +
                (a.isEmpty || b.isEmpty ? 0 : Space.sm)
          : (ah > bh ? ah : bh);
      final alone = full ? row : row + heading;
      final extra = measure.spacing + (columnsLabelled ? row : alone);
      if (i > first && (i - first >= 64 || used + extra > available)) {
        finish(i);
      }
      if (alone <= available || units == 0) {
        used = first == i ? alone : used + extra;
        if (!full) columnsLabelled = true;
        continue;
      }
    }

    finish(i);
    ChapterPages? original, translated;
    var page = 0;
    // Both painters can yield prefixes. Never treat a side that is still
    // measuring as an absent translation or move a published boundary.
    bool appendBatch() {
      final n = original?.count ?? 0, m = translated?.count ?? 0;
      final leftDone = a.isEmpty || original?.complete == true;
      final rightDone = b.isEmpty || translated?.complete == true;
      final count = stacked ? n + m : (n > m ? n : m);
      for (var batch = 0; page < count && batch < 64; page++, batch++) {
        final other = stacked ? page - n : page;
        if ((page >= n && !leftDone) || (other >= m && !rightDone)) {
          return false;
        }
        final source = page < n
            ? original!.range(page)
            : TextRange.collapsed(a.length);
        final target = other >= 0 && other < m
            ? translated!.range(other)
            : TextRange.collapsed(other < 0 ? 0 : b.length);
        windows.add((
          page: (
            start: i,
            end: i + 1,
            original: source,
            translated: target,
            stacked: stacked,
          ),
          fraction: (i + (source.start + target.start) / units) / rows.length,
        ));
      }
      return page < count;
    }

    Future<void> split(bool left) async {
      final text = left ? a : b;
      if (text.isEmpty) return;
      void accept(ChapterPages pages) {
        if (cancelled()) throw const PaginationCancelled();
        if (left) {
          original = pages;
        } else {
          translated = pages;
        }
        appendBatch();
        if (longRow && (!pages.complete || published == 0)) publishPrefix();
      }

      final label = full ? (left ? soloLeft : soloRight) : heading;
      accept(
        await paginateChapter(
          text: text,
          style: measure.style,
          viewport: Size(left ? leftWidth : rightWidth, available - label),
          direction: left ? aDir : bDir,
          scaler: measure.scaler,
          alignment: measure.align,
          locale: measure.locale,
          cancelled: cancelled,
          onPartial: longRow ? accept : null,
        ),
      );
    }

    if (full || !longRow) {
      await split(true);
      await split(false);
    } else {
      await Future.wait([split(true), split(false)]);
    }
    if (cancelled()) throw const PaginationCancelled();
    while (appendBatch()) {
      await yieldSlice();
    }
    first = i + 1;
  }
  finish(rows.length);
  return _PageLayout.paired(windows, true);
}
