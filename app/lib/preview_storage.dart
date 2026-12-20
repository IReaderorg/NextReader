part of 'preview.dart';

/// In-memory widget fixtures only. No engine paths or stored profiles.
typedef _FixtureCopy = ({int id, int index, Chapter chapter, bool read});

mixin _PreviewStorage on _PreviewShelfQueries implements StorageCleanup {
  Map<int, LinkedBook> get _links;
  int _cleanupSerial = 0;
  StoragePreview? _approval;
  List<_FixtureCopy> _approved = const [];

  Iterable<_FixtureCopy> _copies(int id) sync* {
    final link = _links[id];
    if (link == null) return;
    for (final index in link.byIndex.keys) {
      final chapter = _text[id]![index];
      if (chapter.text.isNotEmpty) {
        yield (
          id: id,
          index: index,
          chapter: chapter,
          read: _read.contains((id, index)),
        );
      }
    }
  }

  @override
  Future<StoragePage> storagePage({String? cursor, int limit = 128}) async {
    final start = cursor == null ? 0 : int.parse(cursor);
    final rows = <StorageItem>[
      for (final book in _shelf.values)
        (
          book: book,
          linked: _links.containsKey(book.id),
          offline: book.downloaded ?? book.count,
          removable: _copies(book.id).length,
          readRemovable: _copies(book.id).where((copy) => copy.read).length,
        ),
    ]..sort((a, b) => b.offline.compareTo(a.offline));
    return (
      books: rows.length,
      chapters: rows.fold<int>(0, (n, row) => n + row.book.count),
      linked: _links.length,
      offline: rows.fold<int>(0, (n, row) => n + row.offline),
      reclaimable: rows.fold<int>(0, (n, row) => n + row.readRemovable),
      protectedChapters: rows.fold<int>(
        0,
        (n, row) => n + row.offline - row.removable,
      ),
      items: rows.skip(start).take(limit).toList(growable: false),
      nextCursor: start + limit < rows.length
          ? (start + limit).toString()
          : null,
    );
  }

  @override
  Future<StoragePreview> storagePreview({
    int? bookId,
    required bool onlyReadChapters,
  }) async {
    _approved = [
      for (final id in _links.keys)
        if (bookId == null || id == bookId)
          for (final copy in _copies(id))
            if (!onlyReadChapters || copy.read) copy,
    ];
    return _approval = (
      bookId: bookId,
      onlyReadChapters: onlyReadChapters,
      bookTitle: _shelf[bookId]?.title,
      books: _approved.map((copy) => copy.id).toSet().length,
      chapters: _approved.length,
      previewId: (++_cleanupSerial).toString(),
    );
  }

  @override
  Future<int> storageCleanup(StoragePreview preview) async {
    final current = _links.keys.expand(_copies).toSet();
    if (preview != _approval || !current.containsAll(_approved)) {
      throw const DownloadException(DownloadIssue.stale);
    }
    _approval = null;
    for (final copy in _approved) {
      _text[copy.id]![copy.index] = (title: copy.chapter.title, text: '');
    }
    for (final id in _approved.map((copy) => copy.id).toSet()) {
      _update(id);
    }
    return _approved.length;
  }
}
