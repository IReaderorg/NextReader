part of 'reader_page.dart';

/// Hold one display-only chapter while the reader owns the foreground.
/// The engine checks its identity and loads private data only on explicit entry.
extension _OfflinePreload on _ReaderPageState {
  void _clearOfflinePreload() {
    _preloadTicket = null;
    _preloadSession = null;
    _preloadDelay?.cancel();
    _preloadDelay = null;
    _preparedNext = null;
  }

  void _syncOfflinePreload() {
    final library = widget.library;
    if (library is! ReaderPreloader) return;
    final preloader = library as ReaderPreloader;
    final next = index + 1;
    final owner = _security;
    final session = owner?.coverSession;
    if (_cachePressure ||
        !_displayActive ||
        _infinite ||
        _needsReview ||
        widget.settings.incognito ||
        !widget.settings.preloadNextChapter ||
        next >= widget.chapters.length ||
        !widget.chapters[next].available) {
      _clearOfflinePreload();
      return;
    }
    if (_preloadTicket != null && _preloadSession == session) return;
    _clearOfflinePreload();
    final ticket = Object();
    final version = generation;
    _preloadTicket = ticket;
    _preloadSession = session;
    bool current() =>
        mounted &&
        identical(ticket, _preloadTicket) &&
        generation == version &&
        index + 1 == next &&
        !_cachePressure &&
        _displayActive &&
        !_infinite &&
        !_needsReview &&
        identical(library, widget.library) &&
        identical(owner, _security) &&
        owner?.coverSession == session &&
        widget.settings.preloadNextChapter &&
        !widget.settings.incognito;

    // Avoid competing with the first viewport and with rapid chapter changes.
    _preloadDelay = Timer(const Duration(milliseconds: 450), () async {
      if (!current() || _preloadBusy) return;
      _preloadBusy = true;
      try {
        final chapter = await preloader.preloadReading(widget.book.id, next);
        if (!current() ||
            chapter == null ||
            chapter.index != next ||
            chapter.bookId != widget.book.id ||
            chapter.identity.isEmpty) {
          return;
        }
        _preparedNext = chapter;
      } catch (_) {
        // The normal open owns errors. Do not retry on unrelated rebuilds.
      } finally {
        _preloadBusy = false;
      }
    });
  }
}
