import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/domain/notebook.dart';
import 'package:nextreader/features/reader/presentation/notebook/anchors.dart';

Note mark(
  int start,
  int end,
  String quote, {
  int id = 1,
  int color = 0,
  String? status,
}) => (
  id: id,
  bookId: 4,
  index: 2,
  start: start,
  end: end,
  quote: quote,
  note: '',
  color: color,
  revision: 1,
  updatedAt: id.toDouble(),
  status: status,
);

void main() {
  const text = 'A🌊 tidal wave';
  test('only exact original half-open UTF-16 ranges become highlights', () {
    final safe = mark(1, 3, '🌊');
    final stale = mark(4, 9, 'stale');
    final detached = mark(
      4,
      9,
      'tidal',
      status: 'The original passage has changed.',
    );
    final split = mark(1, 2, text.substring(1, 2));
    final marks = validHighlights(
      text,
      [safe, stale, detached, split, mark(-1, 3, 'bad'), mark(4, 200, 'tidal')],
      bookId: 4,
      index: 2,
    );
    expect(marks, [safe]);
    expect(validHighlights(text, [safe], bookId: 4, index: 1), isEmpty);
    expect(validHighlights(text, [safe], bookId: 5, index: 2), isEmpty);
    expect(
      NotebookTarget.note(safe).resolve(text, bookId: 4, index: 2),
      const TextRange(start: 1, end: 3),
    );
    expect(
      NotebookTarget.note(safe).resolve('A🌈 tidal wave', bookId: 4, index: 2),
      isNull,
    );
  });

  test(
    'search checks the query and exact range against the current chapter',
    () {
      const hit = (index: 2, title: 'Sea', start: 4, end: 9, excerpt: text);
      final target = NotebookTarget.search(4, hit, 'TIDAL');
      expect(
        target.resolve(text, bookId: 4, index: 2),
        const TextRange(start: 4, end: 9),
      );
      expect(target.resolve(text, bookId: 4, index: 0), isNull);
      expect(target.resolve('A🌊 rival wave', bookId: 4, index: 2), isNull);
    },
  );

  test('overlap and focus preserve every character and never duplicate a selection', () {
    final notes = [
      mark(4, 9, 'tidal'),
      mark(6, 14, 'dal wave', color: 2, id: 2),
    ];
    final spans = highlightedSpans(
      text,
      notes,
      const TextRange(start: 7, end: 8),
      ColorScheme.fromSeed(seedColor: Colors.teal),
    );
    expect(TextSpan(children: spans).toPlainText(), text);
    expect(
      spans.singleWhere((s) => s.text == 'a').style?.backgroundColor,
      isNotNull,
    );
    expect(spans.length, lessThanOrEqualTo(7));
  });
  test('combining marks and joined emoji are never partially colored', () {
    const text = 'cafe\u0301 🧑‍🚀';
    final accent = mark(3, 5, 'e\u0301');
    final joined = mark(6, 11, '🧑‍🚀');
    expect(
      validHighlights(
        text,
        [mark(3, 4, 'e'), accent, mark(6, 8, '🧑'), joined],
        bookId: 4,
        index: 2,
      ),
      [accent, joined],
    );
    expect(validRange(text, 4, 5), isFalse);
    expect(validRange(text, 9, 11), isFalse);
  });
}
