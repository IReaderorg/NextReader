part of 'reader_page.dart';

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
    // Engines with an atomic open need a validated preload. Older local
    // readers can stage just the rendered section under the same limits.
    if (library is ReaderChapterOpener && library is! ReaderPreloader) return;
    final next = index + 1;
    final owner = _security;
    final session = owner?.coverSession;
    if (_singleHeading != null || _cachePressure ||
        !_displayActive ||
        _infinite ||
        _needsReview ||
        widget.settings.incognito ||
        !widget.settings.preloadNextChapter ||
        next >= _chapters.length ||
        !_chapters[next].available) {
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
      _preloadDelay = null;
      if (!current() || _preloadBusy) return;
      _preloadBusy = true;
      try {
        // Never retain an oversized second chapter while reading the first.
        // Count UTF-16 storage conservatively, even if both strings alias.
        const maxUnits = 1024 * 1024;
        if (library case final ReaderPreloader preloader) {
          final staged = await preloader.preloadReading(widget.book.id, next);
          if (!current() ||
              staged == null ||
              staged.index != next ||
              staged.bookId != widget.book.id ||
              staged.identity.isEmpty) {
            return;
          }
          final part = staged.reading;
          if (part.original.text.length + part.prepared.text.length <= maxUnits) {
            _preparedNext = staged;
          }
        } else {
          final part = await _readSection(next, active: current);
          if (current() &&
              part.original.text.length + part.prepared.text.length <= maxUnits) {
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
