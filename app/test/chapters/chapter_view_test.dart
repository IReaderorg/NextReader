import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/shared/domain/numbers.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/chapter_actions/chapter_view.dart';

const chapters = <ChapterInfo>[
  (
    title: 'Pilot',
    available: true,
    wasRead: true,
    bookmarked: false,
    addedAt: 100,
    uploadedAtMs: null,
  ),
  (
    title: 'Echo',
    available: true,
    wasRead: false,
    bookmarked: true,
    addedAt: 300,
    uploadedAtMs: null,
  ),
  (
    title: '🔒 Interlude',
    available: false,
    wasRead: false,
    bookmarked: false,
    addedAt: 0,
    uploadedAtMs: null,
  ),
  (
    title: ' echo ',
    available: false,
    wasRead: false,
    bookmarked: false,
    addedAt: 200,
    uploadedAtMs: null,
  ),
  (
    title: 'Unlocked',
    available: true,
    wasRead: false,
    bookmarked: true,
    addedAt: 50,
    uploadedAtMs: null,
  ),
  (
    title: 'Locked bonus',
    available: true,
    wasRead: true,
    bookmarked: false,
    addedAt: 0,
    uploadedAtMs: null,
  ),
];

void main() {
  test('upload sort keeps undated rows last and ties in source order', () {
    const dates = <int?>[300, null, 100, 300, null, 200];
    final rows = <ChapterInfo>[
      for (final (i, row) in chapters.indexed)
        (
          title: row.title,
          bookmarked: row.bookmarked,
          available: row.available,
          wasRead: row.wasRead,
          addedAt: row.addedAt,
          uploadedAtMs: dates[i],
        ),
    ];
    const view = ChapterView(order: ChapterOrder.uploaded);
    expect(view.prepare(rows), [2, 5, 0, 3, 1, 4]);
    final reversed = view.copyWith(descending: true);
    expect(ChapterView.restore(reversed.encode()).prepare(rows), [
      0,
      3,
      5,
      2,
      1,
      4,
    ]);
  });

  test('matches title queries and three-state filters while preserving original ordinals', () {
    const initial = ChapterView();
    expect(initial.prepare(chapters), [0, 1, 2, 3, 4, 5]);
    final only = initial.toggle(ChapterFilter.bookmarked);
    expect(only.prepare(chapters), [1, 4]);
    expect(only.toggle(ChapterFilter.bookmarked).prepare(chapters), [
      0,
      2,
      3,
      5,
    ]);
    expect(
      only
          .toggle(ChapterFilter.bookmarked)
          .toggle(ChapterFilter.bookmarked)
          .prepare(chapters),
      initial.prepare(chapters),
    );
    expect(
      initial
          .toggle(ChapterFilter.duplicate)
          .toggle(ChapterFilter.downloaded)
          .prepare(chapters),
      [1],
    );
    expect(initial.toggle(ChapterFilter.locked).prepare(chapters), [2, 5]);
    expect(
      initial
          .toggle(ChapterFilter.unread)
          .toggle(ChapterFilter.downloaded)
          .prepare(chapters),
      [1, 4],
    );
    expect(searchChapters(chapters, initial.prepare(chapters), ' ECHo '), [
      1,
      3,
    ]);
  });

  test('sort direction, read state and bookmarks are stable on ties', () {
    expect(const ChapterView(descending: true).prepare(chapters), [
      5,
      4,
      3,
      2,
      1,
      0,
    ]);
    expect(
      const ChapterView(order: ChapterOrder.bookmarked).prepare(chapters),
      [1, 4, 0, 2, 3, 5],
    );
    expect(const ChapterView(order: ChapterOrder.read).prepare(chapters), [
      0,
      5,
      1,
      2,
      3,
      4,
    ]);
    expect(
      const ChapterView(order: ChapterOrder.title).prepare(chapters).take(2),
      [1, 3],
    );
  });

  test('selection operates on visible positions while previous follows original order', () {
    final selection = ChapterSelection();
    const visible = [5, 4, 2, 1];
    selection.toggle(4);
    selection.toggle(1);
    selection.between(visible);
    expect(selection.indices, {4, 2, 1});
    expect(selection.throughLast, [0, 1, 2, 3, 4]);
    selection.invert(visible);
    expect(selection.indices, {5});
    selection.all(visible);
    expect(selection.indices, visible.toSet());
    selection.invert(visible);
    expect(selection.indices, isEmpty);
  });

  test('one-based ranges and next counts clamp only counts and reject reversed or missing limits', () {
    expect(chapterRange(6, '2', '5'), [1, 2, 3, 4]);
    expect(chapterRange(6, '٢', '۴'), [1, 2, 3]);
    expect(positiveInteger(' ۰۱۲۳ '), 123);
    for (final bad in ['', '0', '-1', '+1', '0x2', '1.2', '9' * 200]) {
      expect(positiveInteger(bad), isNull);
    }
    expect(chapterRange(6, '2', '2'), [1]);
    expect(chapterRange(6, '6', '20', next: true), [5]);
    expect(chapterRange(6, '5', '', next: true), [4, 5]);
    for (final pair in [
      ('0', '2'),
      ('2', '1'),
      ('1', ''),
      ('1', '7'),
      ('6', 'x'),
    ]) {
      expect(chapterRange(6, pair.$1, pair.$2), isEmpty);
    }
    expect(chapterRange(6, '2', '0', next: true), isEmpty);
  });

  test('download and eviction use only explicitly mapped chapters with matching local state', () {
    final all = Iterable<int>.generate(chapters.length);
    const mapped = {1, 2, 5};
    expect(transferTargets(chapters, all, mapped, remove: true), {1, 5});
    expect(transferTargets(chapters, all, mapped, remove: false), {2});
    expect(transferTargets(chapters, [-1, 1, 8], {-1, 1, 8}, remove: true), {
      1,
    });
    expect(transferTargets(chapters, [0, 3, 4], mapped, remove: true), isEmpty);
  });
}
