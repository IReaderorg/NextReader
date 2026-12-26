import '../../library/domain/library.dart' show Chapter, ChapterImages;
import '../../library/domain/notebook.dart' show PreparedOffsets;

typedef ReaderSection = ({
  int index,
  Chapter original,
  Chapter prepared,
  PreparedOffsets? highlightOffsets,
  ChapterImages? images,
});

/// A contiguous forward stream of local chapters, anchored where the user
/// entered the book. Loading text never advances a reader's saved position.
final class ChapterStream {
  ChapterStream({
    required ReaderSection anchor,
    required this.count,
    required this._available,
    required this._read,
  }) : first = anchor.index,
       _last = anchor.index {
    if (first < 0 || first >= count) {
      throw RangeError.range(first, 0, count - 1);
    }
    _remember(anchor);
  }

  static const maxResident = 8;
  static const _maxTextUnits = 4 * 1024 * 1024;
  int _textUnits = 0;
  final int first, count;
  final bool Function(int) _available;
  final Future<ReaderSection> Function(int) _read;
  final _recent = <int, ReaderSection>{};
  final _reads = <int, Future<ReaderSection>>{};
  final _lanes = [Future<void>.value(), Future<void>.value()];
  int _nextLane = 0;
  bool _disposed = false, _loading = false, _blocked = false;
  int _last;
  int get last => _last;
  int get resident => _recent.length;
  bool get loading => _loading;
  bool get hasMore => !_disposed && !_blocked && last + 1 < count;
  ReaderSection? cached(int index) => _recent[index];

  int _units(ReaderSection section) {
    final raw = section.original.text;
    final edited = section.prepared.text;
    final illustrations = section.images;
    var units = raw.length + (identical(raw, edited) ? 0 : edited.length);
    if (illustrations != null) {
      for (final image in illustrations.items) {
        units += image.alt?.length ?? 0;
      }
    }
    return units;
  }

  void _evict(int index) {
    final removed = _recent.remove(index);
    if (removed != null) _textUnits -= _units(removed);
  }

  void _remember(ReaderSection part) {
    _evict(part.index);
    _recent[part.index] = part;
    _textUnits += _units(part);
    // Keep the newest complete section even if it alone exceeds the budget.
    while (_recent.length > maxResident ||
        (_recent.length > 1 && _textUnits > _maxTextUnits)) {
      _evict(_recent.keys.first);
    }
  }

  // Share two local read slots between prefetch and backward seeks. A failed
  // operation still releases its slot. Its own caller receives the error.
  Future<ReaderSection> _schedule(int index) {
    final lane = _nextLane++ % _lanes.length;
    final next = _lanes[lane].then((_) => _load(index));
    _lanes[lane] = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<ReaderSection> _load(int index) async {
    if (_disposed || !_available(index)) {
      throw StateError('Chapter unavailable.');
    }
    final part = await _read(index);
    final illustrated = part.images?.items.isNotEmpty == true;
    if (_disposed ||
        part.index != index ||
        (!illustrated &&
            (part.original.text.trim().isEmpty ||
                part.prepared.text.trim().isEmpty))) {
      throw StateError('Cannot append this chapter.');
    }
    _remember(part);
    return part;
  }

  /// When scrolling back, retain text only for mounted rows and a small cache.
  Future<ReaderSection> recall(int index) async {
    if (_disposed || index < first || index > last) {
      throw RangeError.value(index);
    }
    final ready = cached(index);
    if (ready != null) return ready;
    return _reads.putIfAbsent(
      index,
      () => _schedule(index).whenComplete(() {
        _reads.remove(index);
      }),
    );
  }

  Future<void> append() async {
    if (!hasMore || _loading) return;
    _loading = true;
    final end = (_last + (_last == first ? 2 : 3)).clamp(first, count - 1);
    try {
      while (!_disposed && _last < end) {
        final next = await _schedule(_last + 1);
        if (!_disposed) _last = next.index;
      }
    } on Object {
      // Missing or failed content is a boundary. Never skip a gap or implicitly
      // retry it over a source, even when a later chapter is available.
      _blocked = true;
    } finally {
      _loading = false;
    }
  }

  void dispose() {
    _disposed = true;
    _recent.clear();
    _textUnits = 0;
    _reads.clear();
  }
}
