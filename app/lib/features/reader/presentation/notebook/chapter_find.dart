part of 'notebook.dart';

/// Keep one page of offsets. Older pages are recalled by cursor, without
/// retaining the engine's excerpts or searching the chapter in the UI.
class ChapterFind extends ChangeNotifier {
  ChapterFind({
    required Notebook notebook,
    required this.bookId,
    required this.index,
    required this.original,
    required this.title,
    required this.current,
  }) : notebook = notebook,
       prepared = false,
       _lookup = ((query, from, limit) => notebook.searchText(
         bookId,
         query,
         index: index,
         from: from,
         limit: limit,
       ));

  /// [original] is the displayed translation. The caller binds [lookup] to
  /// that exact saved revision, never the underlying chapter's text index.
  ChapterFind.saved({
    required this.bookId,
    required this.index,
    required this.original,
    required this.title,
    required this.current,
    required this._lookup,
  }) : notebook = null,
       prepared = false;

  /// This lookup scans just the displayed string. Its sole chapter is zero
  /// with an empty title, while the reader still owns the actual chapter.
  ChapterFind.prepared({
    required this.bookId,
    required this.index,
    required this.original,
    required this.title,
    required this.current,
    required Future<TextResults> Function(String query, int from, int limit)
    lookup,
  }) : notebook = null,
       prepared = true,
       _lookup = ((query, from, limit) =>
           lookup(query, from?.offset ?? 0, limit));

  static bool canSearchPrepared(String text) {
    const bytes = 2 * 1024 * 1024;
    if (text.isEmpty || text.length > bytes) return false;
    // At most three UTF-8 bytes per UTF-16 unit. Most chapters therefore
    // need no encoded copy just to open the field.
    return text.length <= bytes ~/ 3
        ? !text.contains('\u0000')
        : _within(text, bytes);
  }

  final Notebook? notebook;
  final bool prepared;
  bool get temporary => notebook == null;
  final Future<TextResults> Function(String, SearchCursor?, int) _lookup;
  final int bookId, index;
  final String original, title;
  final bool Function() current;

  static const _limit = 50;
  final _pages = <({SearchCursor? from, int base})>[];
  List<TextRange> _hits = const [];
  int _revision = 0, _page = 0, _position = 0, _total = 0;
  String _query = '';
  TextRange? _selection;
  TextRange? _stepFrom;
  bool _preview = false;
  Timer? _timer;
  Timer? _countDelay;
  SearchCursor? _next;
  _NoteIssue? _issue;
  bool _disposed = false, _loading = false, _changed = false;
  ({int page, bool last, int? position})? _failed;

  TextRange? get match => _changed || _hits.isEmpty ? null : _hits[_position];
  String get query => _query;
  bool get previewingSelection => _preview;
  int get number => match == null ? 0 : _pages[_page].base + _position + 1;
  int get total => _total;
  bool get more => _next != null;
  bool get loading => _loading || _timer != null;
  bool get canJump =>
      !loading &&
      !more &&
      _issue == null &&
      _total > 1 &&
      match != null &&
      _active;
  String? error(AppStrings s) {
    if (prepared && _issue == _NoteIssue.search) {
      return s.readerFindCleanedUnavailable;
    }
    if (temporary && !prepared) {
      if (_issue == _NoteIssue.upgrade) return s.savedTranslationUpgrade;
      if (_changed) return s.sharingChanged;
    }
    return _changed ? s.noteChanged : _issue?.message(s);
  }

  bool get empty =>
      _query.isNotEmpty &&
      !loading &&
      !_changed &&
      _issue == null &&
      !more &&
      _total == 0;

  bool get _active => !_disposed && current();

  void change(String text, {int? selectionStart}) {
    if (!_active) return;
    final query = text.trim();
    if (_query == query) return;
    _query = query;
    _reset();
    _selection = null;
    if (_query.isNotEmpty) {
      if (!_within(_query, 256)) {
        _issue = _NoteIssue.query;
      } else if (selectionStart != null) {
        final start = selectionStart + text.length - text.trimLeft().length;
        _preview = true;
        _selection = TextRange(start: start, end: start + query.length);
        _request(0);
        return;
      } else {
        _timer = Timer(const Duration(milliseconds: 240), () => _request(0));
      }
    }
    notifyListeners();
  }

  void _reset() {
    _revision++;
    _timer?.cancel();
    _timer = null;
    _countDelay?.cancel();
    _loading = _changed = false;
    _next = null;
    _issue = null;
    _failed = null;
    _stepFrom = null;
    _pages.clear();
    _hits = const [];
    _page = _position = _total = 0;
  }

  void acceptPosition() {
    _selection = null;
    _stepFrom = null;
    _preview = false;
  }

  void jumpTo(int number) {
    if (!canJump || number < 1 || number > _total || number == this.number) {
      return;
    }
    // Byte-limited batches need not contain 50 matches. Find the last
    // retained cursor whose first match is at or before this ordinal.
    final target = number - 1;
    var low = 0, high = _pages.length;
    while (high - low > 1) {
      final mid = (low + high) ~/ 2;
      if (_pages[mid].base <= target) {
        low = mid;
      } else {
        high = mid;
      }
    }
    if (_preview) _stepFrom = match;
    _request(low, position: target - _pages[low].base);
  }

  void step(bool forward) {
    if (!_active || _loading || _query.isEmpty || _issue == _NoteIssue.query) {
      return;
    }
    if (_issue != null || _changed) {
      retry();
      return;
    }
    if (_timer != null || _hits.isEmpty) {
      if (loading || more) _request(0);
      return;
    }
    if (_preview) _stepFrom = match;
    final position = _position + (forward ? 1 : -1);
    if (position >= 0 && position < _hits.length) {
      _select(_page, _hits, position);
      notifyListeners();
    } else if (forward) {
      _request(_page + 1 < _pages.length || more ? _page + 1 : 0);
    } else if (_page > 0 || !more) {
      _request(_page > 0 ? _page - 1 : _pages.length - 1, last: true);
    }
  }

  void retry() {
    if (!_active || _loading || _query.isEmpty || _issue == _NoteIssue.query) {
      return;
    }
    final failed = _failed;
    if (failed != null) {
      _request(failed.page, last: failed.last, position: failed.position);
    } else {
      _reset();
      _request(0);
    }
  }

  void _select(int page, List<TextRange> hits, int position) {
    final range = hits[position];
    final target = NotebookTarget.search(bookId, (
      index: index,
      title: title,
      start: range.start,
      end: range.end,
      excerpt: '',
    ), _query);
    if (target.resolve(original, bookId: bookId, index: index) == null) {
      _changed = true;
      return;
    }
    // A failed request or wrapping to the same sole hit is not a new place.
    if (_stepFrom != null && _stepFrom != range) acceptPosition();
    _page = page;
    _hits = hits;
    _position = position;
  }

  void _request(int page, {bool last = false, int? position}) {
    _countDelay?.cancel();
    _timer?.cancel();
    _timer = null;
    if (!_active || _loading) return;
    if (page == _page && _hits.isNotEmpty) {
      _select(page, _hits, position ?? (last ? _hits.length - 1 : 0));
      notifyListeners();
      return;
    }
    _failed = null;
    _issue = null;
    _loading = true;
    final revision = ++_revision;
    notifyListeners();
    unawaited(_read(revision, page, last, position: position));
  }

  Future<void> _read(
    int revision,
    int page,
    bool last, {
    bool counting = false,
    int? position,
  }) async {
    bool live() => revision == _revision && _active;
    if (!live()) return;
    final append = page == _pages.length;
    final seed = append && page == 0 && !counting ? _selection : null;
    var from = append ? _next : _pages[page].from;
    try {
      // The scanner may return an empty byte-limited batch. Yield control
      // after eight passes even when a chapter has very few matches.
      for (var pass = 0; pass < 8 && live(); pass++) {
        final result = await _lookup(_query, from, _limit);
        if (!live()) return;
        final next = result.next;
        final chapter = prepared ? 0 : index;
        if (next != null &&
            (next.chapter != chapter ||
                next.offset <= (from?.offset ?? 0) ||
                prepared && next.offset > original.length)) {
          throw const FormatException();
        }
        if (prepared && result.hits.length > _limit) {
          throw const FormatException();
        }
        if (result.hits.isEmpty) {
          if (!append) {
            _changed = true;
            return;
          }
          _next = next;
          if (next == null) {
            if (counting || seed != null) return;
            if (_pages.length == 1) {
              _select(0, _hits, 0);
            } else if (_pages.length > 1) {
              _loading = false;
              _request(0);
            }
            return;
          }
          from = next;
          continue;
        }
        final hits = <TextRange>[];
        for (final hit in result.hits.take(_limit)) {
          if (hit.index != chapter ||
              hit.title != (prepared ? '' : title) ||
              prepared && hit.start < (from?.offset ?? 0) ||
              hit.start < 0 ||
              hit.end <= hit.start ||
              hit.end > original.length ||
              hits.isNotEmpty && hit.start <= hits.last.start) {
            _changed = true;
            return;
          }
          hits.add(TextRange(start: hit.start, end: hit.end));
        }
        if (append) {
          _pages.add((base: _total, from: from));
          _total += hits.length;
          _next = next;
        } else {
          final end = page + 1 < _pages.length ? _pages[page + 1].base : _total;
          if (_pages[page].base + hits.length != end) {
            _changed = true;
            return;
          }
        }
        if (seed != null) {
          // Keep the first engine hit as the fallback. Use the same bounded
          // cursor scan to prefer the selection, without jumping between hits.
          final selected = hits.indexOf(seed);
          if (selected >= 0 || page == 0) {
            _select(page, hits, selected < 0 ? 0 : selected);
          }
          if (!_changed &&
              next != null &&
              hits.last.start < seed.start &&
              pass < 7 &&
              _pages.length < 4) {
            from = next;
            page++;
            continue;
          }
        } else if (!counting) {
          _select(page, hits, position ?? (last ? hits.length - 1 : 0));
        }
        // Counting ahead would repeatedly transfer or validate a whole
        // displayed edition. Page those searches only on demand.
        if (notebook != null &&
            append &&
            !_changed &&
            next != null &&
            _pages.length < 8) {
          _countDelay = Timer(const Duration(milliseconds: 350), () {
            if (live() && !_loading) {
              unawaited(_read(revision, _pages.length, false, counting: true));
            }
          });
        }
        return;
      }
    } catch (error) {
      if (!live() || counting) return;
      // Revoke earlier hits even when a selection scan had a first match.
      // A retry must go back through the same revision-bound lookup.
      if (notebook == null && error is SavedTranslationIndexIssue) {
        _changed = true;
        if (error == SavedTranslationIndexIssue.upgrade) {
          _issue = _NoteIssue.upgrade;
        }
        return;
      }
      if (seed != null && _hits.isNotEmpty) return;
      _issue = _NoteIssue.search;
      _failed = (page: page, last: last, position: position);
    } finally {
      if (revision == _revision) {
        _loading = false;
        if (_active) notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _reset();
    super.dispose();
  }
}
