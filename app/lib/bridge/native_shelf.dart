part of 'native_library.dart';

mixin _NativeShelf
    implements
        ShelfMutations,
        ShelfQueries,
        ShelfAuthorQueries,
        BookOrganizer,
        LibraryMediaQueries {
  Future<String> get _db;
  Book _book(wire.BookSummary row);

  @override
  Future<LibraryMediaPage> queryLibraryMedia({
    required String mode,
    required String search,
    int? before,
    int limit = 24,
  }) async {
    final page = await api.wasmLibraryMedia(
      db: await _db,
      mode: mode,
      search: search,
      before: before,
      limit: limit,
    );
    LibraryMediaItem item(wire.WasmLibraryMediaItem row) => (
      media: mapSavedMedia(row.media),
      artwork: row.artwork,
      progress: row.progress,
      positionTitle: row.positionTitle,
      nextTitle: row.nextTitle,
    );
    final resume = page.resume;
    return (
      items: List<LibraryMediaItem>.unmodifiable(page.items.map(item)),
      hasMore: page.hasMore,
      resume: resume == null ? null : item(resume),
    );
  }

  @override
  Future<({bool archived, bool pinned})> bookOrganization(int bookId) async {
    final state = await api.bookOrganization(db: await _db, bookId: bookId);
    if (state.bookId != bookId) throw StateError('Unexpected book identity');
    return (archived: state.archived, pinned: state.pinned);
  }

  @override
  Future<void> organizeBooks(
    List<int> bookIds, {
    bool? archived,
    bool? pinned,
  }) async => api.organizeBooks(
    db: await _db,
    bookIds: bookIds,
    archived: archived,
    pinned: pinned,
  );

  @override
  Future<ShelfSnapshot> queryShelf(
    ShelfView view, {
    String? search,
    int limit = 64,
  }) async {
    final data = await api.shelfQuery(
      db: await _db,
      query: wire.ShelfQuery(
        order: wire.ShelfOrder.values.byName(view.order.name),
        ascending: view.ascending,
        filters: [
          for (final filter in view.filters.entries)
            wire.ShelfConstraint(
              filter: wire.ShelfFilter.values.byName(filter.key.name),
              include: filter.value,
            ),
        ],
        category: view.category,
        search: search,
        showAll: view.show(ShelfDisplay.all),
        showSmart: view.show(ShelfDisplay.smartCategories),
        hideCategorized: view.show(ShelfDisplay.hideCategorized),
        limit: limit,
      ),
    );
    return _shelfSnapshot(data);
  }

  @override
  Future<ShelfSnapshot?> booksByAuthor(Book original, {int limit = 64}) =>
      _withSnapshot<ShelfSnapshot?>(() async {
        final Future<wire.ShelfSnapshot?> request = api.shelfByAuthor(
          db: await _db,
          bookId: original.id,
          author: original.author,
          archived: original.archived,
          limit: limit,
        );
        final data = await request;
        return data == null ? null : _shelfSnapshot(data);
      });

  ShelfSnapshot _shelfSnapshot(wire.ShelfSnapshot data) {
    final resume = data.resume;
    return ShelfSnapshot(
      category: data.category,
      libraryCount: data.libraryCount,
      tabs: [
        for (final tab in data.tabs)
          ShelfTab(id: tab.id, name: tab.name, count: tab.count),
      ],
      ids: data.ids,
      items: data.items.map(_book).toList(growable: false),
      resume: resume == null ? null : _book(resume),
    );
  }

  @override
  Future<List<Book>> shelfPage(List<int> ids) => _withSnapshot(() async {
    final rows = await api.shelfPage(db: await _db, ids: ids);
    return rows.map(_book).toList(growable: false);
  });

  @override
  Future<Book?> randomBook() async {
    final book = await api.shelfRandom(db: await _db);
    return book == null ? null : _book(book);
  }

  @override
  Future<ShelfFilingReview> reviewShelfFiling(
    List<int> ids, {
    bool unfile = false,
  }) => _withSnapshot(() async {
    final review = await api.reviewShelfFiling(
      db: await _db,
      bookIds: ids,
      purpose: unfile ? wire.FilingPurpose.unfile : wire.FilingPurpose.change,
    );
    return (
      revision: review.revision,
      memberships: {
        for (final row in review.categories)
          Collection(row.id, row.name): row.memberCount,
      },
    );
  });

  Future<T> _withSnapshot<T>(Future<T> Function() run) async {
    try {
      return await run();
    } catch (error, stack) {
      if (error.toString() != 'shelf.stale') rethrow;
      Error.throwWithStackTrace(StaleShelf(error), stack);
    }
  }

  @override
  Future<String?> markShelfRead(List<int> bookIds, bool read) async =>
      api.markShelfRead(db: await _db, bookIds: bookIds, read: read);
  @override
  Future<bool> restoreShelfRead(String undo) async =>
      api.restoreShelfRead(db: await _db, token: undo);
  @override
  Future<void> changeShelfCategories(
    List<int> bookIds,
    List<int> added,
    List<int> removed, {
    required String revision,
  }) => _withSnapshot(
    () async => api.changeShelfCategoriesChecked(
      db: await _db,
      bookIds: bookIds,
      added: added,
      removed: removed,
      revision: revision,
    ),
  );
  @override
  Future<void> unfileShelf(List<int> bookIds, {required String revision}) =>
      _withSnapshot(
        () async => api.unfileShelfChecked(
          db: await _db,
          bookIds: bookIds,
          revision: revision,
        ),
      );
}
