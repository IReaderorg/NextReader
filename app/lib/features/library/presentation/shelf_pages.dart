import 'dart:async';

import '../domain/library.dart';
import '../domain/shelf/shelf_queries.dart';

/// A viewport owns one ordered ID snapshot. A fling can visit many indices
/// in one frame, so schedule only the latest missing pages after layout.
final class ShelfPages {
  ShelfPages(
    this.snapshot, {
    required this.load,
    required this.changed,
    required this.failed,
  });

  static const size = 64;
  static const _retain = 4;
  final ShelfSnapshot snapshot;
  final Future<List<Book>> Function(List<int>) load;
  final void Function() changed;
  final void Function(Object) failed;
  final _pages = <int, List<Book>>{};
  final _pending = <int>{};
  final _running = <int>{};
  bool _queued = false;
  bool _disposed = false;

  Book? at(int index) {
    if (index < snapshot.items.length) return snapshot.items[index];
    final start = index ~/ size * size;
    final page = _pages.remove(start);
    if (page != null) {
      _pages[start] = page;
      return page[index - start];
    }
    if (!_disposed && !_running.contains(start) && _pending.add(start)) {
      if (_pending.length > _retain) _pending.remove(_pending.first);
      if (!_queued) {
        _queued = true;
        scheduleMicrotask(_drain);
      }
    }
    return null;
  }

  void _drain() {
    _queued = false;
    while (!_disposed && _pending.isNotEmpty && _running.length < 2) {
      final start = _pending.last;
      _pending.remove(start);
      _running.add(start);
      unawaited(_load(start));
    }
  }

  Future<void> _load(int start) async {
    final ids = snapshot.ids;
    final requested = ids.sublist(
      start,
      (start + size).clamp(start, ids.length),
    );
    try {
      final result = await load(requested);
      if (_disposed) return;
      if (result.length != requested.length) throw const StaleShelf();
      _pages[start] = result;
      if (_pages.length > _retain) _pages.remove(_pages.keys.first);
      changed();
    } catch (error) {
      if (!_disposed) failed(error);
    } finally {
      _running.remove(start);
      _drain();
    }
  }

  void dispose() {
    _disposed = true;
    _pending.clear();
    _pages.clear();
  }
}
