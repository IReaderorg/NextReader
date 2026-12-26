import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';

final class PaginationCancelled implements Exception {
  const PaginationCancelled();
}

final class ChapterPages {
  // Only append to the two lists during measurement. Each published prefix
  // keeps its own bounds without copying a growing chapter on every yield.
  ChapterPages._(this._edges, this._pictures, this._lastUnit, this.complete)
    : count = _edges.length - 1,
      _imageCount = _pictures.length;
  final List<int> _edges;
  final List<int> _pictures;
  final int count, _imageCount, _lastUnit;
  final bool complete;

  int pageForImage(int ordinal) => _pictures[ordinal];
  int? imageAt(int page) {
    final ordinal = _imagesBefore(page);
    return ordinal < _imageCount && _pictures[ordinal] == page ? ordinal : null;
  }

  TextRange range(int index) =>
      TextRange(start: _edges[index], end: _edges[index + 1]);

  int _imagesBefore(int page) {
    var low = 0;
    var high = _imageCount;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (_pictures[mid] < page) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  // Count each picture once alongside the displayed UTF-16 units. Adjacent
  // pictures remain distinct even at one prose offset and across reflow.
  int _displayStart(int page) => _edges[page] + _imagesBefore(page);

  bool includesImage(int ordinal) => ordinal < _imageCount;
  bool includesOffset(int offset) => complete || offset < _edges[count];
  bool includesIllustratedFraction(double fraction) =>
      complete || _displayUnit(fraction) < _displayStart(count);

  int _displayUnit(double fraction) =>
      (fraction.clamp(0.0, 1.0) * _lastUnit).round();

  double illustratedFraction(int page) =>
      complete && page == count - 1 ? 1 : _displayStart(page) / _lastUnit;

  int illustratedPage(double fraction) =>
      _locate(_displayUnit(fraction), _displayStart);

  int pageAt(int offset) => _locate(offset, _edges.elementAt);

  int _locate(int offset, int Function(int) startAt) {
    var low = 0;
    var high = count;
    while (high - low > 1) {
      final mid = (low + high) ~/ 2;
      if (offset < startAt(mid)) {
        high = mid;
      } else {
        low = mid;
      }
    }
    return low;
  }
}

/// TextPainter uses the platform's active typefaces and must run on the UI
/// isolate. Shape bounded chunks and yield during dense boundary scans.
/// Restart each chunk at the first unfinished page, never mid-line.
Future<ChapterPages> paginateChapter({
  required String text,
  required TextStyle style,
  required Size viewport,
  required TextDirection direction,
  required TextScaler scaler,
  required TextAlign alignment,
  Locale? locale,
  double paragraphSpace = 0,
  int paragraphIndent = 0,
  bool bionic = false,
  bool Function()? cancelled,
  ValueChanged<ChapterPages>? onPartial,
  List<int> imageOffsets = const [],
}) async {
  final edges = <int>[0];
  final pictures = <int>[];
  final lastUnit = text.length + imageOffsets.length - 1;
  if (text.isEmpty && imageOffsets.isEmpty) {
    return ChapterPages._([0, 0], pictures, lastUnit, true);
  }
  // The reader starts measurement from LayoutBuilder. Deliver prefixes only
  // after that build and yield immediately after requesting the first paint.
  if (onPartial != null) await Future<void>.value();
  // RenderEditable reserves space for the caret even for read-only text.
  final width = (viewport.width - 4).clamp(1.0, 680.0).toDouble();
  final slice = Stopwatch()..start();
  var batch = 0;
  var imageStart = 0;
  var published = 0;
  Future<void> yieldSlice() async {
    if (cancelled?.call() == true) throw const PaginationCancelled();
    final count = edges.length - 1;
    if (onPartial != null && count > published) {
      published = count;
      onPartial(ChapterPages._(edges, pictures, lastUnit, false));
    }
    await Future<void>.delayed(Duration.zero);
    if (cancelled?.call() == true) throw const PaginationCancelled();
    slice.reset();
    batch = 0;
    imageStart = pictures.length;
  }

  // Narrow lines make a fixed sample expensive: each page boundary needs
  // a hit test and a line lookup. Start smaller for large type, retaining
  // the existing growth path when a whole sample fits on one page.
  final em = scaler.scale(style.fontSize ?? 14);
  var chunkSize =
      width <= 6 * em || (width <= 12 * em && viewport.height <= 8 * em)
      ? 512
      : width <= 12 * em
      ? 1024
      : bionic || width <= 20 * em
      ? 2048
      : 4096;
  while (edges.last < text.length || pictures.length < imageOffsets.length) {
    if (cancelled?.call() == true) throw const PaginationCancelled();
    // Tiny runs separated by images can share a turn. A full shaping pass
    // always yields so an incoming resize or chapter change can cancel it.
    if (batch >= chunkSize ||
        pictures.length - imageStart >= 32 ||
        (batch > 0 && slice.elapsedMicroseconds >= 3000)) {
      await yieldSlice();
    }
    final start = edges.last;
    // Give each illustration its own page, even if several share a text
    // boundary. A note at that offset still lands on the following prose.
    final limit = pictures.length < imageOffsets.length
        ? imageOffsets[pictures.length]
        : text.length;
    if (start == limit) {
      pictures.add(edges.length - 1);
      edges.add(start);
      continue;
    }
    final sampleEnd = (start + chunkSize).clamp(start, limit);
    var end = sampleEnd;
    if (end < limit && TextPainter.isHighSurrogate(text.codeUnitAt(end - 1))) {
      end--;
    }
    final chunk = text.substring(start, end);
    // A surrogate pair straddling the cut still consumed this batch's
    // budget. Yield before shaping another full sample.
    batch += sampleEnd - start;
    final indent = ParagraphIndent(chunk, paragraphIndent, (
      text: text,
      offset: start,
    ));
    final spans = indent.apply(
      ChapterBody.layoutSpans(
        chunk,
        style,
        scaler,
        paragraphSpace,
        bionic: bionic,
        source: (text: text, offset: start),
      ),
    );
    final painter = TextPainter(
      text: TextSpan(
        text: spans == null ? chunk : null,
        children: spans,
        style: style,
      ),
      textDirection: direction,
      textScaler: scaler,
      textAlign: alignment,
      locale: locale,
    );
    var extend = false;
    try {
      painter.layout(maxWidth: width);
      final lines = painter.computeLineMetrics();
      var top = 0.0;
      var lookups = 0;
      for (var i = 1; i < lines.length; i++) {
        final line = lines[i];
        final bottom = line.baseline + line.descent;
        if (bottom - top <= viewport.height) continue;
        // Count attempted hits, including repeated offsets inside indentation.
        // Resume with this painter and line so no page gets shaped twice.
        if (lookups >= 64 ||
            (lookups > 0 && slice.elapsedMicroseconds >= 3000) ||
            (onPartial != null && published == 0 && edges.length > 4)) {
          await yieldSlice();
          lookups = 0;
        }
        lookups++;
        final position = painter.getPositionForOffset(
          Offset(line.left + line.width / 2, line.baseline - line.ascent / 2),
        );
        final boundary = painter.getLineBoundary(position).start;
        final next =
            start + (indent.active ? indent.original(boundary) : boundary);
        if (next <= edges.last || next >= end) continue;
        edges.add(next);
        top = line.baseline - line.ascent;
      }
      if (end < limit && edges.last == start && chunkSize < 8192) {
        // A wide viewport or very small text can fit the whole sample.
        // Grow the sample rather than introducing a mid-line boundary.
        chunkSize *= 2;
        batch = 0;
        extend = true;
      } else if (end == limit || edges.last == start) {
        edges.add(end);
      }
    } finally {
      painter.dispose();
    }
    if (extend) await Future<void>.delayed(Duration.zero);
  }
  return ChapterPages._(edges, pictures, lastUnit, true);
}
