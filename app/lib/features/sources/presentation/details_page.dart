import 'dart:async';

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart'
    show ActionTile, MetadataLabel, notify;
import '../../../design/motion.dart' show LoadingSpinner;
import '../../community/presentation/stories_gallery_page.dart';
import '../../translation/translation.dart'
    show catalogSession, CatalogTranslationStatus;

import 'package:omnira/design/theme.dart';
import 'package:omnira/design/chapter_body.dart';

import '../../../l10n/app_strings.dart';
import '../../downloads/domain/linked_library.dart';
import '../../downloads/domain/source_library.dart';
import '../../downloads/download_services.dart';
import '../../library/presentation/book_header.dart';
import '../../library/presentation/book_membership.dart';
import '../../library/domain/library.dart' show BookRemovalIssue;
import '../../video/presentation/source_video_action.dart';
import '../../reader/presentation/source_illustrated_action.dart';
import '../../reader/presentation/reader_lifecycle.dart'
    show readerInForeground;
import '../../reader/presentation/reader_page.dart' show CatalogChapterReader;
import '../../reader/presentation/reader_site.dart';
import '../../../settings.dart' show ReadingPreferences;
import '../../security/security_controller.dart';
import '../../library/presentation/similar_titles.dart';
import '../../library/presentation/open_library_book.dart';
import '../domain/registry.dart' show InstalledSource;
import '../domain/source.dart';
import '../domain/use_cases.dart';
import 'browse_page.dart';
import 'catalog_cover.dart';
import 'saved_media.dart';
import 'shared.dart';
import 'source_attachments.dart';
import 'source_comparison_page.dart';
import 'source_discovery.dart';
import 'source_recovery.dart';
import 'source_report_sheet.dart';
import 'source_site.dart';

class DetailsPage extends StatefulWidget {
  const DetailsPage({
    super.key,
    required this.match,
    required this.onSave,
    this.onMembership,
    this.fromSearch = false,
    this.chapterUrl,
    this.reviewHistoryChapter,
    this.initialVisit,
  });
  final BookMatch match;
  final bool fromSearch;
  final Uri? chapterUrl;

  /// Only an exact illustrated History checkpoint can take precedence over
  /// restored offline prose. Discovery results and chapter rows stay local.
  final Future<void> Function(bool Function() current)? reviewHistoryChapter;
  final CatalogVisit? initialVisit;
  final SaveSelection onSave;
  final ValueChanged<bool>? onMembership;
  @override
  State<DetailsPage> createState() => _DetailsPageState();
}

typedef _PreviewResult = ({
  CatalogLink? link,
  RemoteChapter? download,
  int session,
});

enum _LibraryEdit { favorite, remove }

typedef _Snapshot = ({
  CatalogVisit visit,
  InstalledSource installation,
  CatalogLink? link,
  BookDetails? details,
  int? selectedChapter,
  SourceIssue? failure,
  SourceIssue? libraryIssue,
});

class _DetailsPageState extends State<DetailsPage> with WidgetsBindingObserver {
  Future<CatalogVisit>? _catalog;
  Future<_Snapshot>? _snapshot;
  _Snapshot? _shown;
  Object _page = Object();
  SourceLibrary? _downloads;
  Future<CatalogVisit>? _translatedVisit;
  String? _translatedSummary;
  bool _replacedWithBookPage = false;
  final _chapterScroll = ScrollController();
  final _wideDetailsScroll = ScrollController();
  final _scrollOffset = ValueNotifier<double>(0.0);

  void _syncBarOpacity() {
    final chapterExtent =
        _chapterScroll.hasClients && _chapterScroll.positions.length == 1
        ? _chapterScroll.offset
        : 0.0;
    final detailsExtent =
        _wideDetailsScroll.hasClients &&
            _wideDetailsScroll.positions.length == 1
        ? _wideDetailsScroll.offset
        : 0.0;
    final raw = chapterExtent > detailsExtent ? chapterExtent : detailsExtent;
    final clampedOffset = raw.clamp(0.0, 260.0);
    if ((clampedOffset - _scrollOffset.value).abs() > 0.5) {
      _scrollOffset.value = clampedOffset;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _chapterScroll.addListener(_syncBarOpacity);
    _wideDetailsScroll.addListener(_syncBarOpacity);
    if (widget.initialVisit case final visit?) _catalog = Future.value(visit);
    catalogSession.addListener(_permissionChanged);
  }

  @override
  void dispose() {
    _handoffActiveStream();
    WidgetsBinding.instance.removeObserver(this);
    catalogSession.removeListener(_permissionChanged);
    _preferences?.removeListener(_privacyChanged);
    _chapterFilter.dispose();
    _chapterScroll.removeListener(_syncBarOpacity);
    _chapterScroll.dispose();
    _wideDetailsScroll.removeListener(_syncBarOpacity);
    _wideDetailsScroll.dispose();
    _scrollOffset.dispose();
    super.dispose();
  }

  void _handoffActiveStream({CatalogLink? linkOverride}) {
    final downloads = _downloads;
    final snap = _shown;
    final key = _chaptersKey;
    final link = linkOverride ?? snap?.link;
    final details = snap?.details;
    if (downloads == null ||
        !_loadingMoreChapters ||
        key == null ||
        link == null ||
        details == null) {
      return;
    }
    downloads.continueStreamingToLibrary(
      visit: snap!.visit,
      chaptersKey: key,
      initialDetails: details,
      nextPage: _nextChapterPage,
      bookId: link.book.id,
    );
  }

  int? _currentVisibleChapterIndex() {
    final chapters = _shown?.details?.chapters;
    if (chapters == null ||
        chapters.isEmpty ||
        !_chapterScroll.hasClients ||
        _chapterScroll.offset <= 0) {
      return null;
    }
    const estimatedRowHeight = 56.0;
    final approx = (_chapterScroll.offset / estimatedRowHeight).floor();
    if (approx <= 0) return null;
    final clamped = approx.clamp(0, chapters.length - 1);
    return _reverseChapters ? (chapters.length - 1 - clamped) : clamped;
  }

  bool _replaceWithBookPage(CatalogLink link) {
    if (_replacedWithBookPage || !mounted || widget.chapterUrl != null) {
      return false;
    }
    final scope = context.getInheritedWidgetOfExactType<DownloadScope>();
    final settings = ReadingScope.maybeOf(context);
    if (scope?.onOpenBook == null || settings == null) return false;
    final initialChapter = _currentVisibleChapterIndex();
    _replacedWithBookPage = true;
    _handoffActiveStream(linkOverride: link);
    _streamGeneration++;
    _loadingMoreChapters = false;
    widget.onMembership?.call(true);
    unawaited(
      openLibraryBook(
        context,
        book: link.book,
        library: scope!.downloads.library,
        settings: settings,
        initialChapter: initialChapter,
        replace: true,
      ),
    );
    return true;
  }

  void _permissionChanged() {
    if (mounted) {
      setState(() {
        _translatedVisit = null;
        _translatedSummary = null;
      });
    }
  }

  Future<void> _translate(
    Future<CatalogVisit> request,
    BookDetails detail,
  ) async {
    final session = catalogSession.value;
    if (session == null ||
        widget.match.source.adult ||
        identical(request, _translatedVisit)) {
      return;
    }
    final registry = DownloadScope.of(context).registry;
    final source = widget.match.source;
    bool current() {
      if (!mounted ||
          !identical(request, _catalog) ||
          !identical(session, catalogSession.value)) {
        return false;
      }
      final installed = registry.find(source.id);
      return installed != null &&
          installed.enabled &&
          identical(installed.source, source);
    }

    if (!current()) return;
    _translatedVisit = request;
    _translatedSummary = null;
    try {
      await session.loadTitles([detail.book.title], current);
      if (!current()) return;
      if (session.titles) setState(() {});
      final text = await session.loadDescription(detail.summary, current);
      if (current() && text != null) setState(() => _translatedSummary = text);
    } catch (_) {
      if (mounted &&
          identical(request, _catalog) &&
          ModalRoute.of(context)?.isCurrent == true) {
        notify(context, context.l10n.catalogTextFailed);
      }
    }
  }

  final _selected = <Uri>{};
  // Only this visit can restore an unsaved chapter. Never write an orphan
  // progress row or carry a location across a privacy or source change.
  var _positions = <Uri, double>{};
  (SecurityController?, int?, bool?)? _positionSession;
  ReadingPreferences? _preferences;
  bool? _private;
  int _readerSession = 0;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Only revoke pending turns when the app is actually detaching; losing
    // window focus or switching apps must never cancel in-flight reads.
    if (state == AppLifecycleState.detached) _readerSession++;
  }

  void _retirePositions() {
    _readerSession++;
    _positions.clear();
    _positions = {};
  }

  // Two changes before the next frame can leave the inherited value unchanged.
  void _privacyChanged() {
    if (_private == _preferences?.incognito) return;
    _private = _preferences?.incognito;
    _retirePositions();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final downloads = DownloadScope.of(context);
    if (_downloads != null && !identical(downloads, _downloads)) _reset();
    _downloads = downloads;
    final security = SecurityScope.maybeOf(context);
    final session = (
      security,
      security?.coverSession,
      security?.session.adultLocked,
    );
    final preferences = ReadingScope.maybeOf(context);
    if (!identical(preferences, _preferences) || session != _positionSession) {
      _preferences?.removeListener(_privacyChanged);
      _preferences = preferences;
      _private = preferences?.incognito;
      preferences?.addListener(_privacyChanged);
      _retirePositions();
      _positionSession = session;
    }
  }

  bool _selecting = false;
  bool _busy = false;
  bool _savedWhileStreaming = false;
  int _catalogToken = 0;
  int _streamGeneration = 0;
  bool _loadingMoreChapters = false;
  SourceIssue? _chaptersFailure;
  String? _chaptersFailureDetails;
  String? _failureDetails;
  String? _chaptersKey;
  int _nextChapterPage = 1;
  bool _reverseChapters = false;
  bool _filteringChapters = false;
  final _chapterFilter = TextEditingController();

  Future<CatalogVisit> _fetch() =>
      DownloadScope.of(context).visitCatalog(widget.match);

  Future<_Snapshot> _load() async {
    final request = _catalog ??= _fetch();
    final registry = DownloadScope.of(context).registry;
    final page = _page;
    final selected = widget.chapterUrl;
    // The visit shares one title request. A new chapter on that title can
    // reuse the result, but only the latest page may publish its selection.
    final selection = catalogSelection(
      context,
      widget.match.source,
      owns: () => identical(request, _catalog),
    );
    void requireCurrent() {
      if (!identical(page, _page) || !selection.whilePresented()) {
        throw const SourceFailure(SourceIssue.cancelled);
      }
    }

    final visit = await request;
    requireCurrent();
    final installation = registry.find(widget.match.source.id);
    if (installation == null || !installation.enabled) {
      throw const SourceFailure(SourceIssue.disabled);
    }
    if (!identical(installation.source, widget.match.source) ||
        !identical(visit.source, widget.match.source)) {
      throw const SourceFailure(SourceIssue.changed);
    }
    final previous = identical(_shown?.installation, installation)
        ? _shown
        : null;
    BookDetails? cached;
    if (visit.supportsProgressive && !visit.hasLoadedDetails) {
      cached = visit.cachedDetails;
      if (cached == null && _private != true) {
        cached = await visit.loadPersistedDetails();
        requireCurrent();
      }
    }
    if (cached != null) {
      visit.cacheDetails(cached);
    }
    final progressive = visit.supportsProgressive && !visit.hasLoadedDetails;
    BookDetails? details;
    String? chaptersKey;
    SourceIssue? failure;
    _failureDetails = null;
    try {
      if (progressive) {
        final info = await visit.loadBookInfo(selection: selection);
        details = info.details;
        chaptersKey = info.chaptersKey;
      } else {
        details = await visit.loadDetails(selection: selection);
      }
    } catch (error) {
      // A transient failure can leave the last reviewed rows on screen, but
      // those rows cannot approve a save, download or new remote read.
      failure = SourceFailure.reason(error);
      _failureDetails = SourceRecovery.safeDetails(
        error,
        source: visit.source,
      );
      details = switch (failure) {
        SourceIssue.network ||
        SourceIssue.timeout ||
        SourceIssue.busy ||
        SourceIssue.contentUnavailable ||
        SourceIssue.catalogLimit ||
        SourceIssue.unavailable => previous?.details,
        _ => null,
      };
    }
    requireCurrent();
    if (details != null && details.book.url != widget.match.book.url) {
      throw const SourceFailure(SourceIssue.changed);
    }
    CatalogLink? link;
    SourceIssue? libraryIssue;
    try {
      link = await visit.lookup();
    } catch (error) {
      // Never turn a failed membership lookup into an invitation to add.
      if (error is SourceFailure &&
          error.issue != SourceIssue.catalogLibrary &&
          error.issue != SourceIssue.unavailable &&
          error.issue != SourceIssue.busy &&
          error.issue != SourceIssue.timeout) {
        rethrow;
      }
      libraryIssue = SourceIssue.catalogLibrary;
      if (previous?.details?.book == details?.book) link = previous?.link;
    }
    requireCurrent();
    if (!identical(registry.find(visit.source.id), installation)) {
      throw const SourceFailure(SourceIssue.changed);
    }
    if (previous != null &&
        (previous.details?.book != details?.book ||
            previous.link?.book.id != link?.book.id ||
            previous.link?.book.title != link?.book.title ||
            previous.link?.revision != link?.revision)) {
      _selected.clear();
      _selecting = false;
      _retirePositions();
    }
    // For media-only titles the saved-media review owns membership.
    if (libraryIssue == null &&
        (link != null || details?.chapters.isNotEmpty == true)) {
      widget.onMembership?.call(link != null);
    }
    if (failure == null && details != null) {
      unawaited(_translate(request, details));
    }
    final chapter = selected == null
        ? null
        : details?.chapters.indexed
              .where((entry) => entry.$2.url == selected)
              .singleOrNull
              ?.$1;
    final snap = _shown = (
      visit: visit,
      installation: installation,
      details: details,
      selectedChapter: chapter,
      failure: failure,
      libraryIssue: libraryIssue,
      link: link,
    );
    if (progressive && failure == null && details != null && chaptersKey != null) {
      _chaptersKey = chaptersKey;
      _nextChapterPage = 1;
      _chaptersFailure = null;
      _loadingMoreChapters = true;
      unawaited(_streamChapters(snap, chaptersKey, pageToken: page));
    }
    return snap;
  }

  Future<void> _streamChapters(
    _Snapshot base,
    String chaptersKey, {
    required Object pageToken,
  }) async {
    final generation = ++_streamGeneration;
    final registry = DownloadScope.of(context).registry;
    final selection = catalogSelection(
      context,
      widget.match.source,
      owns: () =>
          mounted &&
          generation == _streamGeneration &&
          identical(pageToken, _page),
    );
    final backgroundSelection = (
      current: selection.whilePresented,
      whilePresented: selection.whilePresented,
    );
    bool active() =>
        mounted &&
        generation == _streamGeneration &&
        identical(pageToken, _page) &&
        selection.whilePresented() &&
        identical(registry.find(base.visit.source.id), base.installation);

    final existing = _shown?.details?.chapters ?? base.details?.chapters ?? const <RemoteChapter>[];
    final chapters = List<RemoteChapter>.of(existing);
    final seen = <Uri>{for (final c in chapters) c.url};
    var stalePages = 0;

    if (mounted && generation == _streamGeneration) {
      setState(() {
        _loadingMoreChapters = true;
        _chaptersFailure = null;
        _chaptersFailureDetails = null;
      });
    }

    final downloads = DownloadScope.of(context);
    final slowMode = await downloads.isSlowMode(base.visit.source.id);
    if (!active()) return;

    const pipelineWidth = 2;
    var sequentialOnly = slowMode;
    var rateLimitRetries = 0;
    var batchesSinceLibrarySync = 0;
    var lastLibrarySyncedCount =
        (_shown?.link ?? base.link)?.book.count ?? 0;
    while (active()) {
      final startPage = _nextChapterPage;
      // Keep pages 1-2 sequential so short books never over-fetch, and stay
      // strictly sequential when per-source Slow mode is enabled; otherwise
      // pipeline at most 2 pages concurrently with gentle pacing.
      if (!slowMode && startPage >= 4) {
        await Future<void>.delayed(const Duration(milliseconds: 180));
        if (!active()) return;
      }
      final batchSize = (!sequentialOnly && startPage >= 3) ? pipelineWidth : 1;
      final pageNumbers = [for (var i = 0; i < batchSize; i++) startPage + i];
      final results = await Future.wait<({ChapterBatch? batch, Object? error})>(
        [
          for (final pageNumber in pageNumbers)
            base.visit
                .loadChapterPage(
                  chaptersKey,
                  pageNumber,
                  selection: backgroundSelection,
                )
                .then<({ChapterBatch? batch, Object? error})>(
                  (b) => (batch: b, error: null),
                  onError: (Object err) => (batch: null, error: err),
                ),
        ],
      );
      if (!active()) return;

      var done = false;
      Object? batchError;
      var addedAny = false;
      for (var i = 0; i < pageNumbers.length; i++) {
        final pageNumber = pageNumbers[i];
        final outcome = results[i];
        if (outcome.error != null) {
          batchError = outcome.error;
          break;
        }
        final batch = outcome.batch!;
        final before = chapters.length;
        for (final item in batch.chapters) {
          if (seen.add(item.url)) {
            chapters.add(item);
            addedAny = true;
          }
        }
        _nextChapterPage = pageNumber + 1;
        rateLimitRetries = 0;
        if (pageNumber > 1 && chapters.length == before) {
          stalePages++;
        } else {
          stalePages = 0;
        }
        if (!batch.hasNext || stalePages >= 3) {
          done = true;
          break;
        }
      }

      if (addedAny || done || batchError == null) {
        final currentShown = _shown ?? base;
        final currentDetails = currentShown.details ?? base.details!;
        final updatedDetails = (
          book: currentDetails.book,
          summary: currentDetails.summary,
          genres: currentDetails.genres,
          publicationStatus: currentDetails.publicationStatus,
          chapters: List<RemoteChapter>.unmodifiable(chapters),
        );
        final selected = widget.chapterUrl;
        final selectedIndex = selected == null
            ? null
            : updatedDetails.chapters.indexed
                  .where((entry) => entry.$2.url == selected)
                  .singleOrNull
                  ?.$1;
        final nextSnap = (
          visit: currentShown.visit,
          installation: currentShown.installation,
          details: updatedDetails,
          selectedChapter: selectedIndex,
          failure: currentShown.failure,
          libraryIssue: currentShown.libraryIssue,
          link: currentShown.link,
        );
        base.visit.cacheDetails(updatedDetails, persist: done);
        if (done && _private != true) {
          unawaited(base.visit.persistDetails(updatedDetails));
        }
        if (currentShown.libraryIssue == null &&
            (currentShown.link != null || chapters.isNotEmpty)) {
          widget.onMembership?.call(currentShown.link != null);
        }
        setState(() {
          _shown = nextSnap;
          _snapshot = SynchronousFuture(nextSnap);
          if (done) _loadingMoreChapters = false;
        });
        final liveLink = nextSnap.link;
        if (liveLink != null && (addedAny || done || _savedWhileStreaming)) {
          batchesSinceLibrarySync++;
          final shouldFlush =
              done ||
              _savedWhileStreaming ||
              batchesSinceLibrarySync >= 2 ||
              chapters.length - lastLibrarySyncedCount >= 100;
          if (shouldFlush) {
            _savedWhileStreaming = false;
            batchesSinceLibrarySync = 0;
            lastLibrarySyncedCount = chapters.length;
            unawaited(
              _syncSavedChapters(
                nextSnap,
                updatedDetails,
                active,
                streaming: !done,
              ),
            );
          }
        }
      }

      if (done) return;
      if (batchError != null) {
        final issue = SourceFailure.reason(batchError);
        if (issue == SourceIssue.rateLimited && rateLimitRetries < 3) {
          sequentialOnly = true;
          final wait = Duration(seconds: 2 << rateLimitRetries);
          rateLimitRetries++;
          await Future<void>.delayed(wait);
          if (!active()) return;
          continue;
        }
        setState(() {
          _loadingMoreChapters = false;
          _chaptersFailure = issue;
          _chaptersFailureDetails = SourceRecovery.safeDetails(
            batchError,
            source: base.visit.source,
          );
        });
        return;
      }
    }
    if (mounted && generation == _streamGeneration) {
      setState(() => _loadingMoreChapters = false);
    }
  }

  Future<void> _syncSavedChapters(
    _Snapshot base,
    BookDetails fullDetails,
    bool Function() active, {
    bool streaming = false,
  }) async {
    final link = _shown?.link ?? base.link;
    if (link == null) return;
    try {
      final downloads = DownloadScope.of(context);
      final refreshed = await downloads.syncStreamedChapters(
        link.book.id,
        base.visit.source.id,
        fullDetails,
        streaming: streaming,
      );
      if (!active() || refreshed == null) return;
      final latest = _shown ?? base;
      final merged = (
        visit: latest.visit,
        installation: latest.installation,
        link: refreshed,
        details: latest.details,
        selectedChapter: latest.selectedChapter,
        failure: latest.failure,
        libraryIssue: latest.libraryIssue,
      );
      setState(() {
        _shown = merged;
        _snapshot = SynchronousFuture(merged);
      });
    } catch (_) {
      // Silent best-effort sync; user can still refresh manually.
    }
  }

  void _resumeChapters() {
    final snap = _shown;
    final key = _chaptersKey;
    if (!mounted || snap == null || key == null || _loadingMoreChapters) return;
    unawaited(_streamChapters(snap, key, pageToken: _page));
  }

  @override
  void didUpdateWidget(DetailsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.match == oldWidget.match &&
        identical(widget.initialVisit, oldWidget.initialVisit)) {
      if (widget.chapterUrl != oldWidget.chapterUrl ||
          widget.reviewHistoryChapter != oldWidget.reviewHistoryChapter) {
        _page = Object();
        _selected.clear();
        _selecting = _busy = false;
        _snapshot = null;
      }
      return;
    }
    _reset();
    if (widget.initialVisit case final visit?) _catalog = Future.value(visit);
  }

  void _reset() {
    _page = Object();
    _catalogToken++;
    _streamGeneration++;
    _loadingMoreChapters = false;
    _savedWhileStreaming = false;
    _chaptersFailure = null;
    _chaptersFailureDetails = null;
    _failureDetails = null;
    _chaptersKey = null;
    _nextChapterPage = 1;
    _reverseChapters = false;
    _filteringChapters = false;
    _chapterFilter.clear();
    _shown = null;
    _selected.clear();
    _retirePositions();
    _translatedSummary = null;
    _translatedVisit = null;
    _selecting = _busy = false;
    _catalog = null;
    _snapshot = null;
  }

  void _reload({bool catalog = false}) {
    if (!mounted ||
        _busy ||
        _snapshot == null ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    setState(() {
      _catalogToken++;
      if (catalog) {
        _shown?.visit.invalidateCache();
        _streamGeneration++;
        _loadingMoreChapters = false;
        _savedWhileStreaming = false;
        _chaptersFailure = null;
        _chaptersFailureDetails = null;
        _failureDetails = null;
        _chaptersKey = null;
        _nextChapterPage = 1;
        _catalog = null;
        _translatedSummary = null;
        _translatedVisit = null;
      }
      _snapshot = null;
    });
  }

  void _toggle(Uri uri) => setState(() {
    if (!_selected.remove(uri)) _selected.add(uri);
  });

  Future<void> _browse(WidgetBuilder builder) => _navigate(
    (_) =>
        Navigator.of(context).push<void>(MaterialPageRoute(builder: builder)),
  );

  // A nested search or comparison may have saved this book. Only recheck the
  // local identity on return, keeping the reviewed remote chapter list.
  Future<void> _navigate(
    Future<void> Function(bool Function() current) open,
  ) async {
    if (!mounted || _busy || _snapshot == null) return;
    final page = _page;
    final token = _catalogToken;
    final session = _readerSession;
    bool sameVisit() =>
        mounted && identical(page, _page) && token == _catalogToken;
    final current = catalogSelection(
      context,
      widget.match.source,
      owns: () => sameVisit() && session == _readerSession,
    ).current;
    if (!current()) return;
    setState(() => _busy = true);
    try {
      await open(current);
    } finally {
      if (sameVisit()) {
        setState(() => _busy = false);
        _reload();
      }
    }
  }

  Future<void> _act(
    _Snapshot view, {
    int? chapter,
    Future<void> Function(bool Function() current)? reviewCheckpoint,
    _LibraryEdit? edit,
    bool resume = false,
    List<RemoteChapter>? save,
  }) async {
    if (!mounted ||
        _busy ||
        _snapshot == null ||
        !identical(view.visit, _shown?.visit) ||
        view.libraryIssue != null ||
        view.failure != null && (chapter != null || save != null)) {
      return;
    }
    final page = _page;
    final token = _catalogToken;
    final visit = view.visit;
    var session = _readerSession;
    bool sameVisit() =>
        mounted && identical(page, _page) && token == _catalogToken;
    final active = catalogSelection(context, visit.source).current;
    bool currentRoute() =>
        sameVisit() &&
        session == _readerSession &&
        (chapter == null || readerInForeground) &&
        active();
    if (!currentRoute()) return;
    ({CatalogLink? link, SourceIssue? issue})? membershipUpdate;
    void showMembership(CatalogLink? link, {SourceIssue? issue}) {
      // Merge only membership changes onto the latest streamed snapshot so
      // background chapter streaming never conflicts with library actions.
      membershipUpdate = (link: link, issue: issue);
      final latestLink = _shown?.link ?? view.link;
      if (issue == null && (link == null) != (latestLink == null)) {
        widget.onMembership?.call(link != null);
      }
    }

    setState(() => _busy = true);
    try {
      if (reviewCheckpoint != null) {
        if (chapter == null || chapter != view.selectedChapter) return;
        await reviewCheckpoint(currentRoute);
        if (!currentRoute()) return;
      }
      final currentDetails = _shown?.details ?? view.details;
      var current = await visit.confirm(
        _shown?.link ?? view.link,
        chapterUrl: chapter == null
            ? null
            : currentDetails!.chapters[chapter].url,
      );
      if (!mounted || !currentRoute()) return;
      final expectedLink = _shown?.link ?? view.link;
      if (current?.book.title != expectedLink?.book.title) {
        throw const SourceFailure(SourceIssue.changed);
      }
      if (edit != null) {
        if (current == null) throw const SourceFailure(SourceIssue.changed);
        final library = DownloadScope.of(context).library;
        final shown = expectedLink!.book;
        if (edit == _LibraryEdit.remove) {
          await removeReviewedBook(
            context,
            book: shown,
            library: library,
            active: active,
            current: currentRoute,
            recheck: () async {
              final latest = await visit.confirm(expectedLink);
              if (latest?.read != expectedLink.read) {
                throw BookRemovalIssue.changed;
              }
              return latest?.book;
            },
            onRemoved: () {
              if (sameVisit() && active()) {
                _positions.clear();
                showMembership(null);
              }
            },
          );
        } else {
          if (current.book.favorite != shown.favorite) {
            throw const SourceFailure(SourceIssue.changed);
          }
          await library.favorite(shown.id, !shown.favorite);
          if (!sameVisit() || !active()) return;
          final saved = await visit.confirm(expectedLink);
          if (!sameVisit() || !active()) return;
          if (saved == null ||
              saved.book.title != shown.title ||
              saved.book.favorite == shown.favorite) {
            throw const SourceFailure(SourceIssue.changed);
          }
          showMembership(saved);
        }
        return;
      }
      if (chapter != null &&
          (current?.ordinal == null || reviewCheckpoint != null)) {
        final details = _shown?.details ?? view.details!;
        final link = current;
        final selected = await Navigator.of(context).push<_PreviewResult>(
          MaterialPageRoute(
            builder: (_) => _LiveChapter(
              visit: visit,
              link: link,
              book: details.book,
              start: chapter,
              illustratedCheckpoint: reviewCheckpoint == null
                  ? null
                  : details.chapters[chapter].url,
              chapters: details.chapters,
              positions: () => sameVisit() ? _positions : null,
              readerSession: () => _readerSession,
            ),
          ),
        );
        if (selected == null) return;
        // A new tap in the reader after resume owns a new session. Keep
        // that same approval through the dialog and final membership check.
        session = selected.session;
        if (!mounted || !currentRoute()) return;
        current = selected.link;
        if (selected.download case final requested?) save = [requested];
      }
      if (save == null) {
        if (current == null) return;
        final settings = ReadingScope.maybeOf(context);
        if (settings == null) {
          throw const SourceFailure(SourceIssue.catalogLibrary);
        }
        _handoffActiveStream();
        await openLibraryBook(
          context,
          book: current.book,
          library: DownloadScope.of(context).library,
          settings: settings,
          chapter: resume
              ? (current.book.finished ? 0 : current.book.chapter)
              : current.ordinal,
          stillCurrent: currentRoute,
        );
        return;
      }
      if (current == null &&
          !widget.fromSearch &&
          ReadingScope.maybeOf(context)?.onlyUpdateOnFinding == true) {
        notify(context, context.l10n.readerOnlyUpdateHint);
        return;
      }
      if (current == null && save.isNotEmpty) {
        await visit.confirm(expectedLink);
        if (!mounted || !currentRoute()) return;
      }
      await widget.onSave(
        visit.source,
        _shown?.details ?? view.details!,
        save,
        existing: current == null
            ? null
            : (bookId: current.book.id, revision: current.revision),
      );
      if (!mounted || !sameVisit() || !active()) return;
      _selected.clear();
      _selecting = false;
      final saved = await visit.lookup();
      if (!mounted || !sameVisit() || !active()) return;
      if (save.isEmpty && saved == null) {
        throw const SourceFailure(SourceIssue.catalogLibrary);
      }
      if (_loadingMoreChapters && saved != null) {
        _savedWhileStreaming = true;
      }
      showMembership(saved);
      notify(
        context,
        save.isEmpty ? context.l10n.addedToLibrary : context.l10n.catalogSaved,
      );
      if (saved != null && _replaceWithBookPage(saved)) {
        return;
      }
    } catch (error) {
      if (mounted && sameVisit() && active()) {
        if (error is SourceFailure &&
            error.issue == SourceIssue.catalogLibrary) {
          // A write may already have succeeded. Retry only its local lookup
          // instead of immediately repeating it or exposing the action again.
          showMembership(_shown?.link ?? view.link, issue: error.issue);
          return;
        }
        final s = context.l10n;
        notify(context, switch (error) {
          BookRemovalIssue issue => bookRemovalMessage(s, issue),
          _ when edit != null && error is! SourceFailure => s.shelfUpdateFailed,
          _ => sourceMessage(s, error),
        });
      }
    } finally {
      if (sameVisit()) {
        final update = membershipUpdate;
        setState(() {
          _busy = false;
          if (update != null) {
            final latest = _shown ?? view;
            final merged = (
              visit: latest.visit,
              installation: latest.installation,
              link: update.link,
              details: latest.details,
              selectedChapter: latest.selectedChapter,
              failure: latest.failure,
              libraryIssue: update.issue,
            );
            _shown = merged;
            _snapshot = SynchronousFuture(merged);
          } else {
            _snapshot = null;
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final registry = DownloadScope.of(context).registry;
    // The adult gate already observes the registry. A public title must also
    // retire its controls when the approved installation is replaced.
    if (widget.match.source.adult) {
      return sourceAccess(registry, true, _content);
    }
    return StreamBuilder<void>(
      stream: registry.changes,
      builder: (context, _) => _content(context),
    );
  }

  Future<void> _searchTitle(String title) => _navigate(
    (current) => showSourceSearch(
      context,
      registry: DownloadScope.of(context).registry,
      onSave: widget.onSave,
      initialQuery: title,
      stillCurrent: current,
    ),
  );

  Widget _saveMedia(_Snapshot view, {required bool loading}) =>
      SavedMediaAction(
        // A nested search can change the media shelf without changing the
        // catalog visit. Retire its receipt with the local membership lookup.
        key: ObjectKey(_snapshot),
        match: (
          source: view.visit.source,
          book: view.details?.book ?? widget.match.book,
        ),
        visit: view.visit,
        fromSearch: widget.fromSearch,
        busy: _busy || loading,
        onSearch: () =>
            _searchTitle(view.details?.book.title ?? widget.match.book.title),
        onMembership: widget.onMembership,
      );

  Widget _content(BuildContext context) => FutureBuilder<_Snapshot>(
    key: ObjectKey(_page),
    // Subscribe in the same frame as the first lookup. A disabled source
    // can reject before the next frame after a tap or a nested route.
    future: _snapshot ??= _load(),
    builder: (context, snapshot) {
      final ready = snapshot.connectionState == ConnectionState.done;
      // FutureBuilder retains the previous result while a replacement is
      // pending. Keep the same list mounted, including its scroll offset.
      final view = snapshot.data;
      final link = view?.link;
      if (link != null &&
          view != null &&
          view.libraryIssue == null &&
          !_replacedWithBookPage &&
          widget.chapterUrl == null &&
          context.getInheritedWidgetOfExactType<DownloadScope>()?.onOpenBook !=
              null &&
          ReadingScope.maybeOf(context) != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _replaceWithBookPage(link);
        });
      }
      final registry = DownloadScope.of(context).registry;
      final installed = registry.find(widget.match.source.id);
      if (view != null && !identical(installed, view.installation)) {
        final issue = installed?.enabled == true
            ? SourceIssue.changed
            : SourceIssue.disabled;
        return Scaffold(
          appBar: AppBar(),
          body: SourceBody(child: SourceMessage(issue.label(context.l10n))),
        );
      }
      final rawTitle = view?.details?.book.title ?? widget.match.book.title;
      final displayTitle = widget.match.source.adult
          ? rawTitle
          : catalogSession.value?.title(rawTitle) ?? rawTitle;
      final theme = Theme.of(context);
      return LayoutBuilder(
        builder: (context, constraints) {
          final textScale = MediaQuery.textScalerOf(context).scale(16);
          final wide =
              constraints.maxWidth >= 920 &&
              constraints.maxHeight >= 520 &&
              textScale <= 26;
          final maxWidth = wide ? Space.maxWidth : 720.0;
          final inset = constraints.maxWidth > maxWidth
              ? (constraints.maxWidth - maxWidth) / 2
              : 0.0;
          final topInset = MediaQuery.paddingOf(context).top + kToolbarHeight;
          final showMobileStartFab =
              !wide &&
              view != null &&
              view.details != null &&
              view.details!.chapters.isNotEmpty &&
              !_selecting &&
              !_busy &&
              ready &&
              view.failure == null &&
              view.libraryIssue == null;
          return Scaffold(
            extendBodyBehindAppBar: true,
            floatingActionButton: showMobileStartFab
                ? FloatingActionButton.extended(
                    onPressed: () => _act(
                      view,
                      chapter: view.selectedChapter ?? 0,
                    ),
                    icon: const Icon(Icons.auto_stories_rounded),
                    label: Text(context.l10n.bookStart),
                  )
                : null,
            appBar: DetailAppBar(
              scrollOffset: _scrollOffset,
              transparent: true,
              showTitleWhenTransparent: wide,
              leadingWidth: kToolbarHeight + inset,
              leading: const BackButton(),
              trailingInset: inset,
              title: MetadataLabel(
                displayTitle,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              actions: [
                if (link != null && view != null)
                  BookFavoriteButton(
                    book: link.book,
                    onPressed:
                        !ready || view.libraryIssue != null || _busy || _selecting
                        ? null
                        : () => _act(view, edit: _LibraryEdit.favorite),
                  ),
                if (!_selecting &&
                    !_busy &&
                    SourceSiteButton.hasPublicLocation(widget.match.book.url))
                  SourceSiteButton(
                    registry: registry,
                    source: widget.match.source,
                    page: widget.match.book.url,
                    retry: () => _reload(catalog: true),
                  ),
                if (!_selecting)
                  IconButton(
                    tooltip: context.l10n.sourceReportTitle,
                    icon: const Icon(Icons.outlined_flag_rounded),
                    onPressed: _busy ? null : _report,
                  ),
              ],
            ),
            // The pending operation stays guarded while a confirmation is open.
            // Do not keep animating its progress underneath the modal route.
            body: TickerMode(
              enabled: ModalRoute.isCurrentOf(context) == true,
              child: Builder(
                builder: (context) {
                  final backdropBook = view?.details?.book ?? widget.match.book;
                  final settings = ReadingScope.maybeOf(context);
                  final showHeroBackdrop =
                      settings?.hideNovelBackdrop != true &&
                      settings?.reduceMotion != true &&
                      !MediaQuery.disableAnimationsOf(context) &&
                      !MediaQuery.highContrastOf(context) &&
                      SecurityScope.maybeOf(context)?.hideArtwork != true &&
                      DownloadScope.of(
                            context,
                          ).covers?.imageFor(
                            widget.match.source,
                            backdropBook.url,
                          ) !=
                          null;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      if (showHeroBackdrop)
                        DetailBackdropLayer(
                          scrollOffset: _scrollOffset,
                          height: topInset + (wide ? 160.0 : 216.0),
                          cover: SizedBox(
                            width: 200,
                            height: 300,
                            child: CatalogCover(
                              source: widget.match.source,
                              book: backdropBook.url,
                            ),
                          ),
                        ),
                      SafeArea(
                        top: false,
                        child: Padding(
                          padding: EdgeInsets.only(top: topInset),
                          child: Center(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(maxWidth: maxWidth),
                              child: view == null
                                  ? ready
                                        ? _initialShell(
                                            context,
                                            wide: wide,
                                            error: SourceFailure.reason(
                                              snapshot.error,
                                            ),
                                            details: SourceRecovery.safeDetails(
                                              snapshot.error,
                                              source: widget.match.source,
                                            ),
                                          )
                                        : _initialShell(context, wide: wide)
                                  : _result(
                                      context,
                                      view,
                                      loading: !ready,
                                      wide: wide,
                                    ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          );
        },
      );
    },
  );

  void _report() {
    final registry = DownloadScope.of(context).registry;
    final installed = registry.find(widget.match.source.id);
    if (installed == null ||
        !identical(installed.source, widget.match.source)) {
      notify(context, context.l10n.sourceReportFailed);
      return;
    }
    showSourceReportSheet(context, installed, registry: registry);
  }

  Widget _wideCardLayout(
    BuildContext context,
    Widget details,
    Widget chapters, {
    Widget? primaryAction,
  }) => Padding(
    padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.lg, Space.lg),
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
                if (primaryAction != null)
                  Padding(
                    padding: const EdgeInsets.all(Space.lg),
                    child: primaryAction,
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

  Widget _initialShell(
    BuildContext context, {
    required bool wide,
    SourceIssue? error,
    String? details,
  }) {
    final book = widget.match.book;
    final header = BookHeader(
      title: book.title,
      author: book.author,
      source: widget.match.source.name,
      chapters: 0,
      read: 0,
      showBackdrop: false,
      cover: (width) => SizedBox(
        width: width,
        height: width * 1.5,
        child: CatalogCover(
          source: widget.match.source,
          book: book.url,
          allowTapRetry: true,
        ),
      ),
    );
    if (wide) {
      return _wideCardLayout(
        context,
        header,
        error != null
            ? Center(child: _recovery(error, catalog: true, details: details))
            : const Center(child: LoadingSpinner.page()),
      );
    }
    return ListView(
      key: PageStorageKey(_page),
      padding: const EdgeInsets.symmetric(
        horizontal: Space.lg,
        vertical: Space.sm,
      ),
      children: [
        header,
        const SizedBox(height: Space.md),
        if (error != null)
          _recovery(error, catalog: true, details: details)
        else
          const LinearProgressIndicator(),
      ],
    );
  }

  Widget _recovery(
    SourceIssue issue, {
    required bool catalog,
    String? details,
  }) => SourceRecovery(
    issue: issue,
    source: widget.match.source,
    registry: DownloadScope.of(context).registry,
    details: details ?? (catalog ? _failureDetails : null),
    retry: _busy ? null : () => _reload(catalog: catalog),
  );

  Widget _result(
    BuildContext context,
    _Snapshot view, {
    required bool loading,
    required bool wide,
  }) {
    if (view.details == null) {
      return ListView(
        key: PageStorageKey(_page),
        padding: Space.sheet,
        children: [
          if (loading) const LinearProgressIndicator(),
          Text(
            widget.match.book.title,
            style: Theme.of(context).textTheme.titleLarge,
            textDirection: context.labelDirection(widget.match.book.title),
          ),
          SourceVideoAction.forSource(
            key: ObjectKey(_page),
            match: widget.match,
            inline: true,
          ),
          if (widget.chapterUrl == null)
            SourceIllustratedAction.forSource(match: widget.match),
          SourceAttachmentAction.forSource(match: widget.match),
          if (view.link == null && view.libraryIssue == null)
            _saveMedia(view, loading: loading),
          SourceDiscoveryEntry(
            source: widget.match.source,
            book: widget.match.book,
            open: _browse,
            onSave: widget.onSave,
          ),
          if (view.failure case final issue? when !loading)
            _recovery(issue, catalog: true),
          if (view.libraryIssue case final issue? when !loading)
            _recovery(issue, catalog: false),
          if (view.link != null && view.libraryIssue == null)
            OverflowBar(
              alignment: MainAxisAlignment.center,
              overflowAlignment: OverflowBarAlignment.center,
              children: [
                FilledButton.icon(
                  icon: const Icon(Icons.library_books_rounded),
                  label: Text(context.l10n.catalogOpenLibrary),
                  onPressed: loading || _busy ? null : () => _act(view),
                ),
                RemoveFromLibraryButton(
                  onPressed: loading || _busy
                      ? null
                      : () => _act(view, edit: _LibraryEdit.remove),
                ),
              ],
            ),
        ],
      );
    }
    return _body(view, loading: loading, wide: wide);
  }

  Widget _body(_Snapshot view, {required bool loading, required bool wide}) {
    final detail = view.details!;
    final link = view.link;
    final busy = loading || _busy;
    final localBlocked = busy || view.libraryIssue != null;
    final chapterBlocked = localBlocked || view.failure != null;
    final s = context.l10n;
    final preferences = ReadingScope.maybeOf(context);
    final requireSearch =
        link == null &&
        !widget.fromSearch &&
        preferences?.onlyUpdateOnFinding == true;
    final book = detail.book;
    final match = (source: view.visit.source, book: book);
    final theme = Theme.of(context);
    final chapters = detail.chapters;
    final filterQuery = _filteringChapters
        ? _chapterFilter.text.trim().toLowerCase()
        : '';
    final ordered = <(int, RemoteChapter)>[
      for (var i = 0; i < chapters.length; i++)
        if (filterQuery.isEmpty ||
            chapters[i].title.toLowerCase().contains(filterQuery))
          (i, chapters[i]),
    ];
    final visibleChapters = _reverseChapters
        ? ordered.reversed.toList(growable: false)
        : ordered;
    final batch = _selecting
        ? chapters.where((c) => _selected.contains(c.url)).toList()
        : chapters;
    final hasChaptersFooter =
        _chaptersFailure != null && !_loadingMoreChapters;
    final media = MediaQuery.of(context);
    final useWide = wide && (chapters.isNotEmpty || _loadingMoreChapters);
    Widget? startReadingButton() {
      if (chapters.isEmpty || _selecting || _busy) return null;
      return SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, Space.target),
          ),
          icon: const Icon(Icons.auto_stories_rounded),
          label: Text(s.bookStart),
          onPressed: chapterBlocked
              ? null
              : () => _act(view, chapter: view.selectedChapter ?? 0),
        ),
      );
    }
    Widget metadataSection() => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!widget.match.source.adult) const CatalogTranslationStatus(),
        BookHeader(
          title: widget.match.source.adult
              ? book.title
              : catalogSession.value?.title(book.title) ?? book.title,
          onSearch: busy || _selecting ? null : () => _searchTitle(book.title),
          author: book.author,
          source: widget.match.source.name,
          publicationStatus: detail.publicationStatus,
          savedPublicationStatus: link?.book.publicationStatus,
          inLibrary: link != null,
          showBackdrop: false,
          offlineStatus: link == null ? null : s.inLibrary,
          onRemove: localBlocked || _selecting
              ? null
              : () => _act(view, edit: _LibraryEdit.remove),
          libraryAction: view.libraryIssue != null && link == null
              ? const SizedBox.shrink()
              : chapters.isEmpty && link == null
              ? _saveMedia(view, loading: loading)
              : FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, Space.target),
                  ),
                  icon: Icon(
                    requireSearch
                        ? Icons.search_rounded
                        : link == null
                        ? Icons.library_add_outlined
                        : Icons.library_books_rounded,
                  ),
                  label: Text(
                    requireSearch
                        ? s.readerSearchToAdd
                        : link == null
                        ? s.addToLibrary
                        : s.catalogOpenLibrary,
                  ),
                  onPressed:
                      localBlocked ||
                          _selecting ||
                          (link == null && chapterBlocked)
                      ? null
                      : requireSearch
                      ? () => _searchTitle(book.title)
                      : () => _act(view, save: link == null ? const [] : null),
                ),
          sourceAction: IconButton.filledTonal(
            tooltip: s.comparisonTitle,
            icon: const Icon(Icons.compare_arrows_rounded),
            onPressed: busy || _selecting
                ? null
                : () => _browse(
                    (_) => SourceComparisonPage(
                      bookTitle: book.title,
                      currentChapters: chapters.length,
                      adult: widget.match.source.adult,
                      currentSourceId: widget.match.source.id,
                      onSave: widget.onSave,
                    ),
                  ),
          ),
          chapters: link?.book.count ?? chapters.length,
          read: link?.read ?? 0,
          cover: (width) => SizedBox(
            width: width,
            height: width * 1.5,
            child: CatalogCover(
              source: widget.match.source,
              book: book.url,
              allowTapRetry: true,
            ),
          ),
        ),
        if (!_selecting)
          SourceVideoAction.forSource(
            key: ValueKey((_page, link?.book.id, link?.revision)),
            match: match,
            inline: true,
          ),
        if (!_selecting &&
            (widget.chapterUrl == null || view.selectedChapter != null))
          Visibility(
            visible: chapters.isEmpty || !chapterBlocked,
            maintainState: true,
            child: SourceIllustratedAction.forSource(
              match: match,
              onOpenChapter: chapters.isEmpty
                  ? null
                  : () => unawaited(
                      _act(
                        view,
                        chapter:
                            view.selectedChapter ?? (link == null ? 0 : null),
                        reviewCheckpoint: widget.reviewHistoryChapter,
                        resume: view.selectedChapter == null && link != null,
                      ),
                    ),
            ),
          ),
        if (!_selecting) SourceAttachmentAction.forSource(match: match),
        if (!_selecting && widget.chapterUrl != null)
          if (view.selectedChapter case final selected?)
            ListTile(
              minTileHeight: Space.target,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.menu_book_rounded),
              title: Text(s.sourceDiscoverSelected),
              subtitle: Text(chapters[selected].title),
              onTap: chapterBlocked
                  ? null
                  : () => _act(
                      view,
                      chapter: selected,
                      reviewCheckpoint: widget.reviewHistoryChapter,
                    ),
            )
          else
            Text(s.sourceDiscoverMapping),
        if (!_selecting)
          SourceDiscoveryEntry(
            source: widget.match.source,
            book: book,
            open: _browse,
            onSave: widget.onSave,
          ),
        const SizedBox(height: Space.sm),
        BookSynopsis(text: _translatedSummary ?? detail.summary),
        if (detail.genres case final genres?)
          BookTagChips(title: s.genres, tags: genres),
        if (preferences?.showCharacterArtInDetails == true)
          ActionTile(
            icon: Icons.palette_outlined,
            title: s.characterArtGallery,
            onTap: busy || _selecting
                ? null
                : () => showCharacterArtGalleryPage(context),
          ),
        if (preferences case final settings?)
          SimilarTitles(
            service: DownloadScope.of(context),
            settings: settings,
            bookId: link?.book.id,
            title: book.title,
            sourceId: widget.match.source.id,
            originalUrl: book.url.toString(),
            onSave: widget.onSave,
            genres: detail.genres,
            explore: true,
            enabled: !localBlocked && !_selecting,
            onReturn: _reload,
          ),
        if (widget.match.source.canSearch)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: busy
                  ? null
                  : () => _browse(
                      (_) => BrowsePage(
                        sources: [widget.match.source],
                        onSave: widget.onSave,
                      ),
                    ),
              icon: const Icon(Icons.auto_awesome_outlined, size: 18),
              label: Text(s.catalogRelated),
            ),
          ),
      ],
    );
    Widget chapterToolsSection() => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_loadingMoreChapters)
          Padding(
            padding: const EdgeInsets.only(bottom: Space.xs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  s.bookLoadingChapters(chapters.length),
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: Space.xs),
                const LinearProgressIndicator(),
              ],
            ),
          ),
        if (chapters.isNotEmpty || _loadingMoreChapters)
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Space.xs,
            runSpacing: Space.xs,
            children: [
              if (useWide)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      s.chapters,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      link == null
                          ? s.bookCount(chapters.length)
                          : s.catalogSourceChapters(chapters.length),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                )
              else
                Text(
                  link == null
                      ? s.bookCount(chapters.length)
                      : s.catalogSourceChapters(chapters.length),
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (chapters.isNotEmpty &&
                      !_selecting &&
                      view.failure == null)
                    useWide
                        ? IconButton.filledTonal(
                            tooltip: s.downloadAll,
                            icon: const Icon(Icons.download_outlined, size: 20),
                            onPressed: chapterBlocked
                                ? null
                                : () => _act(view, save: chapters),
                          )
                        : TextButton.icon(
                            icon: const Icon(Icons.download_outlined, size: 18),
                            label: Text(s.downloadAll),
                            onPressed: chapterBlocked
                                ? null
                                : () => _act(view, save: chapters),
                          ),
                  if (!_selecting && view.failure == null)
                    SourceRefreshButton(
                      onPressed: localBlocked
                          ? null
                          : () => _reload(catalog: true),
                    ),
                  if (chapters.length > 1)
                    IconButton(
                      tooltip: s.reverseChapterOrder,
                      icon: Icon(
                        Icons.swap_vert_rounded,
                        color: _reverseChapters
                            ? theme.colorScheme.primary
                            : null,
                      ),
                      onPressed: () =>
                          setState(() => _reverseChapters = !_reverseChapters),
                    ),
                  if (chapters.length > 5)
                    IconButton(
                      tooltip: s.searchChapters,
                      icon: Icon(
                        _filteringChapters
                            ? Icons.search_off_rounded
                            : Icons.search_rounded,
                        color: _filteringChapters
                            ? theme.colorScheme.primary
                            : null,
                      ),
                      onPressed: () => setState(() {
                        _filteringChapters = !_filteringChapters;
                        if (!_filteringChapters) {
                          _chapterFilter.clear();
                        }
                      }),
                    ),
                  if (chapters.isNotEmpty)
                    TextButton(
                      onPressed: busy || chapterBlocked && !_selecting
                          ? null
                          : () => setState(() {
                              _selecting = !_selecting;
                              _selected.clear();
                            }),
                      child: Text(
                        _selecting
                            ? s.catalogCancelSelection
                            : s.selectChapters,
                      ),
                    ),
                ],
              ),
            ],
          ),
        if (_filteringChapters && chapters.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: Space.xs, bottom: Space.xs),
            child: TextField(
              controller: _chapterFilter,
              decoration: InputDecoration(
                hintText: s.searchChapters,
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: _chapterFilter.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear_rounded),
                        onPressed: () => setState(() => _chapterFilter.clear()),
                      ),
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
        if (chapters.isNotEmpty) const Divider(),
      ],
    );
    Widget chapterRow(int rowIndex) {
      if (rowIndex >= visibleChapters.length) {
        return SourceRecovery(
          issue: _chaptersFailure!,
          source: widget.match.source,
          registry: DownloadScope.of(context).registry,
          details: _chaptersFailureDetails,
          retry: _resumeChapters,
        );
      }
      final (realIndex, chapter) = visibleChapters[rowIndex];
      final compact = media.size.width < Space.tablet;
      if (_selecting) {
        return CheckboxListTile(
          minTileHeight: compact ? Space.target : null,
          contentPadding: EdgeInsets.zero,
          title: Text(chapter.title),
          value: _selected.contains(chapter.url),
          onChanged: chapterBlocked ? null : (_) => _toggle(chapter.url),
        );
      }
      return ListTile(
        minTileHeight: compact ? Space.target : null,
        contentPadding: EdgeInsets.zero,
        leading: SizedBox(
          width: 32,
          child: Text(
            '${realIndex + 1}',
            textAlign: TextAlign.end,
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        title: Text(chapter.title),
        trailing: IconButton(
          tooltip: s.download,
          icon: const Icon(Icons.download_outlined, size: 20),
          onPressed: chapterBlocked
              ? null
              : () => _act(view, save: [chapter]),
        ),
        onTap: chapterBlocked ? null : () => _act(view, chapter: realIndex),
      );
    }

    final Widget mainContent = useWide
        ? _wideCardLayout(
            context,
            metadataSection(),
            ListView.builder(
              key: PageStorageKey(_page),
              controller: _chapterScroll,
              padding: const EdgeInsets.symmetric(
                horizontal: Space.md,
                vertical: Space.xs,
              ),
              itemCount:
                  visibleChapters.length + 1 + (hasChaptersFooter ? 1 : 0),
              itemBuilder: (context, index) => index == 0
                  ? chapterToolsSection()
                  : chapterRow(index - 1),
            ),
            primaryAction: startReadingButton(),
          )
        : ListView.builder(
            key: PageStorageKey(_page),
            controller: _chapterScroll,
            scrollCacheExtent: const ScrollCacheExtent.pixels(600),
            padding: const EdgeInsets.fromLTRB(
              Space.lg,
              Space.sm,
              Space.lg,
              Space.target + 2 * Space.lg,
            ),
            itemCount: visibleChapters.length + 1 + (hasChaptersFooter ? 1 : 0),
            itemBuilder: (context, index) {
              if (index == 0) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    metadataSection(),
                    const Divider(height: Space.md),
                    chapterToolsSection(),
                  ],
                );
              }
              return chapterRow(index - 1);
            },
          );
    return Column(
      children: [
        Expanded(child: mainContent),
        if (loading || _busy) const LinearProgressIndicator(),
        if (!loading && (view.failure != null || view.libraryIssue != null))
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .36,
            ),
            child: SingleChildScrollView(
              primary: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (view.failure case final issue?)
                    _recovery(issue, catalog: true),
                  if (view.libraryIssue case final issue?)
                    _recovery(issue, catalog: false),
                ],
              ),
            ),
          )
        else if (_selecting && chapters.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.page,
              Space.xs,
              Space.page,
              Space.md,
            ),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                icon: const Icon(Icons.download_outlined),
                onPressed: chapterBlocked || batch.isEmpty
                    ? null
                    : () => _act(view, save: batch),
                label: Text(s.catalogDownload(batch.length)),
              ),
            ),
          ),
      ],
    );
  }
}

// A catalog confirmation can finish after Back, a profile lock or a switch
// of library. The catalog visit itself revalidates the exact installation.
CatalogSelection catalogSelection(
  BuildContext context,
  Source source, {
  bool Function()? owns,
}) {
  final route = ModalRoute.of(context);
  final downloads = DownloadScope.of(context);
  final gate = SecurityScope.maybeOf(context);
  final settings = ReadingScope.maybeOf(context);
  final private = settings?.incognito;
  bool active() =>
      context.mounted &&
      route?.isActive == true &&
      owns?.call() != false &&
      identical(downloads, DownloadScope.of(context)) &&
      identical(gate, SecurityScope.maybeOf(context)) &&
      gate?.sealed != true &&
      identical(settings, ReadingScope.maybeOf(context)) &&
      settings?.incognito == private &&
      downloads.registry.allows(source.adult);
  return (
    current: () => route?.isCurrent == true && active(),
    whilePresented: active,
  );
}

class _LiveChapter extends StatefulWidget {
  const _LiveChapter({
    required this.visit,
    required this.link,
    required this.book,
    required this.start,
    required this.illustratedCheckpoint,
    required this.chapters,
    required this.positions,
    required this.readerSession,
  });
  final CatalogVisit visit;
  final CatalogLink? link;
  final RemoteBook book;
  final Uri? illustratedCheckpoint;
  final List<RemoteChapter> chapters;
  final Map<Uri, double>? Function() positions;
  final int Function() readerSession;
  final int start;
  @override
  State<_LiveChapter> createState() => _LiveChapterState();
}

class _LiveChapterState extends State<_LiveChapter> {
  ReadingPreferences? _localSettings;

  @override
  void dispose() {
    _prefetchDelay?.cancel();
    _localSettings?.dispose();
    super.dispose();
  }

  late int _index = widget.start;
  final _visit = IllustratedVisit();
  final _prefetched = <Uri, Future<String>>{};
  Timer? _prefetchDelay;
  Future<String>? _text;
  Widget? _viewer;
  int _turn = 0;
  bool _textOnly = false;
  bool _checking = false;

  void _prefetchNext(
    BuildContext context,
    int currentIndex,
    ReadingPreferences settings,
  ) {
    final nextIndex = currentIndex + 1;
    if (settings.incognito ||
        (!settings.preloadNextChapter && !widget.visit.supportsProgressive) ||
        nextIndex >= widget.chapters.length ||
        widget.visit.source.illustratedOnly) {
      return;
    }
    final nextChapter = widget.chapters[nextIndex];
    if (_prefetched.containsKey(nextChapter.url)) return;
    final turn = _turn;
    final session = widget.readerSession();
    _prefetchDelay?.cancel();
    _prefetchDelay = Timer(const Duration(milliseconds: 450), () {
      _prefetchDelay = null;
      if (!mounted ||
          turn != _turn ||
          _index != currentIndex ||
          session != widget.readerSession() ||
          !readerInForeground ||
          _prefetched.containsKey(nextChapter.url)) {
        return;
      }
      final selection = catalogSelection(
        context,
        widget.visit.source,
        owns: () =>
            mounted && session == widget.readerSession() && readerInForeground,
      );
      final future = widget.visit.preview(
        nextChapter,
        selection: (
          current: selection.whilePresented,
          whilePresented: selection.whilePresented,
        ),
      );
      _prefetched[nextChapter.url] = future;
      while (_prefetched.length > 3) {
        _prefetched.remove(_prefetched.keys.first);
      }
      unawaited(
        future.catchError((_) {
          if (identical(_prefetched[nextChapter.url], future)) {
            _prefetched.remove(nextChapter.url);
          }
          return '';
        }),
      );
    });
  }

  Widget? _illustrated(BuildContext context) {
    final turn = _turn;
    final index = _index;
    final active = catalogSelection(context, widget.visit.source).current;
    void select(int target, {bool download = false, bool textOnly = false}) {
      if (!mounted || turn != _turn || !active()) return;
      unawaited(_jump(target, download: download, textOnly: textOnly));
    }

    return previewIllustratedChapter(
      visit: _visit,
      registry: DownloadScope.of(context).registry,
      source: widget.visit.source,
      book: widget.book,
      chapters: widget.chapters,
      index: index,
      onSelected: select,
      onDownload: () => select(index, download: true),
      onText: () => select(index, textOnly: true),
    );
  }

  Future<void> _jump(
    int index, {
    bool download = false,
    bool textOnly = false,
  }) async {
    if (!mounted || _checking || index < 0 || index >= widget.chapters.length) {
      return;
    }
    final session = widget.readerSession();
    final active = catalogSelection(
      context,
      widget.visit.source,
      owns: () => readerInForeground && session == widget.readerSession(),
    ).current;
    if (!active()) return;
    setState(() => _checking = true);
    try {
      final current = await widget.visit.confirm(
        widget.link,
        chapterUrl: widget.chapters[index].url,
      );
      if (!mounted || !active()) return;
      if (current?.book.title != widget.link?.book.title) {
        throw const SourceFailure(SourceIssue.changed);
      }
      if (download || current?.ordinal != null) {
        Navigator.of(context).pop<_PreviewResult>((
          link: current,
          download: download ? widget.chapters[index] : null,
          session: session,
        ));
        return;
      }
      _prefetchDelay?.cancel();
      setState(() {
        _index = index;
        _turn++;
        _viewer = null;
        _text = null;
        _textOnly = textOnly;
      });
    } catch (error) {
      if (mounted && active()) {
        notify(context, sourceMessage(context.l10n, error));
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) => sourceAccess(
    DownloadScope.of(context).registry,
    widget.visit.source.adult,
    _content,
  );

  Future<String> _preview(BuildContext context) {
    final turn = _turn;
    final session = widget.readerSession();
    final chapter = widget.chapters[_index];
    final cached = _prefetched.remove(chapter.url);
    if (cached != null) return cached;
    return widget.visit.preview(
      chapter,
      selection: catalogSelection(
        context,
        widget.visit.source,
        owns: () =>
            mounted &&
            turn == _turn &&
            session == widget.readerSession() &&
            readerInForeground &&
            chapter == widget.chapters[_index],
      ),
    );
  }

  Widget _content(BuildContext context) {
    final pagesFirst =
        !_textOnly &&
        (widget.visit.source.illustratedOnly ||
            widget.chapters[_index].url == widget.illustratedCheckpoint);
    return FutureBuilder<String>(
      key: ValueKey(_turn),
      // A declared comic goes directly to selected-page review. Only an
      // explicit text fallback can start a prose request for that chapter.
      future: pagesFirst ? null : (_text ??= _preview(context)),
      builder: (context, snapshot) {
        final ready = snapshot.connectionState == ConnectionState.done;
        final illustrated =
            pagesFirst ||
            ready &&
                SourceFailure.reason(snapshot.error) ==
                    SourceIssue.illustratedChapter;
        if (illustrated && !_textOnly) {
          // Keep the same reader and its consent owner while a turn is being
          // confirmed. A successful jump gives the entire subtree a new key.
          final viewer = _viewer ??= _illustrated(context);
          if (viewer != null) return viewer;
        }
        final index = _index;
        final url = widget.chapters[index].url;
        final site =
            !_checking &&
                (illustrated || ready && snapshot.hasData) &&
                ReadingScope.maybeOf(context)?.incognito != true
            ? readerPageSite(
                context,
                registry: DownloadScope.of(context).registry,
                source: widget.visit.source,
                page: url,
              )
            : null;
        if (ready && !illustrated && snapshot.hasData) {
          final settings =
              ReadingScope.maybeOf(context) ??
              (_localSettings ??= ReadingPreferences(null));
          _prefetchNext(context, index, settings);
          final turn = _turn;
          // Retire the scroll controller and in-memory fraction together on
          // a privacy change, even if the chapter itself stays on screen.
          final positions = widget.positions();
          return CatalogChapterReader(
            key: ObjectKey(positions),
            bookTitle: widget.book.title,
            siteAction: site,
            chapters: widget.chapters,
            index: index,
            text: snapshot.requireData,
            settings: settings,
            initialPosition: settings.incognito ? 0 : positions?[url] ?? 0,
            onPosition: (value) {
              if (mounted &&
                  turn == _turn &&
                  !settings.incognito &&
                  identical(positions, widget.positions())) {
                positions?[url] = value;
              }
            },
            onSelect: _checking ? null : (target) => _jump(target),
            onDownload: _checking ? null : () => _jump(index, download: true),
          );
        }
        return Scaffold(
          appBar: AppBar(
            title: Text(
              widget.chapters[index].title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            actions: [
              if (site != null)
                SizedBox.square(dimension: Space.target, child: site),
            ],
          ),
          body: SafeArea(
            child: !ready && !illustrated
                ? const Center(child: LoadingSpinner.page())
                : _body(context, snapshot, illustrated),
          ),
        );
      },
    );
  }

  Widget _body(
    BuildContext context,
    AsyncSnapshot<String> snapshot,
    bool illustrated,
  ) => ListView(
    key: ValueKey(_index),
    padding: const EdgeInsets.fromLTRB(
      Space.page,
      Space.md,
      Space.page,
      Space.target,
    ),
    children: [
      if (illustrated) ...[
        SourceMessage(
          SourceIssue.illustratedChapter.label(context.l10n),
          icon: Icons.image_outlined,
        ),
        Center(
          child: FilledButton.icon(
            onPressed: _checking ? null : () => _jump(_index, download: true),
            icon: const Icon(Icons.download_outlined),
            label: Text(context.l10n.catalogDownload(1)),
          ),
        ),
      ] else
        SourceRecovery(
          issue: SourceFailure.reason(snapshot.error),
          source: widget.visit.source,
          registry: DownloadScope.of(context).registry,
          details: SourceRecovery.safeDetails(
            snapshot.error,
            source: widget.visit.source,
          ),
          retry: _checking ? null : () => _jump(_index, textOnly: _textOnly),
        ),
      const SizedBox(height: Space.xl),
      Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          IconButton(
            onPressed: _checking || _index == 0
                ? null
                : () => _jump(_index - 1),
            tooltip: context.l10n.previousChapter,
            icon: const Icon(Icons.chevron_left_rounded),
          ),
          Text(
            context.l10n.chapterRatio(_index + 1, widget.chapters.length),
            semanticsLabel: context.l10n.chapterPosition(
              _index + 1,
              widget.chapters.length,
            ),
          ),
          IconButton(
            onPressed: _checking || _index == widget.chapters.length - 1
                ? null
                : () => _jump(_index + 1),
            tooltip: context.l10n.nextChapter,
            icon: const Icon(Icons.chevron_right_rounded),
          ),
        ],
      ),
    ],
  );
}
