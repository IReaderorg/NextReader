import '../../library/domain/library.dart';

/// One review is shared by the listening drawer, playback and clip preview.
/// A playing chapter and its neighbours survive browsing distant clip groups.
final class ListeningCatalog {
  ListeningCatalog.complete(this._chapters);
  ListeningCatalog.window(ChapterHeadingWindow view)
    : _window = view,
      _chapters = view.first.rows;

  ChapterHeadingWindow? _window;
  List<ChapterInfo> _chapters;
  ChapterHeadingWindow? get window => _window;
  List<ChapterInfo> get chapters => _chapters;
  int get total => _window?.total ?? _chapters.length;

  static const _size = ChapterHeadingWindow.pageSize;
  final _pages = <int, List<ChapterInfo>>{};
  final _loading = <int, Future<List<ChapterInfo>>>{};
  Map<int, ChapterInfo> _playing = const {};
  (int, ChapterInfo)? _picked;

  ChapterInfo? heading(int index) {
    if (index < 0 || index >= total) return null;
    if (index < _chapters.length) return _chapters[index];
    final chosen = _picked;
    if (chosen != null && chosen.$1 == index) return chosen.$2;
    return _playing[index] ?? _pages[index ~/ _size]?[index % _size];
  }

  /// The drawer already has a reviewed row, possibly from a sparse search.
  void remember(int index, ChapterInfo row) {
    if (_window != null && index >= 0 && index < total) {
      _picked = (index, row);
    }
  }

  /// Record a chapter row that was just fetched and cached locally.
  void markAvailable(int index, ChapterInfo row) {
    if (index < 0 || index >= total || !row.available) return;
    if (index < _chapters.length) {
      final updated = List<ChapterInfo>.of(_chapters);
      updated[index] = row;
      _chapters = updated;
    }
    if (_window != null) {
      final page = index ~/ _size;
      final cached = _pages[page];
      if (cached != null) {
        final offset = index % _size;
        if (offset < cached.length) {
          final updated = List<ChapterInfo>.of(cached);
          updated[offset] = row;
          _pages[page] = updated;
        }
      }
      if (_playing.containsKey(index)) {
        _playing = {..._playing, index: row};
      }
      _picked = (index, row);
    }
  }

  void pin(int index) {
    if (_window == null || heading(index) == null) return;
    _playing = {for (var i = index - 1; i <= index + 1; i++) i: ?heading(i)};
    if (_picked?.$1 == index) _picked = null;
  }

  Future<ChapterInfo?> headingAt(
    int index, {
    required bool Function() current,
  }) async {
    if (!current() || index < 0 || index >= total) return null;
    final known = heading(index);
    final view = _window;
    if (known != null || view == null) return known;
    final page = index ~/ _size;
    final start = page * _size;
    // Sharing a read must not let one dismissed review cancel another.
    final read = _loading.putIfAbsent(page, () => view.page(start));
    try {
      final rows = await read;
      if (!current()) return null;
      if (!identical(view, _window)) return heading(index);
      if (rows.length != (total - start).clamp(1, _size)) {
        throw ChapterFlagsIssue.stale;
      }
      if (_pages.length == 3 && !_pages.containsKey(page)) {
        _pages.remove(_pages.keys.first);
      }
      _pages[page] = rows;
      return rows[index - start];
    } finally {
      if (identical(_loading[page], read)) {
        // The shared future has already been awaited above.
        final _ = _loading.remove(page);
      }
    }
  }

  Future<ChapterInfo?> around(
    int index, {
    required bool Function() current,
  }) async {
    final row = await headingAt(index, current: current);
    if (row == null || !row.available || _window == null) return row;
    for (final neighbour in [index - 1, index + 1]) {
      if (!current()) return null;
      if (neighbour >= 0 && neighbour < total && heading(neighbour) == null) {
        await headingAt(neighbour, current: current);
      }
    }
    return current() ? row : null;
  }

  /// Only a broad drawer search or an older host needs all the titles.
  Future<bool> expand({required bool Function() current}) async {
    final view = _window;
    if (view == null) return current();
    final full = await view.collect(current: current);
    if (!current()) return false;
    _chapters = full.rows;
    _window = null;
    _pages.clear();
    _playing = const {};
    _picked = null;
    return true;
  }
}
