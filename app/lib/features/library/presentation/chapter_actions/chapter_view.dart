import 'dart:collection';
import 'dart:convert';

import 'package:nextreader/shared/domain/numbers.dart';

import '../../domain/library.dart';
import '../../domain/shelf/shelf_selection.dart';

enum ChapterFilter { unread, downloaded, bookmarked, read, duplicate, locked }

enum ChapterOrder { source, number, fetched, uploaded, title, bookmarked, read }

/// The normal view already has the desired order. Map positions directly
/// instead of copying every chapter into an isolate to enumerate it.
final class _SourceOrdinals extends ListBase<int> {
  _SourceOrdinals(this._length, this.descending, {int firstIndex = 0})
    : _first = firstIndex;

  final int _length;
  final int _first;
  final bool descending;

  @override
  int get length => _length;

  @override
  int operator [](int index) {
    RangeError.checkValidIndex(index, this);
    return _first + (descending ? length - 1 - index : index);
  }

  @override
  int indexOf(Object? element, [int start = 0]) {
    if (element is! int || !contains(element)) return -1;
    final offset = element - _first;
    final index = descending ? length - 1 - offset : offset;
    return index < start ? -1 : index;
  }

  @override
  bool contains(Object? element) =>
      element is int && element >= _first && element < _first + length;

  @override
  set length(int value) => throw UnsupportedError('Read-only chapter order');

  @override
  void operator []=(int index, int value) =>
      throw UnsupportedError('Read-only chapter order');
}

/// View state only. Persistent mutations always use the original ordinals.
final class ChapterView {
  const ChapterView({
    this.filters = const {},
    this.order = ChapterOrder.source,
    this.descending = false,
    this.numbersOnly = false,
  });

  factory ChapterView.restore(String? encoded) {
    if (encoded == null || encoded.length > 1024) return const ChapterView();
    try {
      final data = jsonDecode(encoded) as Map<String, Object?>;
      final rawFilters = data['filters'] as Map<String, Object?>;
      return ChapterView(
        order: ChapterOrder.values.byName(data['order'] as String),
        descending: data['descending'] as bool,
        numbersOnly: data['numbersOnly'] as bool,
        filters: Map.unmodifiable({
          for (final item in rawFilters.entries)
            ChapterFilter.values.byName(item.key): item.value as bool,
        }),
      );
    } catch (_) {
      return const ChapterView();
    }
  }

  String encode() => jsonEncode({
    'order': order.name,
    'descending': descending,
    'numbersOnly': numbersOnly,
    'filters': {
      for (final entry in filters.entries) entry.key.name: entry.value,
    },
  });

  /// Absent shows every row, true includes matches, false excludes them.
  final Map<ChapterFilter, bool> filters;
  final ChapterOrder order;
  final bool descending;
  final bool numbersOnly;

  ChapterView copyWith({
    Map<ChapterFilter, bool>? filters,
    ChapterOrder? order,
    bool? descending,
    bool? numbersOnly,
  }) => ChapterView(
    filters: filters ?? this.filters,
    order: order ?? this.order,
    descending: descending ?? this.descending,
    numbersOnly: numbersOnly ?? this.numbersOnly,
  );

  ChapterView toggle(ChapterFilter filter) {
    final updated = Map.of(filters);
    switch (filters[filter]) {
      case null:
        updated[filter] = true;
      case true:
        updated[filter] = false;
      case false:
        updated.remove(filter);
    }
    return copyWith(filters: Map.unmodifiable(updated));
  }

  ChapterView without(ChapterFilter filter) =>
      copyWith(filters: Map.unmodifiable(Map.of(filters)..remove(filter)));

  static final RegExp _prefixedNumber = RegExp(
    r'(?:chapter|ch\.?|episode|ep\.?|#)\s*(\d+(?:\.\d+)?)',
    caseSensitive: false,
  );
  static final RegExp _anyNumber = RegExp(r'\d+(?:\.\d+)?');

  static double? extractChapterNumber(String title) {
    final match =
        _prefixedNumber.firstMatch(title)?.group(1) ??
        _anyNumber.firstMatch(title)?.group(0);
    final value = match == null ? null : double.tryParse(match);
    return value != null && value.isFinite ? value : null;
  }

  static double? fetchedSeconds(double seconds) =>
      seconds.isFinite && seconds > 0 && seconds <= 253402300799
      ? seconds
      : null;

  bool get directOrder => filters.isEmpty && order == ChapterOrder.source;

  // A read or bookmark edit need not sort a large title/number view again.
  // New headings always go through prepare, including duplicate detection.
  bool keepsOrder(ChapterInfo before, ChapterInfo after) =>
      before.title == after.title &&
      before.addedAt == after.addedAt &&
      before.uploadedAtMs == after.uploadedAtMs &&
      (before.wasRead == after.wasRead ||
          order != ChapterOrder.read &&
              !filters.containsKey(ChapterFilter.read) &&
              !filters.containsKey(ChapterFilter.unread)) &&
      (before.bookmarked == after.bookmarked ||
          order != ChapterOrder.bookmarked &&
              !filters.containsKey(ChapterFilter.bookmarked)) &&
      (before.available == after.available ||
          !filters.containsKey(ChapterFilter.downloaded));

  /// Prepare filters before narrowing by search so duplicates are detected
  /// across the full book, even if only one copy matches another filter.
  List<int> prepare(List<ChapterInfo> rows) {
    if (directOrder) return _SourceOrdinals(rows.length, descending);
    final titles =
        filters.containsKey(ChapterFilter.duplicate) ||
            order == ChapterOrder.title
        ? [for (final row in rows) row.title.trim().toLowerCase()]
        : const <String>[];
    final values = switch (order) {
      ChapterOrder.number => [
        for (final row in rows) extractChapterNumber(row.title),
      ],
      ChapterOrder.fetched => [
        for (final row in rows) fetchedSeconds(row.addedAt),
      ],
      _ => const <double?>[],
    };
    final duplicates = <String>{};
    if (filters.containsKey(ChapterFilter.duplicate)) {
      final seen = <String>{};
      for (final title in titles) {
        if (!seen.add(title)) duplicates.add(title);
      }
    }
    final criteria = filters.entries.toList(growable: false);
    bool visible(int index) {
      if (criteria.isEmpty) return true;
      final row = rows[index];
      for (final filter in criteria) {
        final match = switch (filter.key) {
          ChapterFilter.read => row.wasRead,
          ChapterFilter.unread => !row.wasRead,
          ChapterFilter.downloaded => row.available,
          ChapterFilter.bookmarked => row.bookmarked,
          ChapterFilter.duplicate => duplicates.contains(titles[index]),
          ChapterFilter.locked => _locked(row.title),
        };
        if (match != filter.value) return false;
      }
      return true;
    }

    if (order == ChapterOrder.source) {
      final start = descending ? rows.length - 1 : 0;
      final stop = descending ? -1 : rows.length;
      final step = descending ? -1 : 1;
      return [
        for (var i = start; i != stop; i += step)
          if (visible(i)) i,
      ];
    }
    // Both flag orders have just two groups. Keep ties in source order
    // while filtering, including when the group order is reversed.
    if (order == ChapterOrder.read || order == ChapterOrder.bookmarked) {
      final leading = <int>[], trailing = <int>[];
      for (var i = 0; i < rows.length; i++) {
        if (!visible(i)) continue;
        final flagged = order == ChapterOrder.read
            ? rows[i].wasRead
            : rows[i].bookmarked;
        (flagged == descending ? trailing : leading).add(i);
      }
      if (leading.isEmpty) return trailing;
      return leading..addAll(trailing);
    }
    final indices = [
      for (var i = 0; i < rows.length; i++)
        if (visible(i)) i,
    ];
    int first(bool a, bool b) => a == b
        ? 0
        : a
        ? -1
        : 1;
    int directed(int result) => descending ? -result : result;
    // Reverse known values only. Missing values and equal keys keep source order.
    int knownFirst(num? x, num? y) => x == null || y == null
        ? first(x != null, y != null)
        : directed(x.compareTo(y));

    indices.sort((a, b) {
      final result = switch (order) {
        ChapterOrder.uploaded => knownFirst(
          rows[a].uploadedAtMs,
          rows[b].uploadedAtMs,
        ),
        ChapterOrder.number ||
        ChapterOrder.fetched => knownFirst(values[a], values[b]),
        ChapterOrder.title => directed(titles[a].compareTo(titles[b])),
        ChapterOrder.read ||
        ChapterOrder.bookmarked ||
        ChapterOrder.source => a.compareTo(b),
      };
      return result == 0 ? a.compareTo(b) : result;
    });
    return indices;
  }

  static bool _locked(String name) {
    if (name.contains('🔒')) return true;
    final lower = name.toLowerCase();
    final lock = lower.indexOf('locked');
    return lock >= 0 && (lock < 2 || lower.substring(lock - 2, lock) != 'un');
  }
}

/// Match literal text and the original, one-based chapter position. A leading
/// # targets only that position even after filtering or reversing the list.
final class ChapterSearch {
  ChapterSearch(String query, {this.titlesOnly = false}) : term = query.trim();

  static const delay = Duration(milliseconds: 150);
  static bool defer(int count, String query) =>
      count >= 300 && query.isNotEmpty;

  final String term;
  final bool titlesOnly;
  late final int? number = titlesOnly
      ? null
      : positiveInteger(term.startsWith('#') ? term.substring(1) : term);
  late final RegExp? pattern =
      term.isEmpty || (number != null && term.startsWith('#'))
      ? null
      : RegExp(RegExp.escape(term), caseSensitive: false, unicode: true);

  List<int>? _prepared;
  List<ChapterInfo>? _rows;
  List<int>? _matches;
  bool _needsRefinement = false;
  int? _firstUnread;

  ChapterSearch refine(String value) {
    final next = ChapterSearch(value, titlesOnly: titlesOnly);
    if (next.term == term) return this;
    // A prior #ordinal contains no title candidates. Plain numbers do:
    // their new ordinal is merged independently of the narrowed title hits.
    if (_matches == null ||
        term.isEmpty ||
        !next.term.startsWith(term) ||
        (term.startsWith('#') && (number != null || next.number != null))) {
      return next;
    }
    // An IME may complete a surrogate pair across two edits. The previous
    // unpaired high surrogate need not match the resulting code point.
    final last = term.codeUnitAt(term.length - 1);
    if (last >= 0xd800 && last <= 0xdbff) return next;

    // Reuse the single result slot as candidates until results() sees the
    // actual inputs. No work on abandoned edits or reference to this search.
    next._prepared = _prepared;
    next._rows = _rows;
    next._matches = _matches;
    next._needsRefinement = true;
    return next;
  }

  bool _same(List<ChapterInfo> rows, List<int> prepared) =>
      identical(_prepared, prepared) && identical(_rows, rows);

  List<int> _publish(
    List<ChapterInfo> rows,
    List<int> prepared,
    List<int> matches,
    int? firstUnread,
  ) {
    _needsRefinement = false;
    _prepared = prepared;
    _rows = rows;
    _firstUnread = firstUnread;
    return _matches = matches;
  }

  List<int> results(List<ChapterInfo> rows, List<int> prepared) {
    final same = _same(rows, prepared);
    if (same && !_needsRefinement) return _matches!;
    if (term.isEmpty) return _publish(rows, prepared, prepared, null);
    final pass = _ChapterScan(this, rows, prepared, same ? _matches : null);
    pass.advance(pass.length);
    return _publish(rows, prepared, pass.matches, pass.firstUnread);
  }

  /// Only completed scans replace the shared result. A cancelled refinement
  /// leaves its previous title candidates available for the next edit.
  Future<List<int>?> scan(
    List<ChapterInfo> rows,
    List<int> prepared, {
    required bool Function() current,
    required Future<void> Function() yieldFrame,
  }) async {
    if (!current()) return null;
    final same = _same(rows, prepared);
    if (same && !_needsRefinement && _firstUnread != null) return _matches!;
    final pass = _ChapterScan(this, rows, prepared, same ? _matches : null);
    final clock = Stopwatch()..start();
    var slice = 0;
    while (pass.advance(64)) {
      slice += 64;
      if (slice < 4096 && clock.elapsedMicroseconds < 2000) continue;
      if (!current()) return null;
      await yieldFrame();
      if (!current()) return null;
      if (_same(rows, prepared) && !_needsRefinement && _firstUnread != null) {
        return _matches!;
      }
      clock.reset();
      slice = 0;
    }
    if (!current()) return null;
    return _publish(rows, prepared, pass.matches, pass.firstUnread);
  }

  int firstUnread(List<ChapterInfo> rows, List<int> prepared) {
    final visible = results(rows, prepared);
    return _firstUnread ??= visible.firstWhere(
      (i) => !rows[i].wasRead,
      orElse: () => -1,
    );
  }
}

/// One transient cursor for both eager and frame-sliced searches. No title
/// copies, per-chapter match records or intermediate slices are needed.
final class _ChapterScan {
  _ChapterScan(
    ChapterSearch search,
    this.rows,
    List<int> prepared,
    List<int>? prior,
  ) : matches = search.term.isEmpty ? prepared : <int>[],
      _pattern = search.pattern,
      _target = search.number == null ? -1 : search.number! - 1,
      _indices = prior ?? prepared {
    if (_pattern == null) {
      _indices = prepared;
      if (_target >= rows.length) {
        _cursor = prepared.length;
      } else if (_target >= 0 && prepared is _SourceOrdinals) {
        if (prepared.contains(_target)) _add(_target);
        _cursor = prepared.length;
      }
    } else if (prior != null && _target >= 0 && _target < rows.length) {
      if (prepared is _SourceOrdinals) {
        if (prepared.contains(_target)) {
          _insertTarget = true;
          _descending = prepared.descending;
        }
      } else {
        // A filtered or custom ordering need not contain the new ordinal.
        // Walk that ordering, matching titles only at prior hit positions.
        _indices = prepared;
        _prior = prior;
      }
    }
  }

  final List<ChapterInfo> rows;
  final List<int> matches;
  final RegExp? _pattern;
  final int _target;
  List<int> _indices;
  List<int>? _prior;
  int _cursor = 0;
  int _priorCursor = 0;
  int firstUnread = -1;
  bool _insertTarget = false;
  bool _descending = false;

  int get length => _indices.length;

  void _add(int index) {
    matches.add(index);
    if (firstUnread < 0 && !rows[index].wasRead) firstUnread = index;
  }

  /// Returns true only if another slice is needed.
  bool advance(int count) {
    final end = (_cursor + count).clamp(0, length);
    final matcher = _pattern;
    final prior = _prior;
    while (_cursor < end) {
      final index = _indices[_cursor++];
      if (matcher == null) {
        if (_target < 0) {
          // An empty query shares the prepared list. Only seek first unread.
          if (rows[index].wasRead) continue;
          firstUnread = index;
        } else {
          if (index != _target) continue;
          _add(index);
        }
        return false;
      }
      if (_insertTarget &&
          (_descending ? index <= _target : index >= _target)) {
        _insertTarget = false;
        _add(_target);
        if (index == _target) continue;
      }
      if (prior != null) {
        if (_priorCursor < prior.length && prior[_priorCursor] == index) {
          _priorCursor++;
        } else {
          if (index == _target) _add(index);
          continue;
        }
      }
      if (index == _target || matcher.hasMatch(rows[index].title)) _add(index);
    }
    if (_cursor < length) return true;
    if (_insertTarget) _add(_target);
    return false;
  }
}

List<int> searchChapters(
  List<ChapterInfo> rows,
  List<int> prepared,
  String query,
) => ChapterSearch(query).results(rows, prepared);

final class ChapterSelection extends ShelfSelection {
  @override
  void all(Iterable<int> visible) {
    // The prepared chapter order is independent of the selection. Invert
    // passes a lazy view over the selection, which still needs a snapshot.
    final order = visible is List<int>
        ? visible
        : visible.toList(growable: false);
    indices
      ..clear()
      ..addAll(order);
  }

  @override
  void restrict(Iterable<int> visible) {
    if (visible is _SourceOrdinals) {
      indices.removeWhere((index) => !visible.contains(index));
    } else {
      super.restrict(visible);
    }
  }

  /// Extend from the last picked item in the order currently on screen.
  void extend(List<int> visible, int target) {
    if (!active || contains(target)) {
      toggle(target);
      return;
    }
    final start = visible.indexOf(indices.last);
    final end = visible.indexOf(target);
    if (start < 0 || end < 0) return;
    addRange(visible, start, end);
  }

  /// Both endpoints are positions in the visible order, not source indices.
  void addRange(List<int> visible, int start, int end) {
    final step = start < end ? 1 : -1;
    for (var i = start; i != end; i += step) {
      indices.add(visible[i]);
    }
    // The endpoint anchors the next range even if already selected.
    indices
      ..remove(visible[end])
      ..add(visible[end]);
  }

  /// IReader includes the furthest selected chapter and every earlier ordinal.
  List<int> get throughLast {
    final last = indices.fold<int>(-1, (a, b) => a > b ? a : b);
    return List<int>.generate(last + 1, (i) => i, growable: false);
  }
}

List<int> chapterRange(int total, String from, String to, {bool next = false}) {
  final first = positiveInteger(from);
  if (first == null || first < 1 || first > total) return const [];
  final amount = next && to.trim().isEmpty ? total : positiveInteger(to);
  if (amount == null || amount < 1) return const [];
  final count = next ? amount.clamp(1, total - first + 1) : amount - first + 1;
  if (count < 1 || count > total - first + 1) return const [];
  // The range dialog previews every edit, including whole-book ranges.
  return _SourceOrdinals(count, false, firstIndex: first - 1);
}

/// Local-only chapters after a source migration have no mapping and cannot
/// safely be replaced. The source library rechecks each URL and revision.
Set<int> transferTargets(
  List<ChapterInfo> rows,
  Iterable<int> indices,
  Set<int> mapped, {
  required bool remove,
}) => {
  for (final i in indices)
    if (i >= 0 &&
        i < rows.length &&
        mapped.contains(i) &&
        rows[i].available == remove)
      i,
};
