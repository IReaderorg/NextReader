part of 'downloads_page.dart';

/// Completed jobs leave the queue. Keep this tab anchored to the same durable
/// offline counts and paged reads as the library, including partial books.
class _DownloadedBooks extends StatefulWidget {
  const _DownloadedBooks({
    super.key,
    required this.owner,
    required this.visible,
  });

  final _QueueWindow owner;
  final bool visible;

  @override
  State<_DownloadedBooks> createState() => _DownloadedBooksState();
}

class _DownloadedBooksState extends State<_DownloadedBooks> {
  final _filter = ShelfView(filters: const {ShelfRule.downloaded: true});
  StreamSubscription<void>? _changes;
  ShelfPages? _pages;
  bool _failed = false;
  bool _refreshing = false;
  bool _again = false;
  bool _opening = false;
  int _session = 0;

  @override
  void initState() {
    super.initState();
    _watch();
  }

  @override
  void didUpdateWidget(_DownloadedBooks oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.owner != oldWidget.owner ||
        widget.visible != oldWidget.visible) {
      _stop();
      _watch();
    }
  }

  void _watch() {
    if (!widget.visible) return;
    final queue = widget.owner.service.queue;
    var revision = queue.revision;
    _changes = queue.changes.listen((_) {
      if (revision == queue.revision) return;
      revision = queue.revision;
      unawaited(refresh());
    });
    unawaited(refresh());
  }

  void _stop() {
    _session++;
    unawaited(_changes?.cancel());
    _changes = null;
    _pages?.dispose();
    _pages = null;
    _failed = _again = _refreshing = _opening = false;
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  Future<void> refresh() async {
    if (!widget.visible) return;
    if (_refreshing) {
      _again = true;
      return;
    }
    final session = _session;
    final library = widget.owner.service.library;
    void failed(Object _) {
      if (!mounted || _session != session) return;
      // Retire the failed window before another pending page can start.
      _pages?.dispose();
      setState(() {
        _pages = null;
        _failed = true;
      });
    }

    _refreshing = true;
    try {
      do {
        _again = false;
        final ShelfSnapshot snapshot;
        try {
          snapshot = await library.queryShelf(
            _filter,
            search: '',
            limit: ShelfPages.size,
          );
        } catch (_) {
          if (!mounted || _session != session) return;
          if (_again) continue;
          rethrow;
        }
        if (!mounted || _session != session) return;
        // A newer refresh is waiting. Keep the loaded pages until its result
        // arrives instead of reloading the same viewport for an old snapshot.
        if (_again) continue;
        _pages?.dispose();
        setState(() {
          _failed = false;
          _pages = ShelfPages(
            snapshot,
            load: library.shelfPage,
            failed: failed,
          );
        });
      } while (_again);
    } catch (error) {
      failed(error);
    } finally {
      if (_session == session) _refreshing = false;
    }
  }

  Future<void> _open(Book shown) async {
    final session = _session;
    final window = _pages;
    final owner = widget.owner;
    final open = context
        .getInheritedWidgetOfExactType<DownloadScope>()
        ?.onOpenBook;
    bool current() =>
        mounted &&
        _session == session &&
        _pages != null &&
        widget.visible &&
        owner.current() &&
        context.getInheritedWidgetOfExactType<DownloadScope>()?.onOpenBook ==
            open;
    if (_opening || open == null || !current()) return;
    _opening = true;
    try {
      await openBookById(
        context,
        library: owner.service.library,
        id: shown.id,
        current: current,
        open: (book, stillCurrent) async {
          if (!mounted || !stillCurrent()) return;
          // An older lookup can finish after the latest downloaded shelf
          // removed this ID. A refresh of another book need not cancel a tap.
          if (!identical(window, _pages) &&
              _pages?.snapshot.ids.contains(shown.id) != true) {
            notify(context, context.l10n.downloadChanged);
            return;
          }
          if ((book.downloaded ?? 0) <= 0 ||
              book.title != shown.title ||
              book.sourceId != shown.sourceId ||
              book.author != shown.author) {
            notify(context, context.l10n.downloadChanged);
            await refresh();
            return;
          }
          await open(context, book);
        },
      );
    } finally {
      if (_session == session) _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final pages = _pages;
    if (!widget.visible) return const SizedBox.shrink();
    if (_failed) {
      return EmptyPanel(
        title: s.shelfLoadFailed,
        message: s.bookRetry,
        action: FilledButton(onPressed: refresh, child: Text(s.retry)),
      );
    }
    if (pages == null) return const Center(child: LoadingSpinner());
    if (pages.snapshot.ids.isEmpty) {
      return EmptyPanel(
        title: s.bookNoOffline,
        message: s.downloadEmptyHint,
        illustration: const Mira(pose: MiraPose.sleeping, size: 112),
      );
    }
    return RefreshIndicator(
      onRefresh: refresh,
      child: ListView.builder(
        key: const PageStorageKey('downloaded-books'),
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: pages.snapshot.ids.length,
        itemBuilder: (context, index) {
          final book = pages.at(index);
          if (book != null) return _row(book);
          return ValueListenableBuilder<List<Book>?>(
            valueListenable: pages.pendingPage(index),
            builder: (_, rows, _) => rows == null
                ? const SizedBox(height: Space.target)
                : _row(rows[index % ShelfPages.size]),
          );
        },
      ),
    );
  }

  Widget _row(Book book) => ListTile(
    key: ValueKey(book.id),
    leading: widget.owner.artwork
        ? ExcludeSemantics(
            child: BookCover(
              book: book,
              library: widget.owner.service.library,
              width: 36,
            ),
          )
        : null,
    title: MetadataLabel(book.title, maxLines: 2),
    subtitle: Text(
      context.l10n.bookOfflineStatus(book.downloaded ?? 0, book.count),
    ),
    trailing: const Icon(Icons.chevron_right_rounded),
    onTap: () => _open(book),
  );
}
