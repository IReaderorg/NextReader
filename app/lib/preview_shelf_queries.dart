part of 'preview.dart';

/// Deterministic widget fixture. Real shelves query a single Rust snapshot.
mixin _PreviewShelfQueries on _PreviewShelf implements ShelfQueries {
  Map<int, Book> get _shelf;

  int _unread(Book book) =>
      book.unread ?? (book.finished ? 0 : book.count - book.chapter);

  bool _matches(Book book, ShelfRule rule) => switch (rule) {
    ShelfRule.unread => _unread(book) > 0,
    ShelfRule.finished => book.count > 0 && _unread(book) == 0,
    ShelfRule.completed => book.publicationStatus == 2,
    ShelfRule.downloaded => (book.downloaded ?? 0) > 0,
    ShelfRule.inProgress => _unread(book) > 0 && _unread(book) < book.count,
    ShelfRule.favorites => book.favorite,
    ShelfRule.started => book.started,
    ShelfRule.archived || ShelfRule.pinned => false,
  };

  @override
  Future<ShelfSnapshot> queryShelf(
    ShelfView view, {
    String? search,
    int limit = 64,
  }) async {
    RangeError.checkValueInInterval(limit, 1, 128, 'limit');
    final text = search?.trim().toLowerCase() ?? '';
    final rows = _shelf.values
        .where(
          (book) =>
              (text.isEmpty ||
                  book.title.toLowerCase().contains(text) ||
                  book.author.toLowerCase().contains(text)) &&
              view.filters.entries.every(
                (e) => _matches(book, e.key) == e.value,
              ),
        )
        .toList();
    rows.sort((a, b) {
      final order = switch (view.order) {
        ShelfOrder.title => a.title.toLowerCase().compareTo(
          b.title.toLowerCase(),
        ),
        ShelfOrder.lastRead => a.lastRead.compareTo(b.lastRead),
        ShelfOrder.dateAdded => a.id.compareTo(b.id),
        ShelfOrder.unread => _unread(a).compareTo(_unread(b)),
        ShelfOrder.total => a.count.compareTo(b.count),
        ShelfOrder.author => a.author.toLowerCase().compareTo(
          b.author.toLowerCase(),
        ),
        ShelfOrder.progress => a.fraction.compareTo(b.fraction),
        ShelfOrder.source => (a.sourceId ?? '').compareTo(b.sourceId ?? ''),
        ShelfOrder.dateFetched => a.fetchedAt.compareTo(b.fetchedAt),
        ShelfOrder.lastUpdated => a.lastUpdated.compareTo(b.lastUpdated),
      };
      if (order == 0) return a.id.compareTo(b.id);
      return view.ascending ? order : -order;
    });

    final tabs = <ShelfTab>[];
    final categorized = _members.values.expand((ids) => ids).toSet();
    List<Book> active = rows;
    var category = 0;
    void tab(int id, String name, bool Function(Book) matches) {
      final books = rows.where(matches);
      if (tabs.isEmpty || view.category == id) {
        category = id;
        active = books.toList();
      }
      tabs.add(ShelfTab(id: id, name: name, count: books.length));
    }

    Book? resume;
    if (search == null) {
      final smart = view.show(ShelfDisplay.smartCategories);
      if (view.show(ShelfDisplay.all) || (!smart && _collections.isEmpty)) {
        tab(
          0,
          '',
          (b) =>
              !view.show(ShelfDisplay.hideCategorized) ||
              !categorized.contains(b.id),
        );
      }
      if (smart) {
        for (final group in SmartCategory.values) {
          tab(
            group.id,
            '',
            (b) => group == SmartCategory.uncategorized
                ? !categorized.contains(b.id)
                : _matches(b, ShelfRule.values.byName(group.name)),
          );
        }
      }
      final groups = _collections.values.toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      for (final group in groups) {
        tab(
          group.id,
          group.name,
          (b) => _members[group.id]?.contains(b.id) ?? false,
        );
      }
      for (final book in active) {
        if (book.started &&
            !book.finished &&
            (resume == null || book.lastRead > resume.lastRead)) {
          resume = book;
        }
      }
    }
    return ShelfSnapshot(
      category: category,
      libraryCount: _shelf.length,
      tabs: tabs,
      ids: [for (final book in active) book.id],
      items: active.take(limit).toList(),
      resume: resume,
    );
  }

  @override
  Future<List<Book>> shelfPage(List<int> ids) async {
    RangeError.checkValueInInterval(ids.length, 1, 128, 'ids');
    return [for (final id in ids) _shelf[id] ?? (throw const StaleShelf())];
  }

  @override
  Future<Book?> randomBook() async => _shelf.values.firstOrNull;

  @override
  Future<ShelfFilingReview> reviewShelfFiling(
    List<int> ids, {
    bool unfile = false,
  }) async {
    if (!ids.every(_shelf.containsKey)) throw const StaleShelf();
    final memberships = {
      for (final group in _collections.values)
        group: ids
            .where((id) => _members[group.id]?.contains(id) ?? false)
            .length,
    };
    if (unfile) memberships.removeWhere((_, count) => count == 0);
    return (memberships: memberships, revision: _filingRevision(unfile));
  }
}
