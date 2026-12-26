part of 'reader_page.dart';

// Opening a large local book and changing its reading mode must agree about
// when to expand the single indexed heading into a full catalog.
bool _needsReaderCatalog(
  LibraryRepository library,
  ReadingPreferences settings,
) =>
    settings.readerOptions.mode == ReadingMode.infinite ||
    (settings.preloadNextChapter && library is! ReaderPreloader);

/// Hold one display-only chapter while the reader owns the foreground.
/// The engine checks its identity and loads private data only on explicit entry.
extension _OfflinePreload on _ReaderPageState {
  void _clearOfflinePreload() {
    _preloadTicket = null;
    _preloadOwner = null;
    _preloadSession = null;
    _preloadDelay?.cancel();
    _preloadDelay = null;
    _preparedNext = null;
    _prefetched = null;
  }

  void _syncOfflinePreload() {
    final library = widget.library;
    final book = widget.book;
    final next = index + 1;
    final owner = _security;
    final session = owner?.coverSession;
    bool eligible() {
      final settings = widget.settings;
      // Only an explicit step asks the engine to resolve a filtered target.
      if (_cachePressure ||
          !_displayActive ||
          _infinite ||
          _needsReview ||
          settings.incognito ||
          !settings.preloadNextChapter ||
          settings.readerOptions.filteredSteps ||
          next >= _chapterCount) {
        return false;
      }
      if (_singleHeading != null) {
        return (_headingRequest == null || _preparedNext != null) &&
            (book.isLocal || book.sourceId != null) &&
            library is ChapterHeadingReader &&
            library is ReaderPreloader &&
            !_needsReaderCatalog(library, settings);
      }
      // Older local readers can stage a rendered section only when they
      // don't require an atomic open.
      return _chapters[next].available &&
          (library is! ReaderChapterOpener || library is ReaderPreloader);
    }

    if (!eligible()) {
      _clearOfflinePreload();
      return;
    }
    if (_preloadTicket != null &&
        identical(owner, _preloadOwner) &&
        _preloadSession == session) {
      return;
    }
    _clearOfflinePreload();
    final ticket = Object();
    final version = generation;
    _preloadTicket = ticket;
    _preloadOwner = owner;
    _preloadSession = session;
    bool current() =>
        mounted &&
        identical(ticket, _preloadTicket) &&
        generation == version &&
        index + 1 == next &&
        identical(book, widget.book) &&
        identical(library, widget.library) &&
        identical(owner, _security) &&
        owner?.coverSession == session &&
        eligible();

    // Avoid competing with the first viewport and with rapid chapter changes.
    _preloadDelay = Timer(const Duration(milliseconds: 450), () async {
      _preloadDelay = null;
      if (!current() || _preloadBusy) return;
      _preloadBusy = true;
      try {
        // Never retain an oversized second chapter while reading the first.
        // Count UTF-16 storage conservatively, even if both strings alias.
        const maxUnits = 1024 * 1024;
        if (library case final ReaderPreloader preloader) {
          // Direct mode has no list. Read exactly one local heading after
          // the delay, without going through the catalog fallback.
          final heading = _singleHeading == null
              ? _chapters[next]
              : await (library as ChapterHeadingReader).readHeading(
                  book.id,
                  next,
                );
          if (!current() || heading == null) return;
          if (!heading.available) {
            if (_singleHeading != null && book.sourceId != null) {
              _scheduleWifiPreload(next, version, heading.title);
            }
            return;
          }
          final staged = await preloader.preloadReading(book.id, next);
          if (!current() ||
              staged == null ||
              staged.index != next ||
              staged.bookId != book.id ||
              staged.reading.original.title != heading.title ||
              staged.identity.isEmpty) {
            return;
          }
          final part = staged.reading;
          if (part.original.text.length + part.prepared.text.length <=
              maxUnits) {
            _preparedNext = staged;
          }
        } else {
          final part = await _readSection(next, active: current);
          if (current() &&
              part.original.text.length + part.prepared.text.length <=
                  maxUnits) {
            _prefetched = part;
          }
        }
      } catch (_) {
        // The normal open owns errors. Do not retry on unrelated rebuilds.
      } finally {
        _preloadBusy = false;
        // A newer delay may have expired while the previous engine call
        // was in flight. Rearm just that request, never retry this one.
        if (mounted &&
            _preloadTicket != null &&
            !identical(ticket, _preloadTicket) &&
            _preloadDelay == null) {
          _clearOfflinePreload();
          _syncOfflinePreload();
        }
      }
    });
  }
}
