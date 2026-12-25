import 'package:nextreader/shared/domain/numbers.dart';

import 'dart:convert';

import '../../domain/library.dart';
import '../../domain/shelf/shelf_selection.dart';

enum ChapterFilter { unread, downloaded, bookmarked, read, duplicate, locked }

enum ChapterOrder { source, number, fetched, uploaded, title, bookmarked, read }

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
    final prefixed = _prefixedNumber.firstMatch(title);
    if (prefixed != null) return double.tryParse(prefixed.group(1)!);
    final match = _anyNumber.firstMatch(title);
    return match == null ? null : double.tryParse(match.group(0)!);
  }

  /// Prepare filters before narrowing by search so duplicates are detected
  /// across the full book, even if only one copy matches another filter.
  List<int> prepare(List<ChapterInfo> rows) {
    final titles =
        filters.containsKey(ChapterFilter.duplicate) ||
            order == ChapterOrder.title
        ? [for (final row in rows) row.title.trim().toLowerCase()]
        : const <String>[];
    final numbers = order == ChapterOrder.number
        ? [for (final row in rows) extractChapterNumber(row.title)]
        : const <double?>[];
    final duplicates = <String>{};
    if (filters.containsKey(ChapterFilter.duplicate)) {
      final seen = <String>{};
      for (final title in titles) {
        if (!seen.add(title)) duplicates.add(title);
      }
    }
    bool visible(int index) {
      final row = rows[index];
      for (final filter in filters.entries) {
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

    final indices = [
      for (var i = 0; i < rows.length; i++)
        if (visible(i)) i,
    ];
    if (order == ChapterOrder.source) {
      return descending ? indices.reversed.toList(growable: false) : indices;
    }
    int first(bool a, bool b) => a == b
        ? 0
        : a
        ? -1
        : 1;
    indices.sort((a, b) {
      if (order == ChapterOrder.uploaded) {
        final x = rows[a].uploadedAtMs;
        final y = rows[b].uploadedAtMs;
        if (x == null || y == null) {
          return x == y ? a.compareTo(b) : first(x != null, y != null);
        }
      }
      final result = switch (order) {
        ChapterOrder.uploaded => rows[a].uploadedAtMs!.compareTo(
          rows[b].uploadedAtMs!,
        ),
        ChapterOrder.number => switch ((numbers[a], numbers[b])) {
          (final x?, final y?) => x.compareTo(y),
          (_?, null) => -1,
          (null, _?) => 1,
          (null, null) => 0,
        },
        ChapterOrder.fetched => switch ((
          rows[a].addedAt > 0,
          rows[b].addedAt > 0,
        )) {
          (true, true) => rows[a].addedAt.compareTo(rows[b].addedAt),
          (true, false) => -1,
          (false, true) => 1,
          (false, false) => 0,
        },
        ChapterOrder.title => titles[a].compareTo(titles[b]),
        ChapterOrder.read => first(rows[a].wasRead, rows[b].wasRead),
        ChapterOrder.bookmarked => first(
          rows[a].bookmarked,
          rows[b].bookmarked,
        ),
        ChapterOrder.source => a.compareTo(b),
      };
      return result == 0
          ? a.compareTo(b)
          : descending
          ? -result
          : result;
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
  ChapterSearch(String query) : term = query.trim();

  final String term;
  late final int? number = positiveInteger(
    term.startsWith('#') ? term.substring(1) : term,
  );
  late final RegExp? pattern =
      term.isEmpty || (number != null && term.startsWith('#'))
      ? null
      : RegExp(RegExp.escape(term), caseSensitive: false, unicode: true);

  List<int>? _prepared;
  List<ChapterInfo>? _rows;
  List<int>? _matches;

  List<int> results(List<ChapterInfo> rows, List<int> prepared) {
    if (term.isEmpty) return prepared;
    if (identical(_prepared, prepared) && identical(_rows, rows)) {
      return _matches!;
    }
    _prepared = prepared;
    _rows = rows;
    final matcher = pattern;
    final ordinal = number;
    return _matches = [
      for (final i in prepared)
        if (i + 1 == ordinal || (matcher?.hasMatch(rows[i].title) ?? false)) i,
    ];
  }
}

List<int> searchChapters(
  List<ChapterInfo> rows,
  List<int> prepared,
  String query,
) => ChapterSearch(query).results(rows, prepared);

final class ChapterSelection extends ShelfSelection {
  /// Extend from the last picked item in the order currently on screen.
  void extend(List<int> visible, int target) {
    if (!active || contains(target)) {
      toggle(target);
      return;
    }
    final start = visible.indexOf(indices.last);
    final end = visible.indexOf(target);
    if (start < 0 || end < 0) return;
    final step = start < end ? 1 : -1;
    for (var i = start; i != end; i += step) {
      indices.add(visible[i]);
    }
    indices.add(target);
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
  return List.generate(count, (i) => first + i - 1, growable: false);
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
