import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';

final class PaginationCancelled implements Exception {
  const PaginationCancelled();
}

final class ChapterPages {
  ChapterPages._(this._edges, this._pictures);
  final List<int> _pictures;
  int pageForImage(int ordinal) => _pictures[ordinal];
  int? imageAt(int page) {
    final ordinal = _pictures.indexOf(page);
    return ordinal < 0 ? null : ordinal;
  }

  final List<int> _edges;
  int get count => _edges.length - 1;
  TextRange range(int index) =>
      TextRange(start: _edges[index], end: _edges[index + 1]);

  // Count each picture once alongside the displayed UTF-16 units. Adjacent
  // pictures remain distinct even at one prose offset and across reflow.
  int _displayStart(int page) =>
      _edges[page] + _pictures.takeWhile((image) => image < page).length;

  int get _lastUnit => _edges.last + _pictures.length - 1;

  double illustratedFraction(int page) =>
      page == count - 1 ? 1 : _displayStart(page) / _lastUnit;

  int illustratedPage(double fraction) =>
      _locate((fraction.clamp(0.0, 1.0) * _lastUnit).round(), _displayStart);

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
/// isolate. Shape bounded chunks, yielding and checking cancellation between
/// them. Restart each chunk at the first unfinished page, never mid-line.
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
  List<int> imageOffsets = const [],
}) async {
  final edges = <int>[0];
  final pictures = <int>[];
  if (text.isEmpty && imageOffsets.isEmpty) {
    return ChapterPages._([0, 0], pictures);
  }
  // RenderEditable reserves space for the caret even for read-only text.
  final width = (viewport.width - 4).clamp(1.0, 680.0).toDouble();
  while (edges.last < text.length || pictures.length < imageOffsets.length) {
    if (cancelled?.call() == true) throw const PaginationCancelled();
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
    var end = (start + 8192).clamp(start, limit);
    if (end < limit && TextPainter.isHighSurrogate(text.codeUnitAt(end - 1))) {
      end--;
    }
    final chunk = text.substring(start, end);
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
    try {
      painter.layout(maxWidth: width);
      final lines = painter.computeLineMetrics();
      var top = 0.0;
      for (var i = 1; i < lines.length; i++) {
        final line = lines[i];
        final bottom = line.baseline + line.descent;
        if (bottom - top <= viewport.height) continue;
        final position = painter.getPositionForOffset(
          Offset(line.left + line.width / 2, line.baseline - line.ascent / 2),
        );
        final next =
            start + indent.original(painter.getLineBoundary(position).start);
        if (next <= edges.last || next >= end) continue;
        edges.add(next);
        top = line.baseline - line.ascent;
      }
      if (end == limit || edges.last == start) edges.add(end);
    } finally {
      painter.dispose();
    }
    if (edges.last < text.length) await Future<void>.delayed(Duration.zero);
  }
  return ChapterPages._(edges, pictures);
}
