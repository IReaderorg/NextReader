part of 'source_library.dart';

/// Hold the installed source that produced this screen. A library lookup
/// neither refetches a catalog nor grants permission to fetch a chapter.
final class CatalogVisit {
  CatalogVisit._(this._service, this._entry, this._book);
  final SourceLibrary _service;
  final InstalledSource _entry;
  final RemoteBook _book;
  Source get source => _entry.source;

  // Long-press can check an existing link before any network request.
  // Keep the reviewed catalog (or failure) until the user chooses retry.
  late final Future<BookDetails> details = _fetch();

  Future<BookDetails> _fetch() async {
    _service._recheck(_entry, source.base);
    final details = await _service.catalog.details(source, _book);
    _service._recheck(_entry, source.base);
    if (details.book.url != _book.url) {
      throw const SourceFailure(
        SourceIssue.changed,
        operation: SourceOperation.catalog,
      );
    }
    return details;
  }

  Future<CatalogLink?> lookup({Uri? chapterUrl}) async {
    _service._recheck(_entry, source.base);
    final link = await _service.library.linkedCatalog(
      source.id,
      _book.url,
      chapterUrl: chapterUrl,
    );
    _service._recheck(_entry, link == null ? source.base : _book.url);
    return link;
  }

  /// A removed, reassigned or restored link needs a fresh action, even when
  /// its address is unchanged. Read progress can change under the same link.
  Future<CatalogLink?> confirm(CatalogLink? shown, {Uri? chapterUrl}) async {
    final current = await lookup(chapterUrl: chapterUrl);
    if (shown?.book.id != current?.book.id ||
        shown?.revision != current?.revision) {
      throw const SourceFailure(
        SourceIssue.changed,
        operation: SourceOperation.catalog,
      );
    }
    // A cached mapping may predate another session's migration.
    if (current != null && current.ordinal != null) {
      _service.forget(current.book.id);
    }
    return current;
  }

  Future<String> preview(RemoteChapter chapter) async {
    _service._recheck(_entry, source.base);
    final text = await _service.catalog.read(source, chapter);
    _service._recheck(_entry, source.base);
    return text;
  }
}

extension SourceCatalogVisit on SourceLibrary {
  Future<CatalogVisit> visitCatalog(BookMatch match) async {
    await registry.load();
    final entry = _installation(match.source, match.source.base);
    return CatalogVisit._(this, entry, match.book);
  }
}
