import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport, RenderBox;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';
import 'package:omnira/l10n/app_strings.dart';

import '../../../app_services.dart';
import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/theme.dart';
import '../../../platform/text_share.dart';
import '../../../settings.dart';
import '../domain/shelf/shelf_mutations.dart';
import 'book_organization_menu.dart';
import 'book_update_sheet.dart';
import '../../community/presentation/stories_gallery_page.dart';
import '../../reader/presentation/reader_page.dart';
import '../../reader/presentation/source_illustrated_action.dart';
import '../../sources/presentation/source_attachments.dart';
import '../../reader/presentation/notebook/notebook.dart';
import '../../tracking/tracking.dart';
import '../../security/security_controller.dart';
import '../../translation/translation.dart';
import '../../video/presentation/source_video_action.dart';
import '../../downloads/domain/downloads.dart';
import '../../migration/domain/migration.dart';
import '../../migration/presentation/migration_dialog.dart';
import '../domain/library.dart';
import '../domain/similar_titles.dart';
import '../provider_links.dart';
import '../../downloads/download_services.dart';
import '../../downloads/domain/linked_library.dart';
import '../../downloads/download_actions.dart';
import '../../sources/book_actions.dart';
import '../../sources/presentation/source_site.dart' show SourceSiteButton;
import '../../sources/domain/source.dart';
import '../../sources/domain/wasm_backend.dart' show SourceBookSiteAccess;
import 'book_header.dart';
import 'book_membership.dart';
import 'book_lookup.dart';
import 'open_library_book.dart';
import 'book_cover.dart';
import 'chapter_health_sheet.dart';
import 'similar_titles.dart';
import 'collections_sheet.dart';
import 'epub_transfer_sheet.dart';
import 'reviews_sheet.dart';
import 'chapter_actions/chapter_view.dart';
import 'chapter_actions/chapter_options.dart';
import 'chapter_actions/chapter_bar.dart';
import 'chapter_actions/chapter_jump.dart';

import 'package:omnira/design/chapter_list.dart';

import 'chapter_actions/chapter_transfers.dart';

typedef _BookData = ({
  List<ChapterInfo> rows,
  ChapterCatalog? catalog,
  List<int> prepared,
  int readCount,
  int availableCount,
  int lastReadOrdinal,
  int firstUnread,
  int firstReadable,
  bool canDownload,
  Set<int> mapped,
  ActiveBookLink? link,
  MigrationOrigin? origin,
  List<String> categories,
});

extension on _BookData {
  _BookData withDisplay({
    List<int>? order,
    List<String>? groups,
    BookLinkReview? links,
  }) => (
    rows: rows,
    catalog: catalog,
    prepared: order ?? prepared,
    readCount: readCount,
    availableCount: availableCount,
    lastReadOrdinal: lastReadOrdinal,
    firstUnread:
        order == null || identical(order, prepared) || readCount == rows.length
        ? firstUnread
        : order.firstWhere((i) => !rows[i].wasRead, orElse: () => -1),
    firstReadable: firstReadable,
    canDownload: canDownload,
    mapped: mapped,
    link: links == null ? link : links.active,
    origin: links == null ? origin : links.origin,
    categories: groups ?? categories,
  );
}

typedef _BookDownload = ({DownloadJob job, bool active, DownloadIssue? issue});

enum _BookCheck { running, stopping }

bool _wideDetails(Size size, double scaledText) =>
    size.width >= 920 && size.height >= 520 && scaledText <= 26;

int _startChapter(Book book, _BookData data) {
  final resume = book.finished ? 0 : book.chapter;
  bool readable(int index) =>
      data.rows[index].available || data.mapped.contains(index);
  if (resume >= 0 && resume < data.rows.length && readable(resume)) {
    return resume;
  }
  return data.firstReadable;
}

Future<List<int>> _prepare(ChapterView view, List<ChapterInfo> rows) async {
  if (view.directOrder || rows.length < 500) return view.prepare(rows);
  return compute(view.prepare, rows, debugLabel: 'Filter chapters');
}

class BookPage extends StatefulWidget {
  const BookPage({
    super.key,
    required this.book,
    required this.library,
    required this.settings,
    this.initialChapter,
  });
  final Book book;
  final LinkedLibrary library;
  final ReadingPreferences settings;
  final int? initialChapter;

  @override
  State<BookPage> createState() => _BookPageState();
}

class _BookPageState extends State<BookPage> {
  late Book book = widget.book;
  late final service = DownloadScope.of(context);
  late final _providers = providerLinksFor(widget.library);
  late Future<_BookData> data = _load();
  late final StreamSubscription<void> _subscription;
  StreamSubscription<BookChapterStreamState>? _chapterStreamSub;
  bool _streamingChapters = false;
  int? _streamingChapterCount;
  final _download = ValueNotifier<_BookDownload?>(null);
  bool get downloading => _download.value != null;
  _BookDownload? get _currentDownload {
    final queue = service.queue;
    var firstQueued = true;
    for (final job in queue.jobs) {
      if (job.bookId == book.id) {
        return (
          job: job,
          active:
              firstQueued &&
              queue.issue == null &&
              job.state == DownloadState.queued,
          issue: queue.issue,
        );
      }
      if (job.state == DownloadState.queued) firstQueued = false;
    }
    return null;
  }

  late final ValueNotifier<Future<bool>> _tracked;

  void _checkTracking() => _tracked.value = isTracked(book.id);

  Future<_BookData> _load({
    Future<_BookData>? previous,
    Book? refreshedBook,
    bool viewChanged = false,
  }) async {
    // A replacement request supersedes the earlier contents immediately,
    // even while its own book summary is still in flight.
    final request = ++_refreshRequest;
    final id = book.id;
    final library = widget.library;
    final reuse = _loading || viewChanged ? null : previous;
    bool active() =>
        mounted &&
        request == _refreshRequest &&
        id == widget.book.id &&
        identical(library, widget.library);
    _loading = true;
    Future<Book?> summary() async {
      if (refreshedBook?.id == id) return refreshedBook;
      if (previous == null) return null;
      try {
        final latest = (await library.shelfPage([id])).single;
        if (latest.id == id) return latest;
      } catch (_) {
        // The current catalog can still be read independently.
      }
      if (mounted && active()) {
        notify(context, context.l10n.shelfRefreshBookFailed);
      }
      return null;
    }

    try {
      // Never use a failed summary lookup as evidence that flags are unchanged.
      final (updated, current) = await (summary(), _readChapters(reuse)).wait;
      if (!active()) return current;
      if (_searching) {
        await _prepareSearch(current.rows, current.prepared, active);
        if (!active()) return current;
      }
      if (updated != null) book = updated;
      final catalog = current.catalog;
      final revisions = catalog == null
          ? null
          : (catalog.readRevision, catalog.bookmarkRevision);
      if (_selection.active && revisions != _flagRevisions) {
        // A refresh cannot approve a different set of flags for an old range.
        _selection.clear();
      }
      _flagRevisions = revisions;
      final link = current.link;
      final edition = (link?.sourceId, link?.book.url, link?.revision);
      if (_edition != null && edition != _edition) {
        // Ordinals from a replaced source must not target its successor.
        _selection.clear();
        _anchor = null;
        _listGeneration++;
      } else if (previous != null) {
        final first = _firstVisible();
        if (first != null &&
            first.index < current.rows.length &&
            current.rows[first.index].title == first.title) {
          final visible = _query.value.results(current.rows, current.prepared);
          // Keep the live scroll position if the row is still in place.
          final sameSlot =
              first.slot < visible.length && visible[first.slot] == first.index;
          final sameOrigin =
              _anchor == null ||
              _anchorSlot >= 0 &&
                  _anchorSlot < visible.length &&
                  visible[_anchorSlot] == _anchor;
          if (!sameSlot || !sameOrigin) {
            final slot = sameSlot ? first.slot : visible.indexOf(first.index);
            if (slot >= 0) {
              _restoreRow(first, slot);
            } else {
              // Several chapters can disappear together from an unread or
              // offline filter. Only consider neighbours that were on screen.
              final nearby = {
                for (final row in _visibleRows())
                  if (row.slot > first.slot &&
                      row.index < current.rows.length &&
                      current.rows[row.index].title == row.title)
                    row.index: row,
              };
              if (nearby.isNotEmpty) {
                final nextSlot = visible.indexWhere(nearby.containsKey);
                if (nextSlot >= 0) {
                  _restoreRow(nearby[visible[nextSlot]]!, nextSlot);
                }
              }
            }
          }
        }
      }
      _edition = edition;
      if (link == null && library is ImportedBookReader) {
        _importRead ??= _readImported(library as ImportedBookReader, id);
      }
      final target = _anchor;
      if (_selection.active || target != null) {
        final visible = _query.value.results(current.rows, current.prepared);
        if (_selection.active) _selection.restrict(visible);
        if (target != null && _anchorIn(visible) == null) _anchor = null;
      }
      return current;
    } finally {
      if (request == _refreshRequest) _loading = false;
    }
  }

  final _imported = ValueNotifier<ImportedBookDetails?>(null);
  Future<void>? _importRead;
  bool _deferImported = false;

  Future<void> _readImported(ImportedBookReader reader, int id) async {
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    bool current() =>
        mounted &&
        widget.book.id == id &&
        book.id == id &&
        identical(reader, widget.library) &&
        _edition?.$1 == null &&
        identical(SecurityScope.maybeOf(context), security) &&
        security?.sealed != true &&
        security?.coverSession == session;
    // Let the book paint before asking an optional host for metadata.
    await WidgetsBinding.instance.endOfFrame;
    if (!current()) return;
    final ImportedBookDetails? details;
    try {
      details = await reader.importedBookDetails(id);
    } catch (_) {
      // Older libraries may have no stored description for this import.
      return;
    }
    if (details == null || !current()) return;
    // The compact header is a sliver above the chapters. Inserting a
    // description there mid-scroll would move the chapter under the finger.
    _deferImported =
        _geometry?.$2 != true &&
        _scroll.positions.length == 1 &&
        _scroll.position.hasContentDimensions &&
        _scroll.position.extentBefore > 0;
    _imported.value = (
      synopsis: details.synopsis,
      genres: [
        for (final tag in details.genres)
          if (tag.trim().isNotEmpty) tag.trim(),
      ],
      language: details.language.trim(),
      series: details.series.trim(),
      publisher: details.publisher.trim(),
    );
  }

  Future<List<String>> _categoryNames(
    LibraryRepository library,
    int id,
    bool Function() current,
  ) async {
    // Unfiled books don't need the entire category list on each return.
    final membership = await library.bookCollections(id);
    if (membership.isEmpty || !current()) return const [];
    final groups = await library.collections();
    return [
      for (final group in groups)
        if (membership.contains(group.id)) group.name,
    ];
  }

  Future<_BookData> _readChapters([Future<_BookData>? reuse]) async {
    final library = widget.library;
    final id = book.id;
    final request = _refreshRequest;
    bool current() =>
        mounted &&
        request == _refreshRequest &&
        id == widget.book.id &&
        id == book.id &&
        identical(library, widget.library);
    _BookData? prior;
    if (reuse != null) {
      try {
        prior = await reuse;
      } catch (_) {
        // A retry after a load failure has no usable display order.
      }
    }
    if (!current()) throw ChapterFlagsIssue.stale;
    ChapterCatalog? catalog;
    Future<List<ChapterInfo>> readRows() async {
      if (library is ReviewedChapters) {
        final previous = prior?.catalog;
        final ChapterCatalog? snapshot;
        if (library is ChapterWindowReader &&
            ChapterHeadingWindow.canReuse(previous)) {
          final window = await (library as ChapterWindowReader).headingWindow(
            id,
            current: current,
          );
          snapshot = await window?.collect(
            previous: previous,
            current: current,
          );
        } else {
          snapshot = await (library as ReviewedChapters).chapterCatalog(
            id,
            current: current,
          );
        }
        if (!current()) throw ChapterFlagsIssue.stale;
        if (snapshot != null) {
          catalog = snapshot;
          return snapshot.rows;
        }
      }
      // Only a legacy host may start an unversioned review. Losing support
      // later must never downgrade an edit that began with a revision.
      if (_flagRevisions != null) throw ChapterFlagsIssue.unavailable;
      return library.contents(id);
    }

    Future<BookLinkReview> readLink() async {
      final review = await library.bookLinks(id);
      // Start the same one-shot import read while a large catalog is still
      // assembling. Later edition changes wait for _load to accept the link.
      if (current() &&
          _edition == null &&
          review.active == null &&
          library is ImportedBookReader) {
        _importRead ??= _readImported(library as ImportedBookReader, id);
      }
      return review;
    }

    final (rows, links, categories) = await (
      readRows(),
      readLink(),
      _categoryNames(library, id, current),
    ).wait;
    final link = links.active;
    final origin = links.origin;
    if (!current()) throw ChapterFlagsIssue.stale;
    final mapped = link?.mapped ?? const <int>{};
    // The engine can return the same stamped headings after a reader visit.
    // Validate membership during the existing bounds pass. Equal immutable
    // sets also keep the selected-row counts valid in ChapterActionBar.
    var reuseDisplay =
        prior != null &&
        identical(rows, prior.rows) &&
        catalog != null &&
        catalog == prior.catalog &&
        mapped.length == prior.mapped.length;
    final budget = Stopwatch()..start();
    var checked = 0;
    for (final index in mapped) {
      if (index < 0 || index >= rows.length) throw ChapterFlagsIssue.stale;
      if (reuseDisplay &&
          mapped.length != rows.length &&
          !prior!.mapped.contains(index)) {
        reuseDisplay = false;
      }
      if ((++checked & 4095) == 0 && budget.elapsedMicroseconds >= 2000) {
        await WidgetsBinding.instance.endOfFrame;
        if (!current()) throw ChapterFlagsIssue.stale;
        budget.reset();
      }
    }
    if (reuseDisplay) {
      return prior!.withDisplay(groups: categories, links: links);
    }
    var unchanged = prior != null && prior.rows.length == rows.length;
    var sameOrder = unchanged;
    var read = 0, available = 0, firstReadable = -1;
    var lastRead = 0, firstUnread = -1;
    var canDownload = false;
    for (var i = 0; i < rows.length; i++) {
      if ((i & 4095) == 0 && budget.elapsedMicroseconds >= 2000) {
        await WidgetsBinding.instance.endOfFrame;
        if (!current()) throw ChapterFlagsIssue.stale;
        budget.reset();
      }
      final row = rows[i];
      if (sameOrder && prior != null && row != prior.rows[i]) {
        unchanged = false;
        sameOrder = _view.directOrder || _view.keepsOrder(prior.rows[i], row);
      }
      if (row.wasRead) {
        read++;
        lastRead = i + 1;
      } else if (firstUnread < 0 || _view.descending) {
        firstUnread = i;
      }
      if (row.available) {
        available++;
      } else if (!canDownload && mapped.isNotEmpty && mapped.contains(i)) {
        // The first missing mapped chapter also establishes a readable
        // starting point. Later rows only contribute to the counts.
        canDownload = true;
      } else {
        continue;
      }
      if (firstReadable < 0) firstReadable = i;
    }
    // Order can survive a flag edit. Search hits include read state and
    // must use fresh rows whenever a heading changed.
    final prepared = sameOrder ? prior!.prepared : await _prepare(_view, rows);
    if (!current()) throw ChapterFlagsIssue.stale;
    if (!_view.directOrder && firstUnread >= 0) {
      firstUnread = unchanged
          ? prior!.firstUnread
          : prepared.firstWhere((i) => !rows[i].wasRead, orElse: () => -1);
    }
    final headings = unchanged && !ChapterHeadingWindow.canReuse(catalog)
        ? prior!.rows
        : rows;
    final reviewed = catalog;
    return (
      readCount: read,
      availableCount: available,
      lastReadOrdinal: lastRead,
      firstUnread: firstUnread,
      firstReadable: firstReadable,
      canDownload: canDownload,
      rows: headings,
      catalog: reviewed == null
          ? null
          : (
              rows: headings,
              readRevision: reviewed.readRevision,
              bookmarkRevision: reviewed.bookmarkRevision,
            ),
      link: link,
      origin: origin,
      prepared: prepared,
      categories: categories,
      mapped: mapped,
    );
  }

  @override
  void initState() {
    super.initState();
    _flagPrivate = widget.settings.incognito;
    widget.settings.addListener(_flagPrivacyChanged);
    _scroll.addListener(_sizeResumeButton);
    _wideDetailsScroll.addListener(_sizeResumeButton);
    _tracked = ValueNotifier(isTracked(book.id));
    trackingChanges.addListener(_checkTracking);
    _download.value = _currentDownload;
    final activeStream = service.chapterStreamFor(book.id);
    _streamingChapters = activeStream?.streaming == true;
    _streamingChapterCount = activeStream?.chapterCount;
    _chapterStreamSub = service.chapterStreamUpdates.listen((event) {
      if (!mounted || event.bookId != book.id) return;
      final nextCount = event.streaming ? event.chapterCount : null;
      if (_streamingChapters != event.streaming ||
          _streamingChapterCount != nextCount) {
        setState(() {
          _streamingChapters = event.streaming;
          _streamingChapterCount = nextCount;
        });
      }
      if (_opening || _resuming || _pendingReturn != null) {
        _pendingReturn ??= true;
        return;
      }
      _refresh(chaptersOnly: true);
    });
    _subscription = service.queue.changes.listen((_) {
      if (!mounted) return;
      final before = _download.value;
      final after = _currentDownload;
      final previous = before?.job;
      final next = after?.job;
      // The compact status tile sits above the rows. Pin the visible chapter
      // before a tile appears, disappears or gains a retry action, never on
      // each progress tick. A centered list already has a stable origin.
      if (_geometry?.$2 == false &&
          _anchor == null &&
          (previous?.state != next?.state || before?.issue != after?.issue)) {
        final first = _firstVisible();
        if (first != null) setState(() => _restoreRow(first, first.slot));
      }
      _download.value = after;
      // Re-read partial offline results when work stops, never per chapter.
      if (previous != null &&
          (next == null ||
              next.state != previous.state &&
                  next.state != DownloadState.queued)) {
        // Replacing data while a heading is being resolved cancels the tap.
        // Fold this update into the return read, even on a failed open.
        if (_opening || _resuming || _pendingReturn != null) {
          _pendingReturn ??= true;
          return;
        }
        _refresh(chaptersOnly: true);
      }
    });
    unawaited(
      service.queue.refreshIfChanged().catchError((Object _) {
        if (mounted) notify(context, context.l10n.bookOpenDownloads);
      }),
    );
  }

  @override
  void dispose() {
    widget.settings.removeListener(_flagPrivacyChanged);
    _searchDelay?.cancel();
    _filtering.dispose();
    _selectionRevision.dispose();
    _query.dispose();
    _search.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    _wideDetailsScroll.removeListener(_sizeResumeButton);
    _wideDetailsScroll.dispose();
    _compactResume.dispose();
    _scrollOffset.dispose();
    _imported.dispose();
    _download.dispose();
    trackingChanges.removeListener(_checkTracking);
    _tracked.dispose();
    unawaited(_subscription.cancel());
    unawaited(_chapterStreamSub?.cancel());
    super.dispose();
  }

  late ChapterView _view = ChapterView.restore(
    widget.settings.chapterView(book.id),
  );
  final _selection = ChapterSelection();
  final _selectionRevision = ValueNotifier(0);
  int? _toggledIndex;

  void _editSelection(VoidCallback change, {int? index, VoidCallback? redraw}) {
    final selecting = _selection.active;
    change();
    _toggledIndex = index;
    _selectionRevision.value++;
    if (selecting && _selection.active && redraw != null) {
      redraw();
    } else {
      // Entering or leaving selection also changes tools, focus and navigation.
      setState(() {});
    }
  }

  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _toolsKey = GlobalKey();
  final _scroll = ScrollController(keepScrollOffset: false);
  final _wideDetailsScroll = ScrollController();
  final _compactResume = ValueNotifier(false);
  late final _scrollOffset = ValueNotifier<double>(
    _anchor != null ? 240.0 : 0.0,
  );

  void _sizeResumeButton() {
    var chapterExtent = 0.0;
    if (_scroll.hasClients && _scroll.positions.length == 1) {
      chapterExtent = _scroll.position.extentBefore;
      _compactResume.value = chapterExtent > 220;
      if (_deferImported && chapterExtent == 0) {
        setState(() => _deferImported = false);
      }
    }
    final detailsExtent =
        _wideDetailsScroll.hasClients &&
            _wideDetailsScroll.positions.length == 1
        ? _wideDetailsScroll.position.extentBefore
        : 0.0;
    final maxExtent = chapterExtent > detailsExtent
        ? chapterExtent
        : detailsExtent;
    final clampedOffset = maxExtent.clamp(0.0, 260.0);
    if ((clampedOffset - _scrollOffset.value).abs() > 0.5) {
      _scrollOffset.value = clampedOffset;
    }
  }

  late int? _anchor =
      widget.initialChapter != null && widget.initialChapter! > 0
      ? widget.initialChapter
      : null;
  int _anchorSlot = -1;
  double? _restoredFraction;
  int _listGeneration = 0;
  (Orientation, bool, double)? _geometry;
  final _mountedRows = <_ChapterSlotState>{};

  int? _anchorIn(List<int> visible) {
    final target = _anchor;
    if (target == null) return null;
    if (_anchorSlot < 0 ||
        _anchorSlot >= visible.length ||
        visible[_anchorSlot] != target) {
      _anchorSlot = visible.indexOf(target);
    }
    return _anchorSlot < 0 ? null : _anchorSlot;
  }

  // Sample only the mounted sliver children at a layout or data transition.
  // No measurements, controller writes or chapter scans run during scrolling.
  Iterable<_VisibleChapter> _visibleRows() sync* {
    if (_mountedRows.isEmpty || _scroll.positions.length != 1) return;
    final position = _scroll.position;
    if (!position.hasContentDimensions ||
        position.extentBefore <= 0 ||
        position.isScrollingNotifier.value) {
      return;
    }
    for (final state in _mountedRows) {
      if (!state.mounted || !identical(state.widget.query, _query.value)) {
        continue;
      }
      final box = state.context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport == null) continue;
      final height = viewport.paintBounds.height;
      final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
      if (!top.isFinite ||
          height <= 0 ||
          top >= height ||
          top + box.size.height <= 0) {
        continue;
      }
      final row = state.widget;
      yield (
        index: row.index,
        title: row.title,
        slot: row.slot,
        fraction: top / height,
      );
    }
  }

  _VisibleChapter? _firstVisible() {
    _VisibleChapter? first;
    for (final row in _visibleRows()) {
      // Prefer a whole row below a clipped one so its fractional position
      // can be represented by the sliver anchor without negative offsets.
      if (first == null ||
          first.fraction < 0 && row.fraction >= 0 ||
          (first.fraction < 0) == (row.fraction < 0) && row.slot < first.slot) {
        first = row;
      }
    }
    return first;
  }

  void _restoreRow(_VisibleChapter first, int slot) {
    _anchor = first.index;
    _anchorSlot = slot;
    _restoredFraction = first.fraction.clamp(0.0, .8).toDouble();
    _listGeneration++;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) != true) _flagVisit++;
    final pending = _pendingReturn;
    if (pending != null && !_opening && !_resuming && _canTransfer) {
      _refresh(chaptersOnly: pending);
    }
    final size = MediaQuery.sizeOf(context);
    final scaledText = MediaQuery.textScalerOf(context).scale(16);
    final geometry = (
      MediaQuery.orientationOf(context),
      _wideDetails(size, scaledText),
      scaledText,
    );
    if (_geometry != null && _geometry != geometry) {
      final first = _firstVisible();
      if (first != null) _restoreRow(first, first.slot);
    }
    _geometry = geometry;
  }

  bool _searching = false;
  final _query = ValueNotifier(ChapterSearch(''));
  final _filtering = ValueNotifier(false);
  late final _searchChanges = Listenable.merge([_query, _filtering]);
  Timer? _searchDelay;
  ChapterSearch? _pendingSearch;
  Future<bool>? _scan;
  int _searchIntent = 0;
  // FutureBuilder keeps the previous rows while loading. They must not be
  // actionable until both the summary and the filtered chapter list agree.
  bool _applying = false;
  bool _opening = false;
  bool _resuming = false;
  // null = no deferred read, true = chapter changes, false = full details.
  bool? _pendingReturn;
  bool _loading = false;
  bool get busy => _applying || _loading || _opening || _resuming;
  int _refreshRequest = 0;
  (String, String)? _flagRevisions;
  int _flagVisit = 0, _flagPrivacy = 0;
  late bool _flagPrivate;

  void _flagPrivacyChanged() {
    if (_flagPrivate == widget.settings.incognito) return;
    _flagPrivate = widget.settings.incognito;
    _flagPrivacy++;
  }

  @override
  void didUpdateWidget(BookPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.book.id != widget.book.id ||
        !identical(oldWidget.library, widget.library)) {
      _flagVisit++;
      _pendingReturn = null;
      _importRead = null;
      _deferImported = false;
      _imported.value = null;
    }
    if (!identical(oldWidget.settings, widget.settings)) {
      oldWidget.settings.removeListener(_flagPrivacyChanged);
      _flagPrivate = widget.settings.incognito;
      widget.settings.addListener(_flagPrivacyChanged);
      _flagPrivacy++;
    }
  }

  int _artworkRevision = 0;
  // Keep the mounted local cover when the header moves into the chapter list.
  final _headerKey = GlobalKey();
  (String?, Uri?, int?)? _edition;
  _BookCheck? _bookCheck;
  int _checkAttempt = 0;

  Future<void> _resume(_BookData shown) async {
    if (busy || _selection.active || !_canTransfer) return;
    final request = _refreshRequest;
    final session = _transferGuard();
    final source = data;
    final privacy = _flagPrivacy;
    final visit = _flagVisit;
    setState(() => _resuming = true);
    try {
      await openBookById(
        context,
        library: widget.library,
        id: book.id,
        current: () =>
            request == _refreshRequest &&
            identical(source, data) &&
            privacy == _flagPrivacy &&
            visit == _flagVisit &&
            session(),
        open: (latest, current) async {
          final changed =
              latest.count != shown.rows.length ||
              bookCatalogChanged(book, latest);
          late final _BookData fresh;
          try {
            fresh = changed ? await _readChapters(data) : shown;
          } catch (_) {
            if (mounted && current()) {
              notify(context, context.l10n.shelfLoadFailed);
            }
            return;
          }
          if (!mounted || !current()) return;
          await _open(fresh, _startChapter(latest, fresh), latest: latest);
        },
      );
    } finally {
      if (mounted) {
        setState(() => _resuming = false);
        final pending = _pendingReturn;
        if (pending != null && _canTransfer) _refresh(chaptersOnly: pending);
      }
    }
  }

  Future<void> _open(
    _BookData snapshot,
    int start, {
    NotebookTarget? focus,
    Book? latest,
  }) async {
    if (_opening || _loading || _selection.active || !_canTransfer) return;
    final source = data;
    final sameSession = _transferGuard();
    final privacy = _flagPrivacy;
    final visit = _flagVisit;
    bool current() =>
        sameSession() &&
        privacy == _flagPrivacy &&
        visit == _flagVisit &&
        identical(source, data) &&
        !_selection.active;
    final id = book.id;
    final library = widget.library;
    setState(() => _opening = true);
    try {
      await openChapter(
        context,
        book: latest ?? book,
        library: widget.library,
        settings: widget.settings,
        index: start,
        chapters: snapshot.rows,
        bookmarkRevision: snapshot.catalog?.bookmarkRevision,
        focus: focus,
        stillCurrent: current,
      );
    } finally {
      if (mounted) {
        setState(() => _opening = false);
        // A reader can save chapters without moving the reading position.
        // The route future can also finish before a dependency change is
        // delivered. Refresh the rows we opened, even on a quick return.
        if ((_flagVisit != visit ||
                identical(source, data) ||
                _pendingReturn != null) &&
            widget.book.id == id &&
            identical(library, widget.library)) {
          _refreshOnReturn(chaptersOnly: true);
        }
      }
    }
  }

  void _refreshOnReturn({required bool chaptersOnly}) {
    // A lock or another route can still cover Details when the push completes.
    // Retain only the need to read, never the prior chapter data or action.
    if (_canTransfer) {
      _refresh(chaptersOnly: chaptersOnly);
    } else {
      _pendingReturn = chaptersOnly;
    }
  }

  void _refresh({bool chaptersOnly = false, Book? refreshedBook}) {
    if (!mounted) return;
    _pendingReturn = null;
    _searchIntent++;
    _cancelSearch();
    setState(() {
      // Local chapter changes leave cover bytes alone. BookCover still
      // invalidates on changed book metadata, artwork settings or session.
      if (!chaptersOnly) _artworkRevision++;
      // FutureBuilder owns the retry UI. A newer refresh can replace this
      // future before the next build subscribes to it.
      data = _load(previous: data, refreshedBook: refreshedBook)..ignore();
    });
  }

  // Direct toolbar edits apply to this book. Only the options sheet can
  // request a broader change or remove an existing personal view.
  Future<void> _setView([ChapterView? edit]) async {
    if (busy || _selection.active || !_canTransfer) return;
    final session = _transferGuard();
    final settings = widget.settings;
    final privacy = _flagPrivacy;
    final source = data;
    final id = book.id;
    final saved = settings.chapterView(id);
    final defaults = settings.defaultChapterView;
    final personal = settings.hasChapterView(id);
    final choice = edit != null
        ? (action: ChapterViewAction.apply, view: edit)
        : await chapterOptions(
            context,
            _view,
            defaults: settings.incognito
                ? null
                : ChapterView.restore(defaults).copyWith(filters: const {}),
            hasOverride: personal,
          );
    if (choice == null ||
        !mounted ||
        !session() ||
        privacy != _flagPrivacy ||
        busy ||
        _selection.active ||
        !identical(source, data)) {
      return;
    }
    final (:action, :view) = choice;
    final visit = _flagVisit;
    final saveDefault = action == ChapterViewAction.saveDefault;
    if (action != ChapterViewAction.apply && settings.incognito) return;
    if (action == ChapterViewAction.useDefault && !personal) return;
    final encoded = view.encode();
    if (action == ChapterViewAction.apply && encoded == _view.encode()) return;
    bool active() =>
        session() &&
        privacy == _flagPrivacy &&
        visit == _flagVisit &&
        identical(settings, widget.settings) &&
        !_selection.active;
    bool unchanged() {
      if (settings.hasChapterView(id) == personal &&
          settings.chapterView(id) == saved &&
          (action == ChapterViewAction.apply ||
              settings.defaultChapterView == defaults)) {
        return true;
      }
      notify(context, context.l10n.bookFlowChapterDefaultsChanged);
      return false;
    }

    if (!unchanged()) return;
    setState(() => _applying = true);
    try {
      // Saving a default never replaces an existing personal view or its filters.
      if (saveDefault && personal) {
        await settings.saveDefaultChapterView(encoded);
        if (mounted && active()) {
          notify(context, context.l10n.bookFlowChapterDefaultsSaved);
        }
        return;
      }
      // Reorder the same immutable chapter snapshot. A concurrent library
      // refresh still wins and must have its own rows prepared.
      final current = await source;
      if (!active()) return;
      final prepared =
          view.order == _view.order &&
              view.descending == _view.descending &&
              mapEquals(view.filters, _view.filters)
          ? current.prepared
          : await _prepare(view, current.rows);
      if (!mounted || !active() || !unchanged()) return;
      if (!settings.incognito) {
        switch (action) {
          case ChapterViewAction.apply:
            await settings.saveChapterView(id, encoded);
          case ChapterViewAction.saveDefault:
            await settings.saveDefaultChapterView(encoded);
          case ChapterViewAction.useDefault:
            await settings.clearChapterView(id);
        }
      }
      if (!active()) return;
      if (identical(source, data) && _searching) {
        await _prepareSearch(
          current.rows,
          prepared,
          () => active() && identical(source, data),
        );
      }
      if (mounted && active()) {
        setState(() {
          _view = view;
          if (identical(source, data)) {
            final visible = _query.value.results(current.rows, prepared);
            if (_anchor != null && _anchorIn(visible) == null) _anchor = null;
            data = SynchronousFuture(current.withDisplay(order: prepared));
          } else {
            data = _load(previous: data, viewChanged: true)..ignore();
          }
        });
        if (saveDefault) {
          notify(context, context.l10n.bookFlowChapterDefaultsSaved);
        }
      }
    } catch (_) {
      if (mounted && active()) notify(context, context.l10n.shelfSaveFailed);
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  Future<void> _change(
    _BookData current,
    ChapterAction action, {
    Iterable<int>? targets,
  }) async {
    if (busy || targets == null && _filtering.value) return;
    final chosen = targets ?? _selection.indices;
    if (chosen.isEmpty) return;
    if (action == ChapterAction.dates) {
      if (targets != null || chosen.length != 1 || !_canTransfer) return;
      final index = chosen.single;
      if (index < 0 || index >= current.rows.length) return;
      await showChapterDates(context, index, current.rows[index]);
      return;
    }
    if (action == ChapterAction.read ||
        action == ChapterAction.unread ||
        action == ChapterAction.previous ||
        action == ChapterAction.bookmark ||
        action == ChapterAction.unbookmark) {
      if (targets != null && _selection.active) return;
      // Mark previous uses original ordinals even in a filtered or reversed
      // view. Reject an oversized prefix before materializing or approving it.
      const maxFlags = 10000;
      if (chosen.length > maxFlags ||
          action == ChapterAction.previous &&
              chosen.any((i) => i >= maxFlags)) {
        notify(context, context.l10n.bookFlowChapterFlagLimit(maxFlags));
        return;
      }
      await _changeFlags(current, action, chosen.toList(growable: false));
      return;
    }
    final selected = chosen.toList(growable: false);
    final transfer = action == ChapterAction.download;
    final sameSession = _transferGuard();
    if (!sameSession()) return;
    final request = _refreshRequest;
    bool sameSelection() => targets == null
        ? listEquals(selected, _selection.indices.toList(growable: false))
        : !_selection.active;
    setState(() => _applying = true);
    try {
      if (action == ChapterAction.translate) {
        final indices =
            selected
                .where(
                  (i) =>
                      i >= 0 &&
                      i < current.rows.length &&
                      current.rows[i].available,
                )
                .toList()
              ..sort();
        if (indices.isEmpty) {
          notify(context, context.l10n.translationDownloadFirst);
          return;
        }
        final queued = await showBatchChapterTranslation(
          context,
          bookId: book.id,
          chapterIndices: indices,
        );
        if (!mounted || queued == 0 || !sameSession()) return;
        if (request == _refreshRequest && sameSelection()) _selection.clear();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.l10n.readingRuleQueued(queued)),
            action: SnackBarAction(
              label: context.l10n.translationViewQueue,
              onPressed: () {
                if (mounted && sameSession() && !busy) {
                  unawaited(showSavedTranslations(context, bookId: book.id));
                }
              },
            ),
          ),
        );
        return;
      } else if (action == ChapterAction.download ||
          action == ChapterAction.remove) {
        final remove = action == ChapterAction.remove;
        final valid = transferTargets(
          current.rows,
          selected,
          current.mapped,
          remove: remove,
        );
        if (valid.isEmpty) {
          notify(context, context.l10n.noMatchesFound);
          return;
        }
        if (remove) {
          final evict = await service.reviewEviction(
            book.id,
            valid,
            readRevision: current.catalog?.readRevision,
          );
          if (!mounted || !sameSession() || !sameSelection()) return;
          if (request != _refreshRequest) {
            notify(context, context.l10n.downloadChanged);
            return;
          }
          if (await confirmRemoval(context, valid.length) != true || !mounted) {
            return;
          }
          if (!sameSession() || !sameSelection()) return;
          if (request != _refreshRequest) {
            notify(context, context.l10n.downloadChanged);
            return;
          }
          await evict();
        } else {
          // A new job can have appeared while the picker was open. Recheck
          // direct row actions, multi-select, Download All and retries here too.
          final index = service.queue.pending;
          if (index != null) {
            final pending = await index.pendingChapters(book.id);
            if (!mounted || !sameSession()) return;
            if (request != _refreshRequest || !sameSelection()) {
              notify(context, context.l10n.downloadChanged);
              return;
            }
            valid.removeAll(pending);
            if (valid.isEmpty) {
              _queueMessage(context.l10n.downloadAlreadyPending, sameSession);
              return;
            }
          }
          await service.download(book, valid);
          if (mounted && sameSession()) {
            notify(context, context.l10n.downloadQueuedChapters(valid.length));
          }
        }
      }
      if (!mounted ||
          (transfer || action == ChapterAction.remove) &&
              (!sameSession() || !sameSelection())) {
        return;
      }
      _selection.indices.clear();
      if (action != ChapterAction.download) _refresh(chaptersOnly: true);
    } catch (error) {
      if (mounted &&
          (!(transfer || action == ChapterAction.remove) || sameSession())) {
        final message = switch (error) {
          SourceFailure(:final issue) => issue.label(context.l10n),
          DownloadException(:final issue) => context.l10n.queueIssue(issue),
          _ => context.l10n.error,
        };
        if (transfer &&
            error is DownloadException &&
            (error.issue == DownloadIssue.paused ||
                error.issue == DownloadIssue.limit ||
                service.queue.issue != null)) {
          _queueMessage(message, sameSession);
          return;
        }
        if (action == ChapterAction.remove &&
            error is DownloadException &&
            error.issue == DownloadIssue.stale) {
          // A retry with the old catalog can never approve a changed revision.
          if (request == _refreshRequest) _refresh(chaptersOnly: true);
          notify(context, message);
          return;
        }
        if (targets != null && !transfer || request != _refreshRequest) {
          notify(context, message);
          return;
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(message),
            action: SnackBarAction(
              label: context.l10n.retry,
              onPressed: () {
                if (!mounted || !sameSession()) return;
                if (busy || request != _refreshRequest || !sameSelection()) {
                  notify(
                    context,
                    transfer
                        ? context.l10n.downloadChanged
                        : context.l10n.bookRetry,
                  );
                  return;
                }
                unawaited(
                  _change(
                    current,
                    action,
                    targets: targets == null ? null : selected,
                  ),
                );
              },
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  Future<void> _changeFlags(
    _BookData shown,
    ChapterAction action,
    List<int> selected,
  ) async {
    final id = book.id;
    final library = widget.library;
    final session = _transferGuard();
    final privacy = _flagPrivacy;
    final edition = _edition;
    final selection = _selectionRevision.value;
    final source = data;
    final request = _refreshRequest;
    bool current() =>
        session() &&
        widget.book.id == id &&
        _flagPrivacy == privacy &&
        _edition == edition;
    if (!current()) return;

    final bookmark =
        action == ChapterAction.bookmark || action == ChapterAction.unbookmark;
    final value =
        action == ChapterAction.bookmark ||
        action == ChapterAction.read ||
        action == ChapterAction.previous;
    final indices = action == ChapterAction.previous
        ? _selection.throughLast
        : (selected..sort());
    if (indices.isEmpty) return;
    setState(() => _applying = true);
    try {
      if (action == ChapterAction.previous &&
          indices.length > selected.length &&
          (_view.filters.isNotEmpty ||
              _query.value.term.isNotEmpty ||
              _view.order != ChapterOrder.source ||
              _view.descending)) {
        final s = context.l10n;
        if (!await confirmReaderAction(
          context,
          s.markPreviousAsRead,
          s.bookFlowPreviousScope(indices.length),
          action: s.markAsRead,
        )) {
          return;
        }
      }
      final displayed = await source;
      if (!mounted || !current()) return;
      if (request != _refreshRequest ||
          !identical(source, data) ||
          selection != _selectionRevision.value ||
          !identical(shown.rows, displayed.rows) ||
          shown.catalog != displayed.catalog) {
        notify(context, context.l10n.bookFlowListChanged);
        return;
      }

      final visit = _flagVisit;
      final catalog = shown.catalog;
      ChapterFlagChange? change;
      if (catalog == null) {
        await library.changeChapters(
          id,
          indices,
          read: bookmark ? null : value,
          bookmarked: bookmark ? value : null,
        );
      } else {
        change = await (library as ReviewedChapters).changeChapterFlags(
          id,
          indices,
          bookmark: bookmark,
          value: value,
          revision: bookmark ? catalog.bookmarkRevision : catalog.readRevision,
        );
      }
      if (!current()) return;
      final unchanged =
          visit == _flagVisit &&
          request == _refreshRequest &&
          selection == _selectionRevision.value;
      if (selection == _selectionRevision.value) _selection.clear();
      _refresh(chaptersOnly: true);
      if (!unchanged || change == null || change.changed.isEmpty) return;

      // Only this write's own reload may arm Undo. A later refresh, including
      // new reader progress, must not supply a replacement revision.
      final reload = data;
      final _BookData fresh;
      try {
        fresh = await reload;
      } catch (_) {
        // The write succeeded. FutureBuilder offers a read-only reload.
        if (mounted && current() && identical(reload, data)) {
          notify(context, context.l10n.shelfRefreshBookFailed);
        }
        return;
      }
      if (!mounted ||
          !current() ||
          !identical(reload, data) ||
          visit != _flagVisit) {
        return;
      }
      final revision = bookmark
          ? fresh.catalog?.bookmarkRevision
          : fresh.catalog?.readRevision;
      if (revision != change.revision) {
        notify(context, context.l10n.shelfUndoExpired);
        return;
      }
      _offerFlagUndo(
        change,
        bookmark: bookmark,
        value: value,
        current: current,
      );
    } on ChapterFlagsIssue catch (issue) {
      if (!mounted || !current()) return;
      if (issue == ChapterFlagsIssue.stale) {
        if (selection == _selectionRevision.value) _selection.clear();
        _refresh(chaptersOnly: true);
        notify(context, context.l10n.bookFlowListChanged);
      } else {
        notify(context, context.l10n.bookFlowFlagsUnavailable);
      }
    } catch (_) {
      if (mounted && current()) {
        notify(context, context.l10n.bookFlowFlagsUnavailable);
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  void _offerFlagUndo(
    ChapterFlagChange change, {
    required bool bookmark,
    required bool value,
    required bool Function() current,
  }) {
    final s = context.l10n;
    final count = change.changed.length;
    final message = switch ((bookmark, value)) {
      (true, true) => s.bookFlowBookmarksAdded(count),
      (true, false) => s.bookFlowBookmarksRemoved(count),
      (false, true) => s.bookFlowMarkedRead(count),
      (false, false) => s.bookFlowMarkedUnread(count),
    };
    final request = _refreshRequest;
    final visit = _flagVisit;
    final selection = _selectionRevision.value;
    var used = false;
    Future<void> undo() async {
      if (used) return;
      used = true;
      if (!current()) return;
      if (busy ||
          request != _refreshRequest ||
          visit != _flagVisit ||
          _selection.active ||
          selection != _selectionRevision.value) {
        notify(context, context.l10n.shelfUndoExpired);
        return;
      }
      setState(() => _applying = true);
      try {
        await (widget.library as ReviewedChapters).changeChapterFlags(
          book.id,
          change.changed,
          bookmark: bookmark,
          value: !value,
          revision: change.revision,
        );
        if (current()) _refresh(chaptersOnly: true);
      } catch (error) {
        if (!mounted || !current()) return;
        if (error == ChapterFlagsIssue.stale) {
          _refresh(chaptersOnly: true);
          notify(context, context.l10n.shelfUndoExpired);
        } else {
          notify(context, context.l10n.bookFlowFlagsUnavailable);
        }
      } finally {
        if (mounted) setState(() => _applying = false);
      }
    }

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          action: SnackBarAction(label: s.undo, onPressed: undo),
        ),
      );
  }

  void _queueMessage(String message, bool Function() sameSession) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        action: SnackBarAction(
          label: context.l10n.downloads,
          onPressed: () {
            if (sameSession() && !busy) unawaited(_action('queue'));
          },
        ),
      ),
    );
  }

  bool get _canTransfer =>
      ModalRoute.of(context)?.isCurrent == true && _scopeAvailable;

  bool get _scopeAvailable {
    final security = SecurityScope.maybeOf(context);
    return security?.sealed != true &&
        security?.busy != true &&
        identical(DownloadScope.of(context), service);
  }

  bool Function() _transferGuard({bool covered = false}) {
    final id = book.id;
    final library = widget.library;
    final privacy = _flagPrivacy;
    final owner = SecurityScope.maybeOf(context);
    final session = owner?.coverSession;
    final access = owner?.artRevision;
    return () =>
        mounted &&
        book.id == id &&
        widget.book.id == id &&
        privacy == _flagPrivacy &&
        identical(widget.library, library) &&
        identical(SecurityScope.maybeOf(context), owner) &&
        owner?.coverSession == session &&
        owner?.artRevision == access &&
        (covered
            ? ModalRoute.of(context)?.isActive == true && _scopeAvailable
            : _canTransfer);
  }

  Future<void> _exportSelected(_BookData shown) async {
    final Object exporter = widget.library;
    final catalog = shown.catalog;
    if (busy ||
        _filtering.value ||
        !_canTransfer ||
        exporter is! SelectedEpubExporter ||
        catalog == null) {
      return;
    }
    if (!_selection.active || _selection.count > 10000) {
      notify(context, context.l10n.bookFlowEpubSelection);
      return;
    }
    final indices = _selection.indices.toList(growable: false)..sort();
    for (final index in indices) {
      if (index < 0 || index >= shown.rows.length) {
        notify(context, context.l10n.bookFlowEpubStale);
        return;
      }
      if (!shown.rows[index].available) {
        notify(context, context.l10n.bookFlowEpubMissing);
        return;
      }
    }

    final source = data;
    final displayedBook = book;
    final revision = _selectionRevision.value;
    final privacy = _flagPrivacy;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final route = ModalRoute.of(context);
    final sameSession = _transferGuard();
    // The sheet covers this route during preview. Only the save may require
    // Book Details itself to be current again.
    bool unchanged() =>
        mounted &&
        route?.isActive == true &&
        identical(widget.library, exporter) &&
        identical(book, displayedBook) &&
        widget.book.id == displayedBook.id &&
        identical(source, data) &&
        _selection.active &&
        revision == _selectionRevision.value &&
        privacy == _flagPrivacy &&
        identical(SecurityScope.maybeOf(context), security) &&
        security?.sealed != true &&
        security?.busy != true &&
        security?.coverSession == session;
    setState(() => _applying = true);
    try {
      final snapshot = await source;
      if (!mounted || !sameSession()) return;
      if (!unchanged() ||
          !identical(snapshot.rows, shown.rows) ||
          snapshot.catalog?.readRevision != catalog.readRevision) {
        throw EpubExportIssue.stale;
      }
      final approved = await showSelectedEpubExportSheet(
        context,
        book: displayedBook,
        exporter: exporter,
        indices: List<int>.unmodifiable(indices),
        readRevision: catalog.readRevision,
        current: unchanged,
      );
      if (approved == null || !sameSession()) return;
      final visit = _flagVisit;
      bool current() => unchanged() && sameSession() && visit == _flagVisit;
      if (!current() || approved.review.readRevision != catalog.readRevision) {
        throw EpubExportIssue.stale;
      }
      final saved = await exporter.exportSelectedEpub(
        displayedBook,
        approved.selection,
        approved.review,
        approved.options,
        current: current,
      );
      if (!mounted || !saved || !current()) return;
      _editSelection(_selection.clear);
      notify(context, context.l10n.bookExported(approved.review.chapters));
    } catch (issue) {
      if (mounted && sameSession() && privacy == _flagPrivacy) {
        notify(context, epubExportMessage(context.l10n, issue));
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  Future<void> _resumeDownload(DownloadJob displayed) async {
    if (busy || _selection.active || !_canTransfer) return;
    final queue = service.queue;
    if (queue.issue != null ||
        !identical(_currentDownload?.job, displayed) ||
        displayed.failure == DownloadFailure.verification ||
        displayed.state == DownloadState.queued) {
      notify(context, context.l10n.downloadChanged);
      return;
    }
    final session = _transferGuard();
    final visit = _flagVisit;
    final revision = queue.revision;
    setState(() => _applying = true);
    try {
      final controls = await queue.reviewControls(
        revision: revision,
        bookIds: [displayed.bookId],
      );
      if (!mounted || !session() || visit != _flagVisit || _selection.active) {
        return;
      }
      if (queue.issue != null || queue.revision != revision) {
        notify(context, context.l10n.downloadChanged);
        return;
      }
      await controls[displayed.bookId]!(DownloadAction.resume);
    } catch (error) {
      if (mounted && session()) notify(context, context.l10n.problem(error));
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  Future<void> _chooseDownloads(
    _BookData current, {
    bool downloadAll = false,
  }) async {
    if (busy || _selection.active || !_canTransfer) return;
    final request = _refreshRequest;
    final sameSession = _transferGuard();
    bool stillCurrent() {
      if (!sameSession()) return false;
      if (request == _refreshRequest && !_selection.active) return true;
      notify(context, context.l10n.downloadChanged);
      return false;
    }

    final start = _startChapter(book, current);
    final List<int>? indices;
    setState(() => _applying = true);
    try {
      final pending = await service.queue.pending?.pendingChapters(book.id);
      if (!mounted || !stillCurrent()) return;
      if (pending != null &&
          pending.isNotEmpty &&
          current.mapped.every(
            (i) => current.rows[i].available || pending.contains(i),
          )) {
        _queueMessage(context.l10n.downloadAlreadyPending, sameSession);
        return;
      }
      indices = await chapterDownloads(
        context,
        current.rows,
        downloadAll: downloadAll,
        startIndex: start >= 0 ? start : 0,
        mapped: current.mapped,
        pending: pending,
        stillCurrent: stillCurrent,
      );
    } catch (error) {
      if (mounted && sameSession()) {
        notify(context, context.l10n.problem(error));
      }
      return;
    } finally {
      if (mounted) setState(() => _applying = false);
    }
    if (indices != null && mounted && stillCurrent()) {
      await _change(current, ChapterAction.download, targets: indices);
    }
  }

  Future<void> _choosePosition(_BookData current) async {
    if (busy || !_canTransfer) return;
    final request = _refreshRequest;
    final source = data;
    final sameSession = _transferGuard();
    final private = widget.settings.incognito;
    final extending = _selection.active;
    final revision = _selectionRevision.value;
    final intent = ++_searchIntent;
    if (!extending && _filtering.value) {
      if (!await _finishSearch(current) ||
          !mounted ||
          !sameSession() ||
          intent != _searchIntent ||
          request != _refreshRequest ||
          !identical(source, data) ||
          private != widget.settings.incognito ||
          busy ||
          _selection.active) {
        return;
      }
    }
    final query = _query.value;
    final visible = query.results(current.rows, current.prepared);
    if (visible.isEmpty) {
      notify(context, context.l10n.noMatchesFound);
      return;
    }
    final last = extending ? _selection.indices.last : null;
    FocusScope.of(context).unfocus();
    final result = await chooseChapterPosition(
      context,
      rows: current.rows,
      visible: visible,
      extendFrom: last,
    );
    if (result == null ||
        !mounted ||
        !sameSession() ||
        widget.settings.incognito != private) {
      return;
    }
    if (busy ||
        request != _refreshRequest ||
        !identical(source, data) ||
        intent != _searchIntent ||
        _filtering.value ||
        query.term != _search.text.trim() ||
        !identical(query, _query.value) ||
        extending != _selection.active ||
        revision != _selectionRevision.value ||
        extending && last != _selection.indices.last) {
      notify(context, context.l10n.bookFlowListChanged);
      return;
    }
    if (extending) {
      _editSelection(
        () => _selection.addRange(visible, result.from, result.to),
      );
    }
    _jumpToChapter(visible[result.to], slot: result.to);
  }

  void _jumpToChapter(int target, {required int slot}) {
    _searchIntent++;
    FocusScope.of(context).unfocus();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _anchor = target;
      _anchorSlot = slot;
      _restoredFraction = null;
    });
  }

  Future<void> _locate(
    _BookData current,
    List<int> visible,
    int target, {
    bool unread = false,
  }) async {
    final slot = target < 0 ? -1 : visible.indexOf(target);
    if (slot >= 0) {
      _jumpToChapter(target, slot: slot);
      return;
    }
    final query = _query.value;
    final clearFilters = unread
        ? current.firstUnread < 0
        : !current.prepared.contains(target);
    final clearSearch =
        query.term.isNotEmpty &&
        (unread || searchChapters(current.rows, [target], query.term).isEmpty);
    if (!clearFilters && !clearSearch) return;

    final session = _transferGuard();
    final source = data;
    final request = _refreshRequest;
    final privacy = _flagPrivacy;
    final intent = ++_searchIntent;
    bool active() =>
        mounted &&
        session() &&
        !busy &&
        !_selection.active &&
        request == _refreshRequest &&
        privacy == _flagPrivacy &&
        intent == _searchIntent &&
        !_filtering.value &&
        identical(query, _query.value) &&
        query.term == _search.text.trim() &&
        (unread || book.chapter == target);
    FocusScope.of(context).unfocus();
    if (!await confirmChapterReveal(
          context,
          unread: unread,
          clearSearch: clearSearch,
          clearFilters: clearFilters,
        ) ||
        !active() ||
        !identical(source, data)) {
      return;
    }

    var shown = current;
    if (clearFilters) {
      // Reuse the guarded view change, preserving the book's sort and labels.
      final next = _view.copyWith(filters: const {});
      await _setView(next);
      if (!active() || !identical(_view, next)) return;
      final refreshed = data;
      shown = await refreshed;
      if (!active() ||
          !identical(data, refreshed) ||
          !identical(current.rows, shown.rows)) {
        return;
      }
    }
    if (clearSearch) {
      _search.clear();
      _publishSearch(ChapterSearch(''));
    }
    final index = unread ? shown.firstUnread : target;
    final position = _query.value
        .results(shown.rows, shown.prepared)
        .indexOf(index);
    if (position >= 0) _jumpToChapter(index, slot: position);
  }

  void _revealChapterTools({bool search = false}) {
    if (busy || _selection.active || !_canTransfer) return;
    final source = data;
    final intent = ++_searchIntent;
    if (search && !_searching) setState(() => _searching = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          busy ||
          _selection.active ||
          !_canTransfer ||
          !identical(source, data) ||
          intent != _searchIntent) {
        return;
      }
      final tools = _toolsKey.currentContext;
      if (tools == null) return;
      // In an anchored list zero is the selected chapter. Reveal the
      // existing header sliver directly, leaving that anchor intact.
      final field = _searching ? _searchFocus.context : null;
      if (field != null) {
        _searchFocus.requestFocus();
        if (search) {
          _search.selection = TextSelection(
            baseOffset: 0,
            extentOffset: _search.text.length,
          );
        }
      }
      unawaited(Scrollable.ensureVisible(field ?? tools));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _toggleSearch() {
    if (busy || _selection.active) return;
    if (!_searching) {
      _revealChapterTools(search: true);
      return;
    }
    _searchIntent++;
    _cancelSearch();
    _searchFocus.unfocus();
    setState(() {
      _searching = false;
      _search.clear();
      _query.value = ChapterSearch('');
    });
  }

  void _cancelSearch() {
    _searchDelay?.cancel();
    _pendingSearch = null;
    _scan = null;
    _filtering.value = false;
  }

  // Prime the new snapshot before exposing it to synchronous row builders.
  Future<void> _prepareSearch(
    List<ChapterInfo> rows,
    List<int> prepared,
    bool Function() current,
  ) async {
    _cancelSearch();
    bool active() => mounted && current() && _searching;
    while (active()) {
      final text = _search.text;
      final query = _query.value.refine(text);
      if (query.term.isNotEmpty) {
        await query.scan(
          rows,
          prepared,
          current: () => active() && _search.text == text,
          yieldFrame: () => WidgetsBinding.instance.endOfFrame,
        );
      }
      if (!active()) return;
      if (_search.text != text) continue;
      if (!identical(_query.value, query)) _anchor = null;
      _query.value = query;
      return;
    }
  }

  void _searchChapters(String value, _BookData current) {
    // During a refresh the controller holds the draft. Only the incoming
    // snapshot is allowed to scan it or resolve a chapter target.
    if (!_searching || _selection.active || busy) return;
    _searchIntent++;
    _searchDelay?.cancel();
    _scan = null;
    final next = _query.value.refine(value);
    if (identical(next, _query.value)) {
      _cancelSearch();
      return;
    }
    _pendingSearch = next;
    // Only the direct source order can resolve an ordinal in constant time.
    // Other views use the same cancellable slices as a title search.
    final direct =
        _view.directOrder && next.term.startsWith('#') && next.number != null;
    if (!direct && ChapterSearch.defer(current.prepared.length, next.term)) {
      _filtering.value = true;
      _searchDelay = Timer(ChapterSearch.delay, () => _finishSearch(current));
      return;
    }
    _publishSearch(next);
  }

  void _publishSearch(ChapterSearch query) {
    _cancelSearch();
    if (_anchor != null) setState(() => _anchor = null);
    _query.value = query;
  }

  Future<bool> _finishSearch(_BookData current) {
    _searchDelay?.cancel();
    final pending = _pendingSearch;
    if (pending == null) return Future.value(true);
    return _scan ??= _scanChapters(pending, current);
  }

  Future<bool> _scanChapters(ChapterSearch query, _BookData current) async {
    bool active() => mounted && identical(_pendingSearch, query);
    final matches = await query.scan(
      current.rows,
      current.prepared,
      current: active,
      yieldFrame: () => WidgetsBinding.instance.endOfFrame,
    );
    if (!active() || matches == null) return false;
    _publishSearch(query);
    return true;
  }

  Future<void> _browseAuthor(String author) async {
    if (busy ||
        _selection.active ||
        !_canTransfer ||
        author != book.author ||
        author.trim().isEmpty) {
      return;
    }
    final original = book;
    final library = widget.library;
    final owner = ModalRoute.of(context);
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final access = security?.artRevision;
    final privacy = _flagPrivacy;
    bool current() =>
        mounted &&
        owner?.isActive == true &&
        original.id == widget.book.id &&
        original.id == book.id &&
        author == book.author &&
        identical(library, widget.library) &&
        !_selection.active &&
        privacy == _flagPrivacy &&
        identical(SecurityScope.maybeOf(context), security) &&
        security?.sealed != true &&
        security?.coverSession == session &&
        security?.artRevision == access;
    bool canOpen() => current() && _canTransfer && !_loading;

    setState(() => _applying = true);
    try {
      final id = await sheet<int>(
        context,
        LibraryAuthorResults(
          library: library,
          original: original,
          settings: widget.settings,
          current: current,
        ),
      );
      if (!mounted || id == null || id == original.id || !canOpen()) return;
      await openBookById(
        context,
        library: library,
        id: id,
        current: canOpen,
        open: (latest, active) async {
          if (!active()) return;
          await openLibraryBook(
            context,
            book: latest,
            library: library,
            settings: widget.settings,
          );
          if (current() && _canTransfer) _refresh(chaptersOnly: true);
        },
      );
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  Future<void> _organizeBook() async {
    if (busy || _selection.active || !_canTransfer) return;
    final session = _transferGuard();
    final library = widget.library;
    final id = book.id;
    await sheet<void>(context, CollectionsSheet(library: library, bookId: id));
    if (!session() || _applying) return;
    final source = data;
    setState(() => _applying = true);
    try {
      final current = await source;
      if (!session() || !identical(source, data)) return;
      final groups = await _categoryNames(
        library,
        id,
        () => session() && identical(source, data),
      );
      if (!session() ||
          !identical(source, data) ||
          listEquals(groups, current.categories)) {
        return;
      }
      setState(
        () => data = SynchronousFuture(current.withDisplay(groups: groups)),
      );
    } catch (_) {
      if (mounted && session() && identical(source, data)) {
        notify(context, context.l10n.shelfRefreshBookFailed);
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  Future<void> _website(
    LinkedBookReference link, {
    bool preview = false,
  }) async {
    if (busy ||
        _selection.active ||
        !SourceSiteButton.hasPublicLocation(link.book.url)) {
      return;
    }
    final id = book.id;
    final owner = service;
    if (!identical(owner.library, widget.library)) {
      notify(context, context.l10n.bookFlowEditionChanged);
      return;
    }
    if (widget.settings.incognito) {
      notify(context, context.l10n.pluginPrivacy);
      return;
    }
    final route = ModalRoute.of(context);
    final current = _transferGuard(covered: true);
    setState(() => _applying = true);
    try {
      final saved = await showBookWebPage(
        context,
        title: book.title,
        preview: preview,
        stillCurrent: current,
        target: (
          bookId: id,
          revision: link.revision,
          sourceId: link.sourceId,
          bookUrl: link.book.url,
        ),
        onCommitted: () => owner.forget(id),
      );
      if (!mounted ||
          !saved ||
          route?.isCurrent != true ||
          book.id != id ||
          !identical(DownloadScope.of(context), owner)) {
        return;
      }
      _refresh();
      notify(context, context.l10n.bookWebUpdated);
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  Future<void> _checkBook(LinkedBookReference shown) async {
    if (busy ||
        _selection.active ||
        !_canTransfer ||
        !identical(service.library, widget.library)) {
      return;
    }
    final settings = widget.settings;
    if (settings.incognito) {
      notify(context, context.l10n.bookFlowPrivateRefresh);
      return;
    }
    final id = book.id;
    final request = _refreshRequest;
    final attempt = ++_checkAttempt;
    final sameSession = _transferGuard();
    var revoked = false;
    var reported = false;
    void privacyChanged() {
      if (settings.incognito) revoked = true;
    }

    bool active() =>
        !revoked &&
        sameSession() &&
        identical(settings, widget.settings) &&
        !settings.incognito &&
        attempt == _checkAttempt;
    bool stopped() =>
        !active() ||
        _bookCheck == _BookCheck.stopping ||
        request != _refreshRequest;

    setState(() {
      _applying = true;
      _bookCheck = _BookCheck.running;
    });
    settings.addListener(privacyChanged);
    try {
      // Check the displayed edition before requesting any remote data. The
      // service rechecks grants and passes its own revision to the writer.
      final target = (await widget.library.refreshTargets([id])).singleOrNull;
      if (stopped()) {
        if (mounted && active() && _bookCheck == _BookCheck.running) {
          notify(context, context.l10n.bookFlowListChanged);
        }
        return;
      }
      if (target == null ||
          target.bookId != id ||
          target.sourceId != shown.sourceId ||
          target.revision != shown.revision ||
          target.book.url != shown.book.url) {
        throw const SourceFailure(SourceIssue.changed);
      }
      final added = await service.refresh(id, cancelled: stopped);
      if (!mounted || !active()) return;
      // A late stop can arrive after the write. Always reconcile the local
      // list and never interpret the cancellation sentinel as an empty update.
      final interrupted = stopped();
      _refresh();
      if (!interrupted || added > 0 && _bookCheck == _BookCheck.stopping) {
        final s = context.l10n;
        reported = true;
        notify(
          context,
          added > 0 ? s.shelfNewChapters(added) : s.noNewChapters,
        );
      } else if (_bookCheck == _BookCheck.running) {
        notify(context, context.l10n.bookFlowListChanged);
      }
    } catch (error) {
      if (!mounted || !active()) return;
      if (stopped()) {
        _refresh();
        return;
      }
      final s = context.l10n;
      if (error is DownloadException) {
        // Waking the queue can fail after new chapters were already saved.
        _refresh();
        _queueMessage(s.queueIssue(error.issue), active);
        return;
      }
      final issue = error is SourceFailure ? error.issue : null;
      if (issue == SourceIssue.changed || issue == SourceIssue.noLink) {
        _refresh();
        notify(context, s.bookFlowEditionChanged);
        return;
      }
      final website =
          SourceSiteButton.hasPublicLocation(shown.book.url) &&
          (issue == SourceIssue.verificationRequired ||
              issue == SourceIssue.authentication ||
              issue == SourceIssue.nativeVerification) &&
          (AppServicesScope.maybeOf(context)?.openBookWebView != null ||
              service.registry.repository is SourceBookSiteAccess);
      final retry = issue?.canRetry ?? false;
      final reviewLinks =
          _providers != null &&
          (issue == SourceIssue.disabled || issue == SourceIssue.removed);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(issue?.label(s) ?? s.shelfRefreshBookFailed),
          action: !website && !retry && !reviewLinks
              ? null
              : SnackBarAction(
                  label: website
                      ? s.bookWebsite
                      : reviewLinks
                      ? s.providerLinks
                      : s.retry,
                  onPressed: () {
                    if (!active() ||
                        busy ||
                        _selection.active ||
                        request != _refreshRequest) {
                      return;
                    }
                    if (reviewLinks) {
                      unawaited(_action('providers'));
                    } else {
                      unawaited(website ? _website(shown) : _checkBook(shown));
                    }
                  },
                ),
        ),
      );
    } finally {
      settings.removeListener(privacyChanged);
      if (mounted) {
        final stopping = _bookCheck == _BookCheck.stopping;
        setState(() {
          _bookCheck = null;
          _applying = false;
        });
        if (stopping && !reported && active()) {
          notify(context, context.l10n.bookFlowCheckEnded);
        }
      }
    }
  }

  Future<void> _removeBook() async {
    final active = _transferGuard();
    if (!active()) return;
    final selected = book;
    final owner = widget.library;
    final route = ModalRoute.of(context);
    final request = _refreshRequest;
    final revisions = _flagRevisions;
    bool current() => active() && request == _refreshRequest;
    Future<Book?> recheck() async {
      // The book may have been replaced before review in another window.
      // Compare what the user sees with a fresh summary and opening page.
      // The transaction then covers every edit made after review began.
      try {
        final latest = (await owner.shelfPage([selected.id])).single;
        if (!current()) return null;
        if (revisions != null && owner is ReviewedChapters) {
          final first = owner is ChapterWindowReader
              ? (await (owner as ChapterWindowReader).headingWindow(
                  selected.id,
                  current: current,
                ))?.first
              : await (owner as ReviewedChapters).chapterCatalog(
                  selected.id,
                  current: current,
                );
          if (first == null ||
              (first.readRevision, first.bookmarkRevision) != revisions) {
            throw BookRemovalIssue.changed;
          }
        }
        return latest;
      } on BookRemovalIssue {
        rethrow;
      } catch (_) {
        throw BookRemovalIssue.unavailable;
      }
    }

    try {
      final removed = await removeReviewedBook(
        context,
        book: selected,
        library: owner,
        active: active,
        current: current,
        recheck: recheck,
        onRemoved: () {
          // Ignore late row updates even if this route has since been covered.
          if (mounted &&
              identical(widget.library, owner) &&
              book.id == selected.id) {
            _refreshRequest++;
            unawaited(_subscription.cancel());
          }
        },
      );
      if (!removed) return;
    } on BookRemovalIssue catch (issue) {
      if (!mounted || !active()) return;
      notify(context, bookRemovalMessage(context.l10n, issue));
      if (issue == BookRemovalIssue.changed) _refresh();
      return;
    }
    if (!mounted ||
        !identical(widget.library, owner) ||
        book.id != selected.id) {
      return;
    }
    if (route?.isCurrent == true) {
      Navigator.pop(context);
    } else if (route != null && route.isActive) {
      route.navigator?.removeRoute(route);
    }
  }

  Future<void> _action(String action) async {
    if (busy || !_canTransfer) return;
    final owner = _transferGuard();
    final attachedToBook = _transferGuard(covered: true);
    final original = data;
    bool currentAction() => owner() && identical(original, data);
    bool currentDialog(BuildContext dialog) =>
        dialog.mounted &&
        ModalRoute.isCurrentOf(dialog) == true &&
        attachedToBook();
    setState(() => _applying = true);
    try {
      switch (action) {
        case 'search':
        case 'notes':
          final source = data;
          final session = _transferGuard();
          final privacy = _flagPrivacy;
          final focus = await showNotebook(
            context,
            notebook: widget.library,
            bookId: book.id,
            search: action == 'search',
          );
          if (mounted &&
              session() &&
              focus != null &&
              focus.bookId == book.id) {
            if (!identical(source, data) || privacy != _flagPrivacy) {
              notify(context, context.l10n.bookFlowListChanged);
              return;
            }
            final snapshot = await source;
            if (session() &&
                identical(source, data) &&
                privacy == _flagPrivacy) {
              await _open(
                snapshot,
                focus.index,
                focus: focus.isBookmark ? null : focus,
              );
            }
          }
        case 'updatePolicy':
          final Object store = widget.library;
          if (store is! BookUpdatePolicyStore) return;
          final saved = await sheet<bool>(
            context,
            BookUpdateSheet(book: book, store: store),
          );
          if (mounted && owner() && saved == true) {
            notify(context, context.l10n.bookUpdateSaved);
          }
        case 'health':
          final session = _transferGuard();
          final source = data;
          final privacy = _flagPrivacy;
          final current = await source;
          if (!mounted ||
              !session() ||
              !identical(source, data) ||
              privacy != _flagPrivacy) {
            return;
          }
          int? openIndex;
          final edition = _edition;
          final bookId = book.id;
          await sheet<void>(
            context,
            ChapterHealthSheet(
              library: widget.library,
              bookId: bookId,
              bookTitle: book.title,
              onOpenChapter: (index) => openIndex = index,
              onRepair: current.mapped.isEmpty
                  ? null
                  : (repairs) async {
                      if (!attachedToBook() || _edition != edition) {
                        throw const DownloadException(DownloadIssue.stale);
                      }
                      await service.queue.repair(bookId, repairs);
                      if (mounted && attachedToBook()) {
                        notify(
                          context,
                          context.l10n.healthQueued(repairs.length),
                        );
                      }
                    },
            ),
          );
          if (!mounted || !session()) return;
          if (openIndex != null) {
            if (!identical(source, data) || privacy != _flagPrivacy) {
              notify(context, context.l10n.bookFlowListChanged);
              return;
            }
            await _open(current, openIndex!);
          } else {
            _refresh();
          }
        case 'titleSearch':
          await showSourceSearch(
            context,
            registry: service.registry,
            onSave: service.save,
            initialQuery: book.title,
          );
          _refresh();
        case 'compare':
          final current = await original;
          if (!mounted || !currentAction()) return;
          final title = book.title;
          await Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => SourceComparisonPage(
                bookTitle: title,
                currentChapters: current.rows.length,
                currentSourceId: current.link?.sourceId,
                onSave: service.save,
              ),
            ),
          );
          _refresh();
        case 'providers':
        case 'migrate':
          if (_selection.active || !_canTransfer) return;
          final route = ModalRoute.of(context);
          final security = SecurityScope.maybeOf(context);
          final session = security?.coverSession;
          final settings = widget.settings;
          final library = widget.library;
          final id = book.id;
          // A provider page or the migration dialog can cover this route.
          // Only navigation and feedback require it to be topmost.
          bool attached() =>
              mounted &&
              route?.isActive == true &&
              book.id == id &&
              identical(widget.library, library) &&
              identical(widget.settings, settings) &&
              identical(
                context
                    .getInheritedWidgetOfExactType<DownloadScope>()
                    ?.downloads,
                service,
              ) &&
              identical(
                context
                    .getInheritedWidgetOfExactType<SecurityScope>()
                    ?.notifier,
                security,
              ) &&
              security?.coverSession == session &&
              security?.sealed != true;
          bool ready() =>
              attached() &&
              route?.isCurrent == true &&
              security?.busy != true &&
              !_selection.active;
          var snapshot = data;
          var current = await snapshot;
          if (!mounted || !ready() || !identical(snapshot, data)) return;
          if (action == 'providers') {
            final repository = _providers;
            if (repository == null) return;
            final migrate = await Navigator.of(context).push<bool>(
              MaterialPageRoute(
                builder: (_) => ProviderLinksPage(
                  book: book,
                  library: widget.library,
                  settings: widget.settings,
                  repository: repository,
                  registry: service.registry,
                  canMigrate: current.origin != null,
                  onRecovered: _refresh,
                ),
              ),
            );
            if (!mounted || migrate != true || !ready()) return;
            // A reviewed recovery may have changed the active link revision.
            snapshot = data;
            current = await snapshot;
            if (!mounted || !ready() || !identical(snapshot, data)) return;
          }
          if (current.origin == null) return;
          if (settings.incognito) {
            notify(context, context.l10n.sourceAccessPrivate);
            return;
          }
          final edition = _edition;
          bool active() =>
              attached() &&
              !settings.incognito &&
              security?.busy != true &&
              _edition == edition;
          final changed = await showMigration(
            context,
            book: book,
            service: service,
            origin: current.origin!,
            revision: current.link?.revision,
            active: active,
          );
          if (mounted && changed && attached()) {
            _refresh();
            if (ready() && !settings.incognito) {
              notify(context, context.l10n.bookLinksUpdated);
            }
          }
        case 'queue':
          if (!_canTransfer) return;
          final id = book.id;
          final library = widget.library;
          _opening = true;
          try {
            await showDownloads(context);
          } finally {
            _opening = false;
            if (mounted &&
                widget.book.id == id &&
                identical(widget.library, library)) {
              // Downloads can also open another detail page for this book.
              _refreshOnReturn(chaptersOnly: false);
            }
          }
        case 'archive':
        case 'unarchive':
        case 'pin':
        case 'unpin':
          final organizer = widget.library;
          if (organizer is! BookOrganizer ||
              SecurityScope.maybeOf(context)?.sealed == true ||
              ModalRoute.isCurrentOf(context) != true) {
            return;
          }
          final archiving = action == 'archive' || action == 'unarchive';
          await (organizer as BookOrganizer).organizeBooks(
            [book.id],
            archived: archiving ? action == 'archive' : null,
            pinned: archiving ? null : action == 'pin',
          );
          if (mounted &&
              ModalRoute.isCurrentOf(context) == true &&
              SecurityScope.maybeOf(context)?.sealed != true) {
            final labels = context.l10n;
            notify(context, switch (action) {
              'archive' => labels.organizeArchivedDone,
              'unarchive' => labels.organizeRestored,
              'pin' => labels.organizePinnedDone,
              _ => labels.organizeUnpinned,
            });
          }
        case 'favorite':
          if (!owner()) return;
          final library = widget.library;
          final id = book.id;
          final wanted = !book.favorite;
          bool canShowFavorite() {
            if (currentAction()) return true;
            // The write can commit while Details is covered. Re-read this
            // book on return without replaying the toggle or its old result.
            if (mounted &&
                widget.book.id == id &&
                identical(widget.library, library)) {
              _refreshOnReturn(chaptersOnly: true);
            }
            return false;
          }

          await library.favorite(id, wanted);
          if (!canShowFavorite()) return;
          final latest = (await library.shelfPage([id])).single;
          if (!mounted || !canShowFavorite()) return;
          if (latest.id != id || latest.favorite != wanted) {
            notify(context, context.l10n.shelfRefreshBookFailed);
            _refresh(chaptersOnly: true);
            return;
          }
          if (bookCatalogChanged(book, latest)) {
            _refresh(refreshedBook: latest);
          } else {
            setState(() => book = latest);
          }
        case 'export':
          final current = await original;
          final availableCount = current.availableCount;
          if (!mounted || !currentAction()) return;
          final reviewed = book;
          final options = await showEpubExportSheet(
            context,
            book: reviewed,
            availableChapters: availableCount,
          );
          if (!mounted || options == null || !owner()) return;
          if (!identical(original, data) || !identical(reviewed, book)) {
            notify(context, context.l10n.bookFlowEpubStale);
            return;
          }
          final saved = await widget.library.export(reviewed, options: options);
          if (mounted && owner() && saved) {
            notify(context, context.l10n.bookExported(reviewed.count));
          }
        case 'share':
          var sharing = false;
          // Only visible bibliographic data. No provider URLs, file paths,
          // reading activity or chapter text are included in this preview.
          final summary = [
            book.title,
            if (book.author.trim().isNotEmpty) book.author.trim(),
            context.l10n.bookCount(book.count),
          ].join('\n');
          await showDialog<void>(
            context: context,
            builder: (dialog) {
              final strings = dialog.l10n;
              return AlertDialog(
                title: Text(strings.share),
                content: SingleChildScrollView(child: SelectableText(summary)),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialog),
                    child: Text(strings.cancel),
                  ),
                  TextButton.icon(
                    onPressed: () {
                      if (sharing || !currentDialog(dialog)) return;
                      Navigator.pop(dialog);
                      unawaited(copyText(context, summary));
                    },
                    icon: const Icon(Icons.copy_rounded),
                    label: Text(strings.copy),
                  ),
                  if (canShareText)
                    FilledButton.icon(
                      icon: const Icon(Icons.share_outlined),
                      label: Text(strings.share),
                      onPressed: () async {
                        if (sharing || !currentDialog(dialog)) return;
                        sharing = true;
                        try {
                          final outcome = await shareText(summary);
                          if (!dialog.mounted || !currentDialog(dialog)) return;
                          if (outcome == TextShareResult.unavailable) {
                            notify(dialog, strings.statsShareUnavailable);
                          } else if (outcome == TextShareResult.handedOff) {
                            Navigator.pop(dialog);
                          }
                        } finally {
                          sharing = false;
                        }
                      },
                    ),
                ],
              );
            },
          );
        case 'info':
          final current = await original;
          if (!mounted || !currentAction()) return;
          final s = context.l10n;
          final link = current.link;
          final sourceLabel = link == null
              ? s.bookLocal
              : service.registry.find(link.sourceId)?.source.name ??
                    link.book.url.host;
          final status = switch (link?.publicationStatus) {
            null || 0 => book.publicationStatus,
            final code => code,
          };
          final statusLabel =
              s.bookPublication(status) ??
              (link == null ? s.bookLocal : s.unknown);
          final readCount = current.readCount;
          final downloadedCount = current.availableCount;
          final summaryLines = <String>[
            book.title,
            if (book.author.trim().isNotEmpty)
              '${s.author}: ${book.author.trim()}',
            '${s.source}: $sourceLabel',
            if (link != null) link.book.url.toString(),
            '${s.status}: $statusLabel',
            ?_updatedLabel(),
            '${s.chapters}: ${current.rows.length} · ${s.read}: $readCount · ${s.downloaded}: $downloadedCount',
            if (current.categories.isNotEmpty)
              '${s.categories}: ${current.categories.join(', ')}',
          ];
          List<String> importedLines(ImportedBookDetails? details) => [
            if (details != null && link == null) ...[
              if (details.language.isNotEmpty)
                '${s.language}: ${details.language}',
              if (details.series.isNotEmpty)
                '${s.bookFlowSeries}: ${details.series}',
              if (details.publisher.isNotEmpty)
                '${s.bookFlowPublisher}: ${details.publisher}',
            ],
          ];
          await showDialog<void>(
            context: context,
            builder: (context) => AlertDialog(
              insetPadding: MediaQuery.sizeOf(context).width < 360
                  ? const EdgeInsets.all(Space.lg)
                  : null,
              scrollable: true,
              title: Text(s.bookInfo),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(
                    book.title,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: Space.sm),
                  for (final line in summaryLines.skip(1)) ...[
                    SelectableText(line),
                    const SizedBox(height: Space.xs),
                  ],
                  if (link == null)
                    ValueListenableBuilder<ImportedBookDetails?>(
                      valueListenable: _imported,
                      builder: (_, details, _) => Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final line in importedLines(details)) ...[
                            SelectableText(line),
                            const SizedBox(height: Space.xs),
                          ],
                        ],
                      ),
                    ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () {
                    if (!currentDialog(context)) return;
                    unawaited(
                      copyText(
                        context,
                        [
                          ...summaryLines,
                          ...importedLines(_imported.value),
                        ].join('\n'),
                      ),
                    );
                  },
                  child: Text(s.copy),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(s.close),
                ),
              ],
            ),
          );
        case 'new_window':
          final opened = await AppServicesScope.bookWindowsOf(context)
              .openBookWindow(bookId: book.id);
          if (mounted && owner() && !opened) {
            notify(context, context.l10n.bookNewWindowError);
          }
        case 'remove':
          await _removeBook();
      }
    } on EpubExportIssue catch (issue) {
      if (mounted && owner()) {
        notify(context, epubExportMessage(context.l10n, issue));
      }
    } catch (_) {
      if (mounted && owner()) {
        final s = context.l10n;
        if (action == 'favorite' || action == 'remove') {
          notify(context, s.shelfUpdateFailed);
          _refresh(chaptersOnly: true);
        } else {
          notify(context, s.error);
        }
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  Future<void> _showActions(
    BuildContext context,
    _BookData? current, {
    required bool includeFavorite,
    required bool includeChapters,
  }) async {
    if (busy || _selection.active || !_canTransfer) return;
    final id = book.id;
    final request = _refreshRequest;
    final session = _transferGuard();
    final strings = context.l10n;
    final canOpenWindow = AppServicesScope.bookWindowsOf(context).supported;
    // Public captures accept only a query-free document. A live visit keeps
    // the exact reviewed URL, including a supported language selection.
    final document = current?.link?.book.url;
    final canVisit =
        document != null && SourceSiteButton.hasPublicLocation(document);
    final canPreview =
        canVisit &&
        !document.hasQuery &&
        !document.hasFragment &&
        AppServicesScope.maybeOf(context)?.openBookPreview != null;
    final action = await sheet<String>(
      context,
      Builder(
        builder: (dialog) {
          void choose(String value) {
            if (ModalRoute.of(dialog)?.isCurrent == true) {
              Navigator.pop(dialog, value);
            }
          }

          Widget item(String value, IconData icon, String title) => ListTile(
            leading: Icon(icon),
            title: Text(title),
            onTap: () => choose(value),
          );
          return SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: Space.lg),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    Space.lg,
                    Space.md,
                    Space.lg,
                    Space.sm,
                  ),
                  child: Semantics(
                    header: true,
                    child: Text(
                      strings.bookActions,
                      style: Theme.of(dialog).textTheme.titleLarge,
                    ),
                  ),
                ),
                if (includeChapters)
                  item(
                    'chapters',
                    _searching
                        ? Icons.search_rounded
                        : Icons.format_list_numbered_rounded,
                    _searching ? strings.searchChapters : strings.chapters,
                  ),
                if (includeFavorite)
                  item(
                    'favorite',
                    book.favorite
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    book.favorite
                        ? strings.bookUnfavorite
                        : strings.bookFavorite,
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Space.lg),
                  child: OverflowBar(
                    spacing: Space.sm,
                    overflowSpacing: Space.xs,
                    overflowAlignment: OverflowBarAlignment.start,
                    children: [
                      for (final (action, icon, label) in [
                        ('search', Icons.search_rounded, strings.bookSearch),
                        ('notes', Icons.notes_rounded, strings.bookNotes),
                      ])
                        FilledButton.tonalIcon(
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, Space.target),
                          ),
                          icon: Icon(icon),
                          label: Text(label),
                          onPressed: () => choose(action),
                        ),
                    ],
                  ),
                ),
                if (current != null && current.link != null)
                  SourceIllustratedAction(
                    link: current.link!,
                    bookId: id,
                    bookContext: context,
                    onOpenChapter: current.firstReadable < 0
                        ? null
                        : () => choose('illustrated'),
                  ),
                if (current != null && current.link != null)
                  SourceAttachmentAction(
                    link: current.link!,
                    bookId: id,
                    bookContext: context,
                  ),
                if (canOpenWindow)
                  item(
                    'new_window',
                    Icons.open_in_new_rounded,
                    strings.bookNewWindow,
                  ),
                const Divider(),
                item('info', Icons.info_outline_rounded, strings.bookInfo),
                item('share', Icons.share_outlined, strings.share),
                if (canVisit)
                  item('website', Icons.public_rounded, strings.bookWebsite),
                if (canPreview)
                  item(
                    'bookPreview',
                    Icons.preview_outlined,
                    strings.bookWebLoadPreview,
                  ),
                if (current?.link != null &&
                    widget.library is BookUpdatePolicyStore)
                  item(
                    'updatePolicy',
                    Icons.update_rounded,
                    strings.bookUpdatePolicy,
                  ),
                if (_providers != null)
                  item('providers', Icons.link_rounded, strings.providerLinks),
                if (current?.origin != null)
                  item('migrate', Icons.swap_horiz_rounded, strings.migrate),
                item(
                  'compare',
                  Icons.compare_arrows_rounded,
                  strings.comparisonTitle,
                ),
                if (current?.canDownload == true && !downloading)
                  item('download', Icons.download_rounded, strings.downloadAll),
                item('health', Icons.fact_check_outlined, strings.healthCheck),
                item('export', Icons.file_upload_outlined, strings.exportEpub),
                const Divider(),
                if (widget.library case final BookOrganizer organizer)
                  BookOrganizationMenu(organizer: organizer, bookId: id),
                ListTile(
                  leading: const Icon(Icons.delete_outline_rounded),
                  title: Text(strings.bookRemove),
                  iconColor: Theme.of(dialog).colorScheme.error,
                  textColor: Theme.of(dialog).colorScheme.error,
                  onTap: () => choose('remove'),
                ),
              ],
            ),
          );
        },
      ),
    );
    if (!mounted || action == null || busy || _selection.active || !session()) {
      return;
    }
    if (request != _refreshRequest) {
      notify(this.context, this.context.l10n.bookFlowListChanged);
      return;
    }
    if (action == 'chapters') {
      _revealChapterTools();
      return;
    }
    if (action == 'illustrated' && current != null) {
      await _resume(current);
      return;
    }
    if (action == 'website' ||
        action == 'bookPreview' ||
        action == 'download') {
      if (current == null) return;
      if (action == 'download') {
        await _chooseDownloads(current, downloadAll: true);
      } else if (current.link case final link?) {
        await _website(link, preview: action == 'bookPreview');
      }
      return;
    }
    await _action(action);
  }

  @override
  Widget build(BuildContext context) => BookCoverWindow(
    revision: (widget.library, book.id, _artworkRevision),
    settings: widget.settings,
    child: _BookAccent(
      library: widget.library,
      book: book,
      settings: widget.settings,
      child: Builder(builder: _buildBook),
    ),
  );

  Widget _buildBook(BuildContext context) => FutureBuilder<_BookData>(
    future: data,
    builder: (context, snapshot) {
      final current = snapshot.data;
      final selected = _selection.indices;
      final selecting = current != null && selected.isNotEmpty;
      final visible = selecting
          ? _query.value.results(current.rows, current.prepared)
          : const <int>[];
      final source = data;
      final scope = _query.value;
      bool canEdit(int revision) =>
          mounted &&
          !busy &&
          _selection.active &&
          revision == _selectionRevision.value &&
          !_filtering.value &&
          identical(source, data) &&
          identical(scope, _query.value) &&
          _canTransfer;
      void clear() => _editSelection(_selection.clear);
      final start = current == null ? -1 : _startChapter(book, current);
      return CallbackShortcuts(
        bindings: {
          if (current != null && !busy && !selecting) ...{
            const SingleActivator(
              LogicalKeyboardKey.keyF,
              control: true,
              includeRepeats: false,
            ): () =>
                _revealChapterTools(search: true),
            const SingleActivator(
              LogicalKeyboardKey.keyF,
              meta: true,
              includeRepeats: false,
            ): () =>
                _revealChapterTools(search: true),
            if (_searching)
              const SingleActivator(
                LogicalKeyboardKey.escape,
                includeRepeats: false,
              ): _toggleSearch,
          },
          if (current != null && !busy)
            const SingleActivator(
              LogicalKeyboardKey.keyG,
              control: true,
              includeRepeats: false,
            ): () =>
                _choosePosition(current),
        },
        child: ListenableBuilder(
          listenable: widget.settings,
          builder: (context, _) => LayoutBuilder(
            builder: (context, constraints) {
              final wide = _wideDetails(
                constraints.biggest,
                MediaQuery.textScalerOf(context).scale(16),
              );
              final bodyHeight =
                  constraints.maxHeight -
                  kToolbarHeight -
                  MediaQuery.paddingOf(context).vertical -
                  MediaQuery.viewInsetsOf(context).bottom;
              final pinTools =
                  wide &&
                  bodyHeight >= 460 + Space.sm + Space.lg &&
                  _view.filters.isEmpty &&
                  MediaQuery.textScalerOf(context).scale(16) <= 20;
              final maxWidth = wide ? Space.maxWidth : 720.0;
              final inset = constraints.maxWidth > maxWidth
                  ? (constraints.maxWidth - maxWidth) / 2
                  : 0.0;
              final safeWidth =
                  constraints.maxWidth -
                  MediaQuery.paddingOf(context).horizontal;
              final floating =
                  !wide &&
                  widget.settings.novelInfoFab &&
                  !selecting &&
                  start >= 0;
              return ValueListenableBuilder<int>(
                valueListenable: _selectionRevision,
                child: snapshot.hasError
                    ? EmptyPanel(
                        title: context.l10n.bookUnavailable,
                        message: context.l10n.bookRetry,
                        action: FilledButton(
                          onPressed: _refresh,
                          child: Text(context.l10n.retry),
                        ),
                      )
                    : current == null
                    ? _openingDetails(context, wide)
                    : _content(context, current, start, wide, pinTools),
                builder: (context, revision, content) => PopScope(
                  canPop: !selecting && !_searching,
                  onPopInvokedWithResult: (popped, _) {
                    if (popped) return;
                    if (selecting && !_applying) {
                      clear();
                    } else if (!selecting && _searching && !busy) {
                      _toggleSearch();
                    }
                  },
                  child: Scaffold(
                    extendBodyBehindAppBar: !selecting,
                    appBar: selecting
                        ? chapterSelectionBar(
                            context,
                            count: selected.length,
                            visibleCount: visible.length,
                            availableWidth: safeWidth,
                            onRange: () {
                              if (canEdit(revision)) {
                                unawaited(_choosePosition(current));
                              }
                            },
                            busy: _applying,
                            loading: _loading,
                            close: clear,
                            selectAll: () {
                              if (canEdit(revision)) {
                                _editSelection(() => _selection.all(visible));
                              }
                            },
                            invert: () {
                              if (canEdit(revision)) {
                                _editSelection(
                                  () => _selection.invert(visible),
                                );
                              }
                            },
                            between: () {
                              if (canEdit(revision)) {
                                _editSelection(
                                  () => _selection.between(visible),
                                );
                              }
                            },
                          )
                        : _appBar(
                            context,
                            current,
                            wide,
                            pinTools,
                            inset,
                            safeWidth - 2 * inset,
                          ),
                    floatingActionButton: floating && current != null
                        ? _resumeFab(context, current)
                        : null,
                    bottomNavigationBar: selecting
                        ? ChapterActionBar(
                            rows: current.rows,
                            selected: selected,
                            mapped: current.mapped,
                            selectionRevision: revision,
                            toggledIndex: _toggledIndex,
                            onExportEpub:
                                widget.library is SelectedEpubExporter &&
                                    current.catalog != null
                                ? () {
                                    if (canEdit(revision)) {
                                      unawaited(_exportSelected(current));
                                    }
                                  }
                                : null,
                            onAction: busy
                                ? null
                                : (action) {
                                    if (canEdit(revision)) {
                                      unawaited(_change(current, action));
                                    }
                                  },
                          )
                        : null,
                    body: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (!selecting && _showBackdrop(context))
                          DetailBackdropLayer(
                            scrollOffset: _scrollOffset,
                            height:
                                MediaQuery.paddingOf(context).top +
                                kToolbarHeight +
                                (wide ? 160.0 : 216.0),
                            cover: _cover(200),
                          ),
                        SafeArea(
                          top: false,
                          child: Padding(
                            padding: EdgeInsets.only(
                              top: selecting
                                  ? 0.0
                                  : MediaQuery.paddingOf(context).top +
                                        kToolbarHeight,
                            ),
                            child: Center(
                              child: ConstrainedBox(
                                constraints: BoxConstraints(maxWidth: maxWidth),
                                child: content,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
    },
  );

  PreferredSizeWidget _appBar(
    BuildContext context,
    _BookData? current,
    bool wide,
    bool pinTools,
    double inset,
    double available,
  ) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final sync = _bookCheck != null || current?.link != null;
    final chaptersInMenu =
        !wide &&
        !pinTools &&
        available <
            kToolbarHeight +
                Space.target * (sync ? 3 : 2) +
                2 * Space.sm +
                Space.xs;
    final favoriteInMenu =
        available <
        kToolbarHeight +
            Space.target * (sync ? 4 : 3) +
            MediaQuery.textScalerOf(context).scale(96);
    return DetailAppBar(
      scrollOffset: _scrollOffset,
      transparent: true,
      showTitleWhenTransparent:
          wide || _anchor != null || (current == null && !_loading),
      leadingWidth: kToolbarHeight + inset,
      leading: const BackButton(),
      trailingInset: inset,
      title: MetadataLabel(
        book.title,
        style: theme.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w600,
        ),
      ),
      actions: [
        if (!pinTools && !chaptersInMenu && current != null)
          ValueListenableBuilder<bool>(
            valueListenable: _compactResume,
            builder: (context, compact, _) =>
                !wide || compact || _anchor != null
                ? IconButton(
                    tooltip: _searching ? s.searchChapters : s.chapters,
                    onPressed: busy ? null : () => _revealChapterTools(),
                    icon: Icon(
                      _searching
                          ? Icons.search_rounded
                          : Icons.format_list_numbered_rounded,
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        if (!favoriteInMenu)
          BookFavoriteButton(
            book: book,
            onPressed: busy || current == null
                ? null
                : () => _action('favorite'),
          ),
        if (_bookCheck != null)
          IconButton(
            tooltip: _bookCheck == _BookCheck.stopping
                ? s.bookFlowStoppingCheck
                : s.appHomeStopUpdate,
            onPressed: _bookCheck == _BookCheck.running
                ? () => setState(() => _bookCheck = _BookCheck.stopping)
                : null,
            icon: const SizedBox.square(
              dimension: 24,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  LoadingSpinner(strokeWidth: 2),
                  Icon(Icons.stop_rounded, size: 16),
                ],
              ),
            ),
          )
        else if (current?.link case final link?)
          IconButton(
            tooltip: s.bookFlowCheckBook,
            onPressed: busy ? null : () => _checkBook(link),
            icon: const Icon(Icons.sync_rounded),
          ),
        IconButton(
          tooltip: s.bookActions,
          icon: const Icon(Icons.more_vert_rounded),
          onPressed: busy || current == null
              ? null
              : () => _showActions(
                  context,
                  current,
                  includeFavorite: favoriteInMenu,
                  includeChapters: chaptersInMenu,
                ),
        ),
      ],
    );
  }

  String _readLabel(AppStrings s) => book.finished
      ? s.bookAgain
      : book.started
      ? s.continueReading
      : s.bookStart;

  Widget _readButton(BuildContext context, _BookData current) =>
      FilledButton.icon(
        onPressed: busy || _selection.active ? null : () => _resume(current),
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(Space.target),
        ),
        icon: const Icon(Icons.menu_book_rounded),
        label: Text(_readLabel(context.l10n), textAlign: TextAlign.center),
      );

  Widget _resumeFab(BuildContext context, _BookData current) {
    final colors = Theme.of(context).colorScheme;
    final label = _readLabel(context.l10n);
    return ValueListenableBuilder<bool>(
      valueListenable: _compactResume,
      builder: (context, compact, _) => FloatingActionButton.extended(
        isExtended:
            !compact &&
            _anchor == null &&
            !_searching &&
            MediaQuery.viewInsetsOf(context).bottom == 0,
        tooltip: label,
        backgroundColor: colors.primary,
        foregroundColor: colors.onPrimary,
        onPressed: busy ? null : () => _resume(current),
        icon: const Icon(Icons.menu_book_rounded),
        label: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * .48,
          ),
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ),
    );
  }

  Widget _openingDetails(BuildContext context, bool wide) {
    if (SecurityScope.maybeOf(context)?.sealed == true) {
      return const SizedBox.shrink();
    }
    final s = context.l10n;
    final unread = book.unread;
    final downloaded = book.downloaded;
    final header = IgnorePointer(
      child: ExcludeFocus(
        child: BookHeader(
          key: _headerKey,
          inLibrary: true,
          loading: true,
          title: book.title,
          author: book.author,
          savedPublicationStatus: book.publicationStatus,
          chapters: book.count,
          chapterLabel: unread == null ? s.appHomeChapters(book.count) : null,
          read: book.count - (unread ?? book.count),
          offlineStatus: downloaded == null
              ? null
              : s.bookOfflineStatus(downloaded, book.count),
          showBackdrop: false,
          cover: _cover,
        ),
      ),
    );
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        if (!wide) const Center(child: LoadingSpinner.page(size: 128)),
        if (_edition == null)
          ValueListenableBuilder<ImportedBookDetails?>(
            valueListenable: _imported,
            builder: (context, details, _) => details == null
                ? const SizedBox.shrink()
                : BookSynopsis(text: details.synopsis, preview: true),
          ),
      ],
    );
    if (wide) {
      return _wideLayout(
        context,
        details,
        const Center(child: LoadingSpinner.page()),
      );
    }
    return Align(
      alignment: AlignmentDirectional.topCenter,
      child: SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.lg, 0),
        child: details,
      ),
    );
  }

  Widget _content(
    BuildContext context,
    _BookData current,
    int start,
    bool wide,
    bool pinTools,
  ) => ListenableBuilder(
    listenable: _searchChanges,
    child: _header(context, current, start, wide),
    builder: (context, details) => _chapterLayout(
      context,
      current,
      _query.value.results(current.rows, current.prepared),
      details!,
      start,
      wide,
      pinTools,
    ),
  );

  Widget _chapterLayout(
    BuildContext context,
    _BookData current,
    List<int> visible,
    Widget details,
    int start,
    bool wide,
    bool pinTools,
  ) {
    final selecting = _selection.active;
    final tools = _tools(context, current, visible);
    if (!wide) {
      return _chapters(
        current,
        visible,
        header: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: Space.sm),
            details,
            const Divider(height: Space.xl),
            tools,
          ],
        ),
        endPadding: widget.settings.novelInfoFab && !selecting && start >= 0
            ? Space.target + 2 * Space.lg
            : 0,
      );
    }

    return _wideLayout(
      context,
      details,
      !pinTools
          ? _chapters(current, visible, header: tools)
          : Column(
              children: [
                if (!selecting) Padding(padding: Space.gutter, child: tools),
                Expanded(child: _chapters(current, visible)),
              ],
            ),
      readButton: start >= 0 ? _readButton(context, current) : null,
    );
  }

  Widget _wideLayout(
    BuildContext context,
    Widget details,
    Widget chapters, {
    Widget? readButton,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        Space.lg,
        Space.sm,
        Space.lg,
        Space.lg,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 2,
            child: Material(
              color: Theme.of(
                context,
              ).colorScheme.surfaceContainerLow.withValues(alpha: 0.90),
              shape: RoundedRectangleBorder(
                borderRadius: Space.card,
                side: BorderSide(
                  color: Theme.of(
                    context,
                  ).colorScheme.outlineVariant.withValues(alpha: 0.28),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      controller: _wideDetailsScroll,
                      primary: false,
                      padding: const EdgeInsets.fromLTRB(
                        Space.lg,
                        Space.md,
                        Space.lg,
                        Space.md,
                      ),
                      child: details,
                    ),
                  ),
                  if (readButton != null)
                    Padding(
                      padding: const EdgeInsets.all(Space.lg),
                      child: readButton,
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: Space.lg),
          Expanded(flex: 3, child: chapters),
        ],
      ),
    );
  }

  Widget _chapters(
    _BookData current,
    List<int> visible, {
    Widget? header,
    double endPadding = 0,
  }) {
    final parts = current.rows;
    final selecting = _selection.active;
    final query = _query.value;
    final source = data;
    final disabled = busy || _filtering.value;
    bool actionable() =>
        mounted &&
        !busy &&
        _canTransfer &&
        !_filtering.value &&
        identical(query, _query.value) &&
        identical(source, data) &&
        selecting == _selection.active &&
        query.term == _search.text.trim();
    final anchor = _anchorIn(visible);
    return ChapterList(
      key: ValueKey(_listGeneration),
      controller: _scroll,
      header: header,
      endPadding: endPadding,
      count: visible.length,
      anchor: header == null && anchor == 0 ? null : anchor,
      anchorPosition: _restoredFraction ?? (header == null ? 0 : .3),
      row: (context, i) {
        final index = visible[i];
        final info = parts[index];
        final mapped = current.mapped.contains(index);
        return _ChapterSlot(
          key: ValueKey(index),
          mountedRows: _mountedRows,
          query: query,
          slot: i,
          index: index,
          title: info.title,
          builder: (redraw) => ChapterRow(
            index: index,
            info: info,
            mapped: mapped,
            current: index == book.chapter && book.started,
            selecting: selecting,
            selected: _selection.indices.contains(index),
            numbersOnly: _view.numbersOnly,
            revealed: !selecting && i == anchor && _restoredFraction == null,
            highlight: query.pattern,
            matchNumber: query.number == index + 1,
            showUpload: _view.order == ChapterOrder.uploaded,
            showFetched: _view.order == ChapterOrder.fetched,
            linkedBook: current.link != null,
            extend: disabled || !selecting
                ? null
                : () {
                    if (actionable()) {
                      _editSelection(() => _selection.extend(visible, index));
                    }
                  },
            open: disabled || !info.available && !mapped
                ? null
                : () {
                    if (actionable()) unawaited(_open(current, index));
                  },
            select: disabled
                ? null
                : () {
                    if (!actionable()) return;
                    FocusScope.of(context).unfocus();
                    _editSelection(
                      () => _selection.toggle(index),
                      index: index,
                      redraw: redraw,
                    );
                  },
            transfer: disabled
                ? null
                : () {
                    if (!actionable()) return;
                    unawaited(
                      _change(
                        current,
                        info.available
                            ? ChapterAction.remove
                            : ChapterAction.download,
                        targets: [index],
                      ),
                    );
                  },
          ),
        );
      },
    );
  }

  String? _updatedLabel() {
    final seconds = book.lastUpdated;
    if (!widget.settings.showLastUpdateTime ||
        !seconds.isFinite ||
        seconds <= 0 ||
        seconds > 253402300799) {
      return null;
    }
    final date = DateTime.fromMillisecondsSinceEpoch((seconds * 1000).round());
    final local = MaterialLocalizations.of(context);
    return context.l10n.optionsUpdatedAt(
      local.formatMediumDate(date),
      local.formatTimeOfDay(
        TimeOfDay.fromDateTime(date),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      ),
    );
  }

  Widget _downloadStatus(BuildContext context, _BookDownload status) {
    final s = context.l10n;
    final job = status.job;
    final enabled = !busy && !_selection.active;
    final retry = job.state == DownloadState.failed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ActionTile(
          icon: Icons.downloading_rounded,
          title: s.downloads,
          subtitle: [
            s.jobProgress(job, active: status.active),
            if (job.failure case final reason?) s.failure(reason),
            if (status.issue case final issue?) s.queueIssue(issue),
          ].join('\n'),
          onTap: enabled ? () => _action('queue') : null,
        ),
        // Verification remains an explicit one-book action in Downloads.
        if (job.state != DownloadState.queued &&
            job.failure != DownloadFailure.verification &&
            status.issue == null)
          TextButton.icon(
            onPressed: enabled ? () => _resumeDownload(job) : null,
            icon: Icon(
              retry ? Icons.refresh_rounded : Icons.play_arrow_rounded,
            ),
            label: Text(retry ? s.retry : s.resume),
          ),
      ],
    );
  }

  Widget _cover(double width) =>
      BookCover(book: book, library: widget.library, width: width);

  bool _showBackdrop(BuildContext context) =>
      book.hasCover &&
      !widget.settings.hideNovelBackdrop &&
      !widget.settings.reduceMotion &&
      !MediaQuery.disableAnimationsOf(context) &&
      !MediaQuery.highContrastOf(context) &&
      SecurityScope.maybeOf(context)?.hideArtwork != true;

  Widget _header(
    BuildContext context,
    _BookData current,
    int start,
    bool wide,
  ) {
    final s = context.l10n;
    final link = current.link;
    final parts = current.rows;
    final selecting = _selection.active;
    final options = widget.settings.similarTitles;
    final localGenres =
        link == null &&
        options.enabled &&
        !options.exploreOnly &&
        options.match == SimilarMatch.genre;
    Widget suggestions(List<String>? genres) => SimilarTitles(
      service: service,
      settings: widget.settings,
      bookId: book.id,
      title: book.title,
      sourceId: link?.sourceId ?? book.sourceId,
      originalUrl: link?.book.url.toString(),
      onSave: localGenres ? null : service.save,
      genres: genres,
      explore: false,
      enabled: !busy && !selecting,
      onReturn: _refresh,
    );
    final belowHeader = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!wide && !widget.settings.novelInfoFab && start >= 0)
          _readButton(context, current),
        ValueListenableBuilder<_BookDownload?>(
          valueListenable: _download,
          builder: (context, status, _) => status == null
              ? const SizedBox.shrink()
              : _downloadStatus(context, status),
        ),
        if (link != null) ...[
          SourceVideoAction.inline(
            key: ValueKey((book.id, link.sourceId, link.revision)),
            link: link,
            bookId: book.id,
          ),
          BookSynopsis(text: link.summary),
        ],
        if (link?.genres case final genres?)
          BookTagChips(title: s.genres, tags: genres),
        if (link == null)
          ValueListenableBuilder<ImportedBookDetails?>(
            valueListenable: _imported,
            builder: (context, details, _) {
              if (details == null || !wide && _deferImported) {
                return const SizedBox.shrink();
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  BookSynopsis(text: details.synopsis),
                  BookTagChips(
                    title: context.l10n.genres,
                    tags: details.genres,
                  ),
                ],
              );
            },
          ),
        if (current.categories.isNotEmpty)
          BookTagChips(
            title: s.categories,
            tags: current.categories,
            isCategoryList: true,
            onManage: busy || selecting ? null : _organizeBook,
          ),
        BookReviewStrip(bookId: book.id, bookTitle: book.title),
        if (widget.settings.showCharacterArtInDetails)
          ActionTile(
            icon: Icons.palette_outlined,
            title: s.characterArtGallery,
            onTap: busy || selecting
                ? null
                : () => showCharacterArtGalleryPage(
                    context,
                    bookTitle: book.title,
                    bookAuthor: book.author,
                  ),
          ),
        if (localGenres && _importRead != null)
          // Wait for the existing header read before reporting missing
          // genres. Keep its list identity stable for the local query.
          FutureBuilder<void>(
            future: _importRead,
            builder: (_, snapshot) {
              if (snapshot.connectionState != ConnectionState.done ||
                  !wide && _deferImported) {
                return const SizedBox.shrink();
              }
              return suggestions(_imported.value?.genres);
            },
          )
        else
          suggestions(link?.genres),
      ],
    );
    return IgnorePointer(
      ignoring: selecting,
      child: ExcludeFocus(
        excluding: selecting,
        child: Padding(
          padding: const EdgeInsets.only(bottom: Space.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ValueListenableBuilder<Future<bool>>(
                valueListenable: _tracked,
                builder: (_, tracked, _) => FutureBuilder<bool>(
                  future: tracked,
                  builder: (_, status) => BookHeader(
                    key: _headerKey,
                    title: book.title,
                    onSearch: busy ? null : () => _action('titleSearch'),
                    onAuthorSearch: busy || selecting ? null : _browseAuthor,
                    publicationStatus: link?.publicationStatus,
                    savedPublicationStatus: book.publicationStatus,
                    tracked: status.data ?? false,
                    onTrack: trackingSupported && !busy && !selecting
                        ? () => showBookTracking(
                            context,
                            bookId: book.id,
                            title: book.title,
                            chapter: current.lastReadOrdinal,
                            chapterCount: parts.length,
                          )
                        : null,
                    onOrganize: busy || selecting ? null : _organizeBook,
                    onRemove: busy || selecting
                        ? null
                        : () => _action('remove'),
                    sourceAction:
                        link == null ||
                            !SourceSiteButton.hasPublicLocation(link.book.url)
                        ? null
                        : IconButton.filledTonal(
                            tooltip: s.bookWebsite,
                            icon: const Icon(Icons.public_rounded),
                            onPressed: busy || selecting
                                ? null
                                : () => _website(link),
                          ),
                    author: book.author,
                    source: link == null
                        ? null
                        : service.registry.find(link.sourceId)?.source.name ??
                              link.book.url.host,
                    chapters: parts.length,
                    read: current.readCount,
                    inLibrary: true,
                    offlineStatus: s.bookOfflineStatus(
                      current.availableCount,
                      parts.length,
                    ),
                    updatedLabel: _updatedLabel(),
                    showBackdrop: false,
                    cover: _cover,
                  ),
                ),
              ),
              const SizedBox(height: Space.md),
              belowHeader,
            ],
          ),
        ),
      ),
    );
  }

  Widget _tools(BuildContext context, _BookData current, List<int> visible) {
    final parts = current.rows;
    final selecting = _selection.active;
    final source = data;
    final query = _query.value;
    final pending = _filtering.value || _loading && _searching;
    final firstUnread = pending
        ? -1
        : query.term.isEmpty
        ? current.firstUnread
        : query.firstUnread(parts, current.prepared);
    bool actionable() =>
        mounted &&
        !busy &&
        !_selection.active &&
        _canTransfer &&
        !_filtering.value &&
        identical(source, data) &&
        identical(query, _query.value) &&
        query.term == _search.text.trim();
    return Column(
      key: _toolsKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_streamingChapters)
          Padding(
            padding: const EdgeInsets.only(bottom: Space.xs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  context.l10n.bookLoadingChapters(
                    _streamingChapterCount ?? parts.length,
                  ),
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: Space.xs),
                const LinearProgressIndicator(),
              ],
            ),
          ),
        ChapterTools(
          view: _view,
          search: _searching ? _search : null,
          searchFocus: _searchFocus,
          active: !busy && !selecting,
          editingDuringRefresh:
              _loading && !_applying && !_opening && !_resuming && !selecting,
          onSearch: _toggleSearch,
          onJump: () {
            if (identical(source, data)) unawaited(_choosePosition(current));
          },
          visibleCount: pending ? null : visible.length,
          totalCount: parts.length,
          onSubmit: (value) async {
            if (busy ||
                _selection.active ||
                !_searching ||
                !identical(source, data) ||
                value != _search.text ||
                value.trim().isEmpty ||
                !_canTransfer) {
              return;
            }
            if ((_pendingSearch ?? _query.value).term != value.trim()) {
              _searchChapters(value, current);
            }
            final intent = ++_searchIntent;
            final sameSession = _transferGuard();
            final privacy = _flagPrivacy;
            final visit = _flagVisit;
            if (!await _finishSearch(current) ||
                !mounted ||
                !sameSession() ||
                intent != _searchIntent ||
                busy ||
                _selection.active ||
                !_searching ||
                privacy != _flagPrivacy ||
                visit != _flagVisit ||
                _filtering.value ||
                value != _search.text ||
                !identical(source, data) ||
                _query.value.term != value.trim()) {
              return;
            }
            final matches = _query.value.results(parts, current.prepared);
            if (matches.isEmpty) return;
            _searchFocus.unfocus();
            final index = matches.first;
            if (matches.length == 1 &&
                (parts[index].available || current.mapped.contains(index))) {
              unawaited(_open(current, index));
              return;
            }
            _jumpToChapter(index, slot: 0);
          },
          onQuery: (value) {
            if (identical(source, data)) _searchChapters(value, current);
          },
          onOptions: () {
            if (identical(source, data)) unawaited(_setView());
          },
          onView: (view) {
            if (mounted && identical(source, data) && !_selection.active) {
              unawaited(_setView(view));
            }
          },
          onDownload: current.canDownload && !pending
              ? () {
                  if (actionable()) unawaited(_chooseDownloads(current));
                }
              : null,
          onLocate:
              !pending &&
                  book.started &&
                  book.chapter >= 0 &&
                  book.chapter < parts.length
              ? () {
                  if (actionable()) {
                    unawaited(_locate(current, visible, book.chapter));
                  }
                }
              : null,
          onFirstUnread: pending || current.readCount >= parts.length
              ? null
              : () {
                  if (actionable()) {
                    unawaited(
                      _locate(current, visible, firstUnread, unread: true),
                    );
                  }
                },
        ),
        if (pending)
          const LoadingBar()
        else if (visible.isEmpty)
          Padding(
            padding: Space.sheet,
            child: Text(
              parts.isEmpty
                  ? context.l10n.noChapters
                  : context.l10n.noMatchesFound,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }
}

typedef _VisibleChapter = ({
  int index,
  String title,
  int slot,
  double fraction,
});

/// Only live sliver children participate in anchor capture. A single toggle
/// redraws this child and the selection controls, leaving its siblings intact.
class _ChapterSlot extends StatefulWidget {
  const _ChapterSlot({
    super.key,
    required this.mountedRows,
    required this.query,
    required this.slot,
    required this.index,
    required this.title,
    required this.builder,
  });

  final Set<_ChapterSlotState> mountedRows;
  final ChapterSearch query;
  final int slot, index;
  final String title;
  final Widget Function(VoidCallback redraw) builder;

  @override
  State<_ChapterSlot> createState() => _ChapterSlotState();
}

class _ChapterSlotState extends State<_ChapterSlot> {
  @override
  void initState() {
    super.initState();
    widget.mountedRows.add(this);
  }

  @override
  void dispose() {
    widget.mountedRows.remove(this);
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => widget.builder(_redraw);
}

/// Keep the same page subtree while its optional local cover color loads.
class _BookAccent extends StatefulWidget {
  const _BookAccent({
    required this.library,
    required this.book,
    required this.settings,
    required this.child,
  });

  final LibraryRepository library;
  final Book book;
  final ReadingPreferences settings;
  final Widget child;

  @override
  State<_BookAccent> createState() => _BookAccentState();
}

class _BookAccentState extends State<_BookAccent> {
  int _revision = 0;
  Color? _seed;
  ThemeData? _baseTheme;
  ThemeData? _accentTheme;
  (LibraryRepository, int, double, double)? _source;

  @override
  void initState() {
    super.initState();
    widget.settings.addListener(_changed);
  }

  bool _private = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _private = SecurityScope.maybeOf(context)?.hideArtwork == true;
    _load();
  }

  @override
  void didUpdateWidget(_BookAccent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.settings != oldWidget.settings) {
      oldWidget.settings.removeListener(_changed);
      widget.settings.addListener(_changed);
    }
    _load();
  }

  void _changed() {
    if (_load()) setState(() {});
  }

  bool _load() {
    final library = widget.library;
    final book = widget.book;
    final enabled =
        !_private &&
        widget.settings.coverTheme &&
        widget.settings.palette != Palette.ink &&
        book.hasCover &&
        library is CoverAccentReader;
    final source = enabled
        ? (library, book.id, book.fetchedAt, book.lastUpdated)
        : null;
    if (source == _source) return false;
    _source = source;
    _seed = null;
    _accentTheme = null;
    _baseTheme = null;
    final request = ++_revision;
    if (source != null) {
      final accents = library as CoverAccentReader;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted || request != _revision) return;
        try {
          final accent = await accents.coverAccent(book.id);
          if (accent != null && mounted && request == _revision) {
            setState(() => _seed = Color(accent));
          }
        } catch (_) {
          // A missing or unreadable cover never blocks opening the book.
        }
      });
    }
    return true;
  }

  @override
  void dispose() {
    widget.settings.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final seed = _seed;
    if (seed == null) return Theme(data: theme, child: widget.child);
    if (identical(theme, _baseTheme) && _accentTheme != null) {
      return Theme(data: _accentTheme!, child: widget.child);
    }
    final accents = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: theme.brightness,
    );
    final colors = theme.colorScheme.copyWith(
      primary: accents.primary,
      onPrimary: accents.onPrimary,
      primaryContainer: accents.primaryContainer,
      onPrimaryContainer: accents.onPrimaryContainer,
      secondary: accents.secondary,
      onSecondary: accents.onSecondary,
      secondaryContainer: accents.secondaryContainer,
      onSecondaryContainer: accents.onSecondaryContainer,
    );
    _baseTheme = theme;
    _accentTheme = theme.copyWith(colorScheme: colors);
    return Theme(data: _accentTheme!, child: widget.child);
  }
}
