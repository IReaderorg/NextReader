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
      : prose = pages, pairs = null, count = pages.count, complete = pages.complete;
  _PageLayout.paired(List<_PairWindow> windows, this.complete)
      : prose = null, pairs = windows, count = windows.length;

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

  final notice = stacked
      ? height(labels.readingFlowPagedBilingualNarrow, caption, width, measure.direction) + Space.sm
      : 0.0;
  final available = measure.size.height - notice;
  final leftLabel = height(labels.readingFlowOriginal, caption, cell, measure.direction) + Space.xs;
  final rightLabel = height(labels.translated, caption, second, measure.direction) + Space.xs;
  final heading = leftLabel > rightLabel ? leftLabel : rightLabel;
  final windows = <_PairWindow>[];
  var first = 0;
  var used = 0.0;
  void finish(int end) {
    if (first == end) return;
    windows.add((
      page: (start: first, end: end, original: null, translated: null, stacked: stacked),
      fraction: first / rows.length,
    ));
    first = end;
    used = 0;
  }

  // Keep the first render responsive and never build widgets for unseen rows.
  await Future<void>.value();
  final slice = Stopwatch()..start();
  var published = 0;
  Future<void> yieldSlice() async {
    if (cancelled()) throw const PaginationCancelled();
    if (windows.length > published) {
      published = windows.length;
      publish(_PageLayout.paired(windows, false));
    }
    await Future<void>.delayed(Duration.zero);
    if (cancelled()) throw const PaginationCancelled();
    slice.reset();
  }

  Future<ChapterPages?> split(String text, double width, TextDirection direction) async {
    if (text.isEmpty) return null;
    return paginateChapter(
      text: text,
      style: measure.style,
      viewport: Size(width, available - heading),
      direction: direction,
      scaler: measure.scaler,
      alignment: measure.align,
      locale: measure.locale,
      cancelled: cancelled,
    );
  }

  for (var i = 0; i < rows.length; i++) {
    if (cancelled()) throw const PaginationCancelled();
    if (slice.elapsedMicroseconds >= 3000 || (published == 0 && windows.isNotEmpty)) {
      await yieldSlice();
    }
    if (!context.mounted) throw const PaginationCancelled();
    final pair = rows[i];
    final a = pair.original, b = pair.translated;
    final aDir = ChapterBody(text: a).directionOf(context);
    final bDir = ChapterBody(text: b).directionOf(context);
    final units = a.length + b.length;
    // Measure short cells once. Send oversized paragraphs straight through
    // the reader's bounded line layout instead of shaping them in full.
    if (units <= 4096) {
      final ah = height(a, measure.style, cell - 4, aDir);
      final bh = height(b, measure.style, second - 4, bDir);
      final row = stacked
          ? ah + bh + (a.isEmpty ? 0 : leftLabel) + (b.isEmpty ? 0 : rightLabel) +
              (a.isEmpty || b.isEmpty ? 0 : Space.sm)
          : (ah > bh ? ah : bh);
      final alone = stacked ? row : row + heading;
      if (i > first && (i - first >= 64 || used + measure.spacing + row > available)) {
        finish(i);
      }
      if (alone <= available || units == 0) {
        used = first == i ? alone : used + measure.spacing + row;
        continue;
      }
    }

    finish(i);
    final original = await split(a, cell, aDir);
    final translated = await split(b, second, bDir);
    if (cancelled()) throw const PaginationCancelled();
    final n = original?.count ?? 0, m = translated?.count ?? 0;
    final count = stacked ? n + m : (n > m ? n : m);
    for (var page = 0; page < count; page++) {
      if (slice.elapsedMicroseconds >= 3000) await yieldSlice();
      final other = stacked ? page - n : page;
      final source = page < n
          ? original!.range(page)
          : TextRange.collapsed(offset: a.length);
      final target = other >= 0 && other < m
          ? translated!.range(other)
          : TextRange.collapsed(offset: other < 0 ? 0 : b.length);
      // Row-relative progress is stable across changes to line wrapping.
      // Neither column's offsets are used as original-chapter anchors.
      windows.add((
        page: (start: i, end: i + 1, original: source, translated: target, stacked: stacked),
        fraction: (i + (source.start + target.start) / units) / rows.length,
      ));
    }
    first = i + 1;
  }
  finish(rows.length);
  return _PageLayout.paired(windows, true);
}
