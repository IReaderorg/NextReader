import 'dart:async';

import 'package:flutter/foundation.dart';

import '../domain/library.dart';
import '../domain/shelf/shelf_queries.dart';

final class _PageArrival extends ValueNotifier<List<Book>?> {
  _PageArrival() : super(null);
  bool get visible => hasListeners;
}

/// A detached, read-only view of the last visible pages. It cannot issue
/// requests or retain callbacks from a previous LibraryShelfState.
class ShelfWindow {
  ShelfWindow._(this.snapshot, this._pages);

  final ShelfSnapshot snapshot;
  final Map<int, List<Book>> _pages;

  Book? at(int index) {
    if (index < snapshot.items.length) return snapshot.items[index];
    final start = index ~/ ShelfPages.size * ShelfPages.size;
    return _pages[start]?[index - start];
  }
}

/// A viewport owns one ordered ID snapshot. A fling can visit many indices
/// in one frame, so schedule only the latest missing pages after layout.
final class ShelfPages extends ShelfWindow {
  ShelfPages(
    ShelfSnapshot snapshot, {
    required this.load,
    this.changed,
    required this.failed,
  }) : super._(snapshot, {});

  static const size = 64;
  static const _retain = 4;
  final Future<List<Book>> Function(List<int>) load;
  final void Function()? changed;
  final void Function(Object) failed;
  final _pending = <int>{};
  final _running = <int>{};
  final _waiting = <int, _PageArrival>{};
  int? _recent;
  bool _queued = false;
  bool _disposed = false;

  ShelfWindow freeze() => ShelfWindow._(snapshot, Map.of(_pages));

  /// Only placeholders for this page need rebuilding when it arrives.
  /// All rows share a single notification, released after delivery.
  ValueListenable<List<Book>?> pendingPage(int index) {
    final start = index ~/ size * size;
    return _waiting[start] ??= _PageArrival();
  }

  @override
  Book? at(int index) {
    if (index < snapshot.items.length) return snapshot.items[index];
    final start = index ~/ size * size;
    final page = _pages[start];
    if (page != null) {
      if (_recent != start) {
        _recent = start;
        _pages.remove(start);
        _pages[start] = page;
      }
      return page[index - start];
    }
    if (!_disposed && !_running.contains(start) && _pending.add(start)) {
      if (_pending.length > _retain) _trimPending();
      if (!_queued) {
        _queued = true;
        scheduleMicrotask(_drain);
      }
    }
    return null;
  }

  void _trimPending() {
    // Drop pages skipped by a fling, never a placeholder still on screen.
    final old = _pending.take(_pending.length - _retain).toList();
    for (final start in old) {
      if (_waiting[start]?.visible == true) continue;
      _pending.remove(start);
      _waiting.remove(start)?.dispose();
    }
  }

  void _drain() {
    _queued = false;
    if (_pending.length > _retain) _trimPending();
    while (!_disposed && _pending.isNotEmpty && _running.length < 2) {
      final start = _pending.last;
      _pending.remove(start);
      if (_discardDetached(start)) continue;
      _running.add(start);
      unawaited(_load(start));
    }
  }

  // Layout has finished before the first drain. A page whose placeholders
  // have all detached no longer needs a read or a slot in the return window.
  bool _discardDetached(int start) {
    final arrival = _waiting[start];
    if (arrival == null || arrival.visible) return false;
    _waiting.remove(start);
    arrival.dispose();
    return true;
  }

  Future<void> _load(int start) async {
    final ids = snapshot.ids;
    final requested = ids.sublist(
      start,
      (start + size).clamp(start, ids.length),
    );
    try {
      final result = await load(requested);
      if (_disposed || _discardDetached(start)) return;
      if (result.length != requested.length) throw const StaleShelf();
      for (var i = 0; i < result.length; i++) {
        if (result[i].id != requested[i]) throw const StaleShelf();
      }
      _pages[start] = result;
      _recent = start;
      if (_pages.length > _retain) _pages.remove(_pages.keys.first);
      _waiting.remove(start)?.value = result;
      changed?.call();
    } catch (error) {
      if (!_disposed && !_discardDetached(start)) failed(error);
    } finally {
      _running.remove(start);
      _drain();
    }
  }

  void dispose() {
    _disposed = true;
    _pending.clear();
    for (final signal in _waiting.values) {
      signal.dispose();
    }
    _waiting.clear();
    _pages.clear();
  }
}
