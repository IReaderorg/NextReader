part of 'chapter_drawer.dart';

/// The first page belongs to the reader. Keep at most three more here,
/// including failed pages, and let one read finish before starting another.
class _DrawerPages {
  _DrawerPages(this.window, this.owner);

  final ChapterHeadingWindow window;
  final _ChapterDrawerState owner;
  // A sparse result may span hundreds of pages. Keep the one reviewed
  // result apart from the three viewport pages so scrolling never evicts it.
  Map<int, ChapterInfo>? hits;
  final _pages = <int, List<ChapterInfo>?>{};
  final _waiting = <BuildContext, int>{};
  bool _scheduled = false;
  bool _busy = false;
  bool stale = false;

  bool get _active =>
      identical(owner._pages, this) &&
      owner._open &&
      owner._pending == null &&
      !stale;

  int _start(int index) => index - index % ChapterHeadingWindow.pageSize;

  ChapterInfo? at(int index) {
    if (index < 0 || index >= window.total) return null;
    final hit = hits?[index];
    if (hit != null) return hit;
    final start = _start(index);
    final rows = start == 0 ? window.first.rows : _pages[start];
    return rows != null && index - start < rows.length
        ? rows[index - start]
        : null;
  }

  bool failed(int index) =>
      _pages.containsKey(_start(index)) && at(index) == null;

  void retry(int index) {
    if (!_active || !failed(index)) return;
    _pages.remove(_start(index));
    owner._pageChanged();
  }

  void watch(BuildContext context, int index) {
    _waiting[context] = _start(index);
    schedule();
  }

  void schedule() {
    if (_scheduled || _waiting.isEmpty) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      _waiting.removeWhere((context, _) => !context.mounted);
      if (_busy || !_active || hits != null) return;
      // Slivers lay out cached children beyond both edges. A cached row
      // may scroll into view without another build, so also run on scroll.
      for (final entry in _waiting.entries) {
        if (_pages.containsKey(entry.value)) continue;
        final box = entry.key.findRenderObject();
        if (box is! RenderBox || !box.attached || !box.hasSize) continue;
        final viewport = RenderAbstractViewport.maybeOf(box);
        if (viewport == null) continue;
        final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
        final bounds = viewport.paintBounds;
        if (top < bounds.bottom && top + box.size.height > bounds.top) {
          unawaited(_read(entry.value));
          break;
        }
      }
    });
  }

  Future<void> loadPage(int index, bool Function() current) async {
    final start = _start(index);
    final rows = await window.page(start, current: current);
    if (!current()) return;
    if (rows.length !=
        math.min(ChapterHeadingWindow.pageSize, window.total - start)) {
      throw ChapterFlagsIssue.stale;
    }
    _remember(start, rows);
  }

  void _remember(int start, List<ChapterInfo>? rows) {
    if (_pages.length == 3 && !_pages.containsKey(start)) {
      _pages.remove(_pages.keys.first);
    }
    _pages[start] = rows;
  }

  Future<void> _read(int start) async {
    _busy = true;
    final view = owner._target;
    final request = owner._request;
    bool current() =>
        _active && view == owner._target && request == owner._request;
    var changed = false;
    try {
      await loadPage(start, current);
    } catch (issue) {
      changed = issue == ChapterFlagsIssue.stale;
      if (!changed && current()) _remember(start, null);
    } finally {
      _busy = false;
    }
    if (!current()) {
      if (_active) {
        schedule();
        WidgetsBinding.instance.ensureVisualUpdate();
      }
      return;
    }
    if (changed) stale = true;
    owner._pageChanged();
  }
}
