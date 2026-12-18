import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';

final class PaginationCancelled implements Exception {
  const PaginationCancelled();
}

final class ChapterPages {
  ChapterPages._(this._edges);
  final List<int> _edges;
  int get count => _edges.length - 1;
  TextRange range(int index) =>
      TextRange(start: _edges[index], end: _edges[index + 1]);

  int pageAt(int offset) {
    var low = 0;
    var high = count;
    while (high - low > 1) {
      final mid = (low + high) ~/ 2;
      if (offset < _edges[mid]) {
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
  bool bionic = false,
  bool Function()? cancelled,
}) async {
  final edges = <int>[0];
  if (text.isEmpty) return ChapterPages._([0, 0]);
  // RenderEditable reserves space for the caret even for read-only text.
  final width = (viewport.width - 4).clamp(1.0, 680.0).toDouble();
  while (edges.last < text.length) {
    if (cancelled?.call() == true) throw const PaginationCancelled();
    final start = edges.last;
    var end = (start + 8192).clamp(0, text.length);
    if (end < text.length &&
        TextPainter.isHighSurrogate(text.codeUnitAt(end - 1))) {
      end--;
    }
    final chunk = text.substring(start, end);
    final spans = ChapterBody.layoutSpans(
      chunk,
      style,
      scaler,
      paragraphSpace,
      bionic: bionic,
      source: (text: text, offset: start),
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
        final next = start + painter.getLineBoundary(position).start;
        if (next <= edges.last || next >= end) continue;
        edges.add(next);
        top = line.baseline - line.ascent;
      }
      if (end == text.length || edges.last == start) edges.add(end);
    } finally {
      painter.dispose();
    }
    if (edges.last < text.length) await Future<void>.delayed(Duration.zero);
  }
  return ChapterPages._(edges);
}
