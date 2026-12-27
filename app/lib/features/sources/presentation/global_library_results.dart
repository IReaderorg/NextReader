part of 'browse_page.dart';

/// One ordered local result set per query and shelf filter. The normal shelf
/// pager bounds work during a fling and checks returned IDs before display.
class _GlobalLibraryResults extends StatefulWidget {
  const _GlobalLibraryResults({
    required super.key,
    required this.query,
    required this.header,
    required this.rule,
    required this.settings,
    required this.onSources,
  });

  final String query;
  final Widget header;
  final ShelfRule? rule;
  final ReadingPreferences settings;
  final VoidCallback onSources;

  @override
  State<_GlobalLibraryResults> createState() => _GlobalLibraryResultsState();
}

class _GlobalLibraryResultsState extends State<_GlobalLibraryResults> {
  late final _downloads = DownloadScope.of(context);
  ShelfPages? _pages;
  bool _failed = false;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _pages?.dispose();
    super.dispose();
  }

  void _failure(Object _) {
    if (!mounted) return;
    _pages?.dispose();
    setState(() {
      _pages = null;
      _failed = true;
    });
  }

  Future<void> _load() async {
    final library = _downloads.library;
    final rule = widget.rule;
    try {
      final result = await library.queryShelf(
        ShelfView(filters: {?rule: true}),
        search: widget.query,
        limit: ShelfPages.size,
      );
      if (!mounted) return;
      setState(() {
        _pages = ShelfPages(result, load: library.shelfPage, failed: _failure);
      });
    } catch (error) {
      _failure(error);
    }
  }

  void _reload() {
    _pages?.dispose();
    setState(() {
      _pages = null;
      _failed = false;
    });
    unawaited(_load());
  }

  Future<void> _open(Book book) async {
    final pages = _pages;
    bool current() =>
        mounted &&
        identical(_pages, pages) &&
        ModalRoute.isCurrentOf(context) == true &&
        identical(DownloadScope.of(context), _downloads);
    if (_opening || pages == null || !current()) return;
    _opening = true;
    try {
      await openBookById(
        context,
        library: _downloads.library,
        id: book.id,
        current: current,
        open: (latest, active) => openLibraryBook(
          context,
          book: latest,
          library: _downloads.library,
          settings: widget.settings,
          stillCurrent: active,
        ),
      );
      if (current()) _reload();
    } finally {
      _opening = false;
    }
  }

  Widget _book(Book book) {
    final source = _downloads.registry.find(book.sourceId ?? '');
    final byline = [
      if (book.author.isNotEmpty) book.author,
      if (!widget.settings.incognito)
        if (book.isLocal)
          context.l10n.bookLocal
        else if (source != null && source.enabled && !source.source.adult)
          source.source.name,
    ];
    return BookTile(
      key: ValueKey(book.id),
      title: book.title,
      author: byline.join(' · '),
      layout: ShelfLayout.list,
      cover: BookCover.inTile(book: book, library: _downloads.library),
      onTap: () => unawaited(_open(book)),
    );
  }

  Widget _row(ShelfPages pages, int index) {
    final book = pages.at(index);
    if (book != null) return _book(book);
    return ValueListenableBuilder<List<Book>?>(
      key: ValueKey(pages.snapshot.ids[index]),
      valueListenable: pages.pendingPage(index),
      builder: (_, ready, _) => ready == null
          ? const SizedBox(
              height: 96,
              child: Center(child: LinearProgressIndicator()),
            )
          : _book(ready[index % ShelfPages.size]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final pages = _pages;
    final count = pages?.snapshot.ids.length;
    final Object library = _downloads.library;
    final settings = widget.settings;
    return BookViewport(
      layout: ShelfLayout.list,
      columns: 0,
      itemCount: count ?? 0,
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          widget.header,
          if (widget.rule == null &&
              settings.libraryModes.enabled &&
              library is LibraryMediaQueries &&
              SavedMediaShelf.available(context))
            LibraryMediaView(
              queries: library,
              registry: _downloads.registry,
              settings: settings,
              mode: LibraryMode.universal,
              style: settings.libraryModes.style(LibraryMode.universal),
              search: widget.query,
              showResume: false,
              onSources: widget.onSources,
              openItem: SavedMediaShelf.openItem,
            ),
          SectionHeader(s.books, count: count),
          if (_failed)
            SourceMessage(s.shelfLoadFailed, retry: _reload)
          else if (count == null)
            const LinearProgressIndicator()
          else if (count == 0)
            SourceMessage(s.noResultsFound, icon: Icons.search_off_rounded),
        ],
      ),
      itemBuilder: (_, index, _) => _row(pages!, index),
    );
  }
}
