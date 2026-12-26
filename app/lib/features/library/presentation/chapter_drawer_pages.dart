part of 'chapter_drawer.dart';

/// The first page belongs to the reader. Keep at most three more here,
/// including failed pages, and let one read finish before starting another.
class _DrawerPages {
  _DrawerPages(this.window, this.owner);

  final ChapterHeadingWindow window;
  final _ChapterDrawerState owner;
  final _pages = <int, List<ChapterInfo>?>{};
  final _waiting = <BuildContext, int>{};
  bool _scheduled = false;
  bool _busy = false;
  bool stale = false;

  bool get _active => identical(owner._pages, this) && owner._open &&
      owner._pending == null && !stale;

  int _start(int index) => index - index % ChapterHeadingWindow.pageSize;

  ChapterInfo? at(int index) {
    final start = _start(index);
    final rows = start == 0 ? window.first.rows : _pages[start];
    return rows?[index - start];
  }

  bool failed(int index) => _pages.containsKey(_start(index)) && at(index) == null;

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
      if (_busy || !_active) return;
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

  Future<void> _read(int start) async {
    _busy = true;
    final view = owner._target;
    bool current() => _active && view == owner._target;
    List<ChapterInfo>? rows;
    var changed = false;
    try {
      rows = await window.page(start, current: current);
      if (rows.length != math.min(ChapterHeadingWindow.pageSize, window.total - start)) {
        throw ChapterFlagsIssue.stale;
      }
    } catch (issue) {
      rows = null;
      changed = issue == ChapterFlagsIssue.stale;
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
    if (changed) {
      stale = true;
    } else {
      if (_pages.length == 3) _pages.remove(_pages.keys.first);
      _pages[start] = rows;
    }
    owner._pageChanged();
  }
}
