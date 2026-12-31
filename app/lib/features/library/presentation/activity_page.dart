import 'dart:async';
import 'dart:convert' show utf8;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';
import 'package:omnira/l10n/app_strings.dart';

import '../../../design/chapter_body.dart';
import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../settings.dart';
import '../../downloads/domain/downloads.dart';
import '../../downloads/domain/linked_library.dart' show RefreshProblem;
import '../../sources/book_actions.dart' show SourceIssueLabel;
import '../../sources/domain/saved_media.dart' show MediaHistoryStore;
import '../../sources/domain/source.dart'
    show SaveSelection, SourceFailure, SourceIssue;
import '../../sources/domain/source_illustrations.dart'
    show SelectedIllustratedSource;
import '../../sources/presentation/saved_media.dart' show SavedMediaShelf;
import '../../sources/presentation/saved_media_access.dart'
    show SavedMediaLookup, savedMediaAccess;
import '../../security/security_controller.dart'
    show SecurityController, SecurityScope;
import '../../downloads/domain/source_library.dart';
import '../../downloads/download_services.dart';
import '../../downloads/download_actions.dart';
import '../domain/library.dart';
import '../domain/shelf/shelf_media.dart';
import '../domain/shelf/shelf_view.dart';
import 'book_cover.dart';
import 'chapter_actions/chapter_bar.dart';
import 'library_media.dart';
import 'selection_shortcut.dart';

part 'activity_tile.dart';
part 'update_failures.dart';

typedef OpenChapter = Future<void> Function(Book book, int? chapter);

bool _canResumeIllustration(
  Book book,
  LibraryRepository library,
  SourceLibrary? downloads,
  SecurityController? security,
) {
  final source = book.sourceId;
  final registry = downloads?.registry;
  if (source == null ||
      downloads?.library != library ||
      registry == null ||
      registry.repository is! SelectedIllustratedSource) {
    return false;
  }
  final entry = registry.find(source);
  return entry != null &&
      entry.enabled &&
      entry.source.illustratedOnly &&
      registry.allows(entry.source.adult) &&
      (!entry.source.adult || security?.session.adultLocked == false);
}

/// Resolve the History shortcut independently of the visible page. A media
/// work opens its existing review sheet, never a network request or a player.
Future<void> resumeLastVisit(
  BuildContext context, {
  required LibraryRepository library,
  required bool Function() current,
  required OpenChapter open,
  required VoidCallback onMediaReturn,
  SaveSelection? onSave,
}) => _withHistorySession(
  context,
  current: current,
  run: (downloads, active) => _openLatestActivity(
    context,
    library: library,
    downloads: downloads,
    active: active,
    open: open,
    onMediaReturn: onMediaReturn,
    onSave: onSave,
  ),
);

Future<void> _withHistorySession(
  BuildContext context, {
  required bool Function() current,
  required Future<void> Function(
    SourceLibrary? downloads,
    bool Function() active,
  )
  run,
}) async {
  final downloads = context
      .getInheritedWidgetOfExactType<DownloadScope>()
      ?.downloads;
  final reading = context
      .getInheritedWidgetOfExactType<ReadingScope>()
      ?.notifier;
  final private = reading?.incognito;
  // Both a shortcut and a row lookup can span two privacy changes before
  // the next frame. The original preference object may still be mounted.
  var retired = false;
  void privacyChanged() {
    if (reading?.incognito != private) retired = true;
  }

  bool active() =>
      !retired &&
      context.mounted &&
      current() &&
      reading?.incognito == private &&
      identical(
        context.getInheritedWidgetOfExactType<ReadingScope>()?.notifier,
        reading,
      ) &&
      identical(
        context.getInheritedWidgetOfExactType<DownloadScope>()?.downloads,
        downloads,
      );
  if (!active()) return;
  reading?.addListener(privacyChanged);
  try {
    await run(downloads, active);
  } finally {
    reading?.removeListener(privacyChanged);
  }
}

Future<void> _openLatestActivity(
  BuildContext context, {
  required LibraryRepository library,
  required SourceLibrary? downloads,
  required bool Function() active,
  required OpenChapter open,
  required VoidCallback onMediaReturn,
  SaveSelection? onSave,
}) async {
  final Object media = library;
  if (media is LibraryMediaQueries && identical(downloads?.library, library)) {
    final access = savedMediaAccess(context, watchReading: false);
    if (access != null) {
      bool valid() =>
          active() &&
          access.current &&
          savedMediaAccess(context, watchReading: false) == access;
      final Object store = access.store;
      if (store is MediaHistoryStore) {
        final page = await store.mediaVisits(
          search: '',
          latest: true,
          limit: 1,
        );
        if (!context.mounted || !valid()) return;
        if (page.items.isNotEmpty) {
          await SavedMediaShelf.openVisit(
            context,
            page.items.first,
            stillCurrent: valid,
            onSave: onSave,
          );
          if (active()) onMediaReturn();
          return;
        }
      } else {
        final page = await media.queryLibraryMedia(
          mode: 'latest',
          search: '',
          limit: 1,
        );
        if (!context.mounted || !valid()) return;
        if (page.items.isNotEmpty) {
          await SavedMediaShelf.openItem(
            context,
            page.items.first.media,
            stillCurrent: valid,
          );
          if (active()) onMediaReturn();
          return;
        }
      }
    }
  }
  final page = await library.readActivityWindow(
    history: true,
    offset: 0,
    limit: 1,
    current: active,
  );
  if (!active() || page == null || page.events.isEmpty) return;
  final event = page.events.first;
  final book = page.books.where((b) => b.id == event.bookId).firstOrNull;
  if (book == null) return;
  if (!event.available &&
      book.sourceId != null &&
      downloads?.registry.repository is SelectedIllustratedSource) {
    try {
      await downloads!.registry.load();
    } catch (_) {
      if (active()) await open(book, null);
      return;
    }
  }
  if (!context.mounted || !active()) return;
  final resume =
      event.available ||
      _canResumeIllustration(
        book,
        library,
        downloads,
        SecurityScope.maybeOf(context),
      );
  await open(book, resume ? event.index : null);
}

enum _HistoryDateFilter { allTime, today, yesterday, past7Days, custom }

enum _UpdateMenuAction { refresh, download, clear }

enum _HistoryBucket { today, yesterday, weekly, earlier }

enum _HistoryMenuAction { select, groupByNovel, refresh, clearAll }

enum _HistoryRemoveChoice { chapter, book }

typedef _ActivityPosition = ({int start, int count, double pixels});

/// One transient return position. Only explicitly submitted queries can
/// accompany it. No titles, chapter data or text controllers are retained.
/// The next visit always fetches a current window before restoring that offset.
class ActivityScrollMemory {
  ({
    _ActivityPosition position,
    int revision,
    int? session,
    bool history,
    ActivityFilter filter,
    _HistoryDateFilter dateFilter,
    DateTimeRange? range,
  })?
  _saved;

  WeakReference<ReadingPreferences>? _preferences;
  WeakReference<SecurityController>? _security;
  WeakReference<LibraryRepository>? _library;
  Timer? _expiry;

  bool _sameOwners(
    ReadingPreferences? preferences,
    SecurityController? security,
    LibraryRepository library,
  ) =>
      identical(_preferences?.target, preferences) &&
      (_security == null
          ? security == null
          : security != null && identical(_security?.target, security)) &&
      identical(_library?.target, library);

  void _watch(
    ReadingPreferences preferences,
    SecurityController? security,
    LibraryRepository library,
  ) {
    _preferences = WeakReference(preferences);
    _security = security == null ? null : WeakReference(security);
    _library = WeakReference(library);
    preferences.addListener(_invalidate);
    security?.addListener(_invalidate);
    // The owning route need not dispose this memory. Offscreen searches
    // expire and detach their privacy listeners independently.
    _expiry = Timer(const Duration(minutes: 2), clear);
  }

  void _invalidate() {
    final security = _security?.target;
    if (_preferences?.target?.incognito != false ||
        (_security != null && security == null) ||
        security?.sealed == true ||
        security?.coverSession != _saved?.session) {
      clear();
    }
  }

  void clear() {
    _expiry?.cancel();
    _expiry = null;
    _preferences?.target?.removeListener(_invalidate);
    _security?.target?.removeListener(_invalidate);
    _preferences = null;
    _security = null;
    _library = null;
    _saved = null;
  }
}

/// Use the saved offset only for the first list. Empty results can detach
/// the list and the next search must start at the beginning.
class _ActivityScrollController extends ScrollController {
  _ActivityScrollController(double offset)
    : super(initialScrollOffset: offset, keepScrollOffset: false);

  bool _attached = false;

  @override
  double get initialScrollOffset => _attached ? 0 : super.initialScrollOffset;

  @override
  void attach(ScrollPosition position) {
    super.attach(position);
    _attached = true;
  }
}

class ActivityPage extends StatefulWidget {
  const ActivityPage({
    super.key,
    required this.history,
    required this.library,
    this.books = const [],
    this.revision = 0,
    required this.open,
    this.onSave,
    required this.onChanged,
    required this.onRefresh,
    this.onRefreshBooks,
    this.refreshProblems = const [],
    this.refreshFailures = 0,
    this.retryRefresh,
    this.openRefreshProblem,
    this.onSelectionChanged,
    this.onSearchingChanged,
    this.onBusyChanged,
    this.scrollMemory,
  });
  final ActivityScrollMemory? scrollMemory;
  final bool history;
  final LibraryRepository library;

  /// A parent with an existing page can provide the books it already has.
  /// The app shell otherwise requests only the IDs in each activity window.
  final List<Book> books;
  final int revision;
  final OpenChapter open;
  final SaveSelection? onSave;
  final VoidCallback onChanged;
  final Future<void> Function() onRefresh;
  final Future<void> Function(Iterable<int>)? onRefreshBooks;
  final List<RefreshProblem> refreshProblems;
  final int refreshFailures;
  final Future<void> Function(List<RefreshProblem>)? retryRefresh;
  final Future<void> Function(RefreshProblem)? openRefreshProblem;
  final ValueChanged<bool>? onSelectionChanged;
  final ValueChanged<bool>? onSearchingChanged;
  final ValueChanged<bool>? onBusyChanged;
  @override
  State<ActivityPage> createState() => ActivityPageState();
}

class ActivityPageState extends State<ActivityPage> {
  static const pageSize = 60;
  static const _updateSelectionLimit = 5000;
  final _anchors = _ActivityAnchors();
  ({int ticket, _ActivityPosition position, _ActivityOffsets anchors})?
  _restoring;
  int _scrollIntent = 0;
  int _start = 0;
  bool _incognito = false;
  ScrollController? _scroll;
  bool _appendScheduled = false;
  final _showTop = ValueNotifier(false);
  bool _canRemember = false;
  bool _sealed = false;
  SecurityController? _security;
  int? _session;
  ({
    _ActivityPosition position,
    int revision,
    int? session,
    ActivityFilter filter,
  })?
  _beforeSearch;

  int _startScroll() {
    final memory = widget.scrollMemory;
    final saved = memory?._saved;
    final restore =
        _canRemember &&
        saved != null &&
        (memory?._library == null && saved.filter.search == null ||
            memory?._sameOwners(_prefs, _security, widget.library) == true) &&
        saved.session == _session &&
        saved.history == widget.history &&
        saved.filter.groupByNovel == _groupByNovel &&
        saved.revision == widget.revision;
    if (restore) {
      _dateFilter = saved.dateFilter;
      _dateRange = saved.range;
      if (!widget.history) {
        _filter = switch (saved.filter.kind) {
          ActivityFilterKind.all => const ActivityFilter.all(),
          ActivityFilterKind.uncategorized =>
            const ActivityFilter.uncategorized(),
          ActivityFilterKind.category => ActivityFilter.category(
            saved.filter.categoryId!,
          ),
        };
      }
      if (saved.filter.search case final query?) {
        _searchController.text = _appliedSearch = query;
        _searching = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _searching) widget.onSearchingChanged?.call(true);
        });
      }
      if (saved.filter == _activeFilter()) {
        _scroll = _ActivityScrollController(saved.position.pixels);
        _start = saved.position.start;
        return saved.position.count;
      }
    }
    widget.scrollMemory?.clear();
    _scroll = _ActivityScrollController(0);
    return pageSize;
  }

  // Keep exact pixels for short windows. For a deep list, start the next
  // bounded read at the first visible visit, without replaying earlier pages.
  _ActivityPosition _position(double pixels) {
    final loaded = _offset - _start;
    if (loaded <= pageSize * 2) {
      return (
        start: _start,
        count: loaded > pageSize ? pageSize * 2 : pageSize,
        pixels: pixels < 0 ? 0.0 : pixels,
      );
    }
    final first = _firstVisibleOffset();
    // The user may have paged past two windows and scrolled back to a
    // selection. Keep the existing two-page budget for revalidating it.
    if (_selecting && first - _start < pageSize) {
      return (
        start: _start,
        count: pageSize * 2,
        pixels: pixels < 0 ? 0.0 : pixels,
      );
    }
    return (
      start: first,
      count: _selecting ? pageSize * 2 : pageSize,
      pixels: 0.0,
    );
  }

  int _firstVisibleOffset() {
    final index = _anchors.firstVisible();
    if (index == null || index >= items.length) return _start;
    final event = items[index];
    return _byKey[(event.bookId, event.index)]?.offset ?? _start;
  }

  void _backToTop() {
    if (_busy || _selecting || _replacing || _sealed) return;
    if (_start > 0) {
      widget.scrollMemory?.clear();
      _restartList();
      return;
    }
    final scroll = _scroll;
    if (scroll == null || !scroll.hasClients) return;
    if (_prefs?.reduceMotion == true ||
        MediaQuery.disableAnimationsOf(context) ||
        scroll.offset > scroll.position.viewportDimension * 4) {
      scroll.jumpTo(0);
    } else {
      unawaited(
        scroll.animateTo(
          0,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        ),
      );
    }
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is UserScrollNotification) {
      _scrollIntent++;
      _restoring = null;
    }
    final metrics = notification.metrics;
    final deep = metrics.pixels > metrics.viewportDimension * 2;
    if (_showTop.value != deep) {
      scheduleMicrotask(() {
        final scroll = _scroll;
        if (!mounted || scroll == null || !scroll.hasClients) return;
        _showTop.value = scroll.offset > scroll.position.viewportDimension * 2;
      });
    }
    if (notification is ScrollEndNotification && !_updatesDateCurrent) {
      return false;
    }
    if (notification is ScrollEndNotification &&
        _searching &&
        !_replacing &&
        !_selecting &&
        !failed &&
        _searchDebounce?.isActive != true &&
        widget.scrollMemory?._saved?.filter.search == _appliedSearch) {
      _rememberSubmitted(
        metrics.pixels.clamp(0.0, metrics.maxScrollExtent).toDouble(),
      );
    }
    if (notification is ScrollEndNotification &&
        _canRemember &&
        !_searching &&
        _appliedSearch.isEmpty &&
        !_replacing &&
        !_selecting &&
        !failed) {
      // Bound the returning read to two pages, including on legacy servers.
      if (_start > 0 || metrics.pixels > 0) {
        widget.scrollMemory?.clear();
        widget.scrollMemory?._saved = (
          position: _position(
            metrics.pixels.clamp(0.0, metrics.maxScrollExtent).toDouble(),
          ),
          revision: widget.revision,
          session: _session,
          history: widget.history,
          filter: _activeFilter(),
          dateFilter: _dateFilter,
          range: _dateRange,
        );
        if (_prefs case final prefs?) {
          widget.scrollMemory?._watch(prefs, _security, widget.library);
        }
      } else {
        widget.scrollMemory?.clear();
      }
    }
    if (notification is ScrollUpdateNotification &&
        (notification.scrollDelta ?? 0) > 0 &&
        metrics.extentAfter < metrics.viewportDimension * .65 &&
        !_appendScheduled &&
        !loading &&
        more &&
        !failed &&
        !_busy &&
        !_selecting &&
        _searchDebounce?.isActive != true) {
      final owner = generation;
      _appendScheduled = true;
      // Scroll notifications arrive during layout. Defer the view update
      // and discard it if another tab or search has replaced this page.
      scheduleMicrotask(() {
        _appendScheduled = false;
        if (mounted &&
            owner == generation &&
            !_busy &&
            !_selecting &&
            !failed &&
            _searchDebounce?.isActive != true) {
          unawaited(_load());
        }
      });
    }
    return false;
  }

  final items = <ChapterActivity>[];
  final _books = <int, Book>{};
  final _byKey = <(int, int), ({ChapterActivity event, int offset})>{};
  final _updates = <(int, int), ReviewedUpdate>{};
  final _days = <int, List<(int, int)>>{};
  (int, Duration, RelativeTimeMode)? _historyScope;
  int _indexedHistory = 0;
  int _historyVisit = 0;
  int _offset = 0;
  ActivityFilter? _loadedFilter;
  bool _hasMissing = false;

  int _dayKey(DateTime date) => date.year * 10000 + date.month * 100 + date.day;

  void _clearPage() {
    _books.clear();
    items.clear();
    _byKey.clear();
    _updates.clear();
    _days.clear();
    _historyScope = null;
    _indexedHistory = 0;
    _start = _offset = 0;
    _loadedFilter = null;
    _hasMissing = false;
  }

  void _appendPage(List<ChapterActivity> events) {
    // Offset counts database rows, including overlaps if the feed changed.
    for (final event in events) {
      final offset = _offset++;
      final key = (event.bookId, event.index);
      if (!_books.containsKey(event.bookId) || _byKey.containsKey(key)) {
        continue;
      }
      _byKey[key] = (event: event, offset: offset);
      items.add(event);
      if (widget.history) {
        if (!event.available &&
            _changes == null &&
            _books[event.bookId]?.sourceId != null) {
          _watchHistorySources();
        }
        continue;
      }
      if (!event.available) _hasMissing = true;
      (_days[_dayKey(_date(event))] ??= []).add(key);
    }
  }

  (int, Duration, RelativeTimeMode) _calendar(DateTime now) =>
      (_dayKey(now), now.timeZoneOffset, _relativeTime);

  int _sectionKey(DateTime date, DateTime now) =>
      widget.history && _relativeTime != RelativeTimeMode.off
      ? _historyBucket(date, now).index
      : _dayKey(date);

  // Only selection needs a History index. The displayed rows already omit
  // missing books, page overlaps and any visits folded into a novel.
  void _indexHistory(DateTime now) {
    final scope = _calendar(now);
    if (_historyScope != scope) {
      _historyScope = scope;
      _indexedHistory = 0;
      _days.clear();
    }
    while (_indexedHistory < items.length) {
      final event = items[_indexedHistory++];
      final key = _sectionKey(_date(event), now);
      (_days[key] ??= []).add((event.bookId, event.index));
    }
  }

  Widget _selectionHeader(
    DateTime date,
    DateTime now,
    Map<int, int> selectedCounts,
  ) {
    final ticket = generation;
    final history = widget.history;
    final epoch = _selectionEpoch;
    final visit = _historyVisit;
    final offset = _offset;
    final day = _sectionKey(date, now);
    final rows = _days[day] ?? const <(int, int)>[];
    final label = history && _relativeTime != RelativeTimeMode.off
        ? _historyBucketLabel(context, _historyBucket(date, now))
        : _day(context, date);
    final size = rows.length;
    final all = rows.isNotEmpty && selectedCounts[day] == rows.length;
    final s = context.l10n;
    return Row(
      children: [
        Expanded(
          child: SectionHeader(
            label,
            count: rows.length,
            color: history ? Theme.of(context).colorScheme.primary : null,
          ),
        ),
        IconButton(
          tooltip: switch ((history, all)) {
            (true, true) => s.bookFlowDeselectHistoryGroup(label),
            (true, false) => s.bookFlowSelectHistoryGroup(label),
            (false, true) => s.activityUnselectDay(label),
            (false, false) => s.activitySelectDay(label),
          },
          icon: Icon(all ? Icons.deselect_rounded : Icons.select_all_rounded),
          onPressed:
              _busy ||
                  _replacing ||
                  rows.isEmpty ||
                  _searchDebounce?.isActive == true ||
                  history && loading
              ? null
              : () {
                  if (_busy ||
                      !_actionCurrent(ticket) ||
                      rows.length != size ||
                      !identical(rows, _days[day])) {
                    return;
                  }
                  if (history) {
                    if (!_pickingHistory ||
                        loading ||
                        !TickerMode.valuesOf(context).enabled ||
                        epoch != _selectionEpoch ||
                        visit != _historyVisit ||
                        offset != _offset ||
                        _searchController.text.trim() != _appliedSearch) {
                      return;
                    }
                    if (_loadedFilter != _activeFilter()) {
                      notify(context, s.bookFlowHistoryDateChanged);
                      return;
                    }
                    if (_historyScope != _calendar(DateTime.now())) {
                      setState(() {});
                      notify(context, s.bookFlowActivityChanged);
                      return;
                    }
                  }
                  if (_selected.isEmpty) triggerHaptic(context);
                  _changeSelection(() {
                    if (all) {
                      _selected.removeAll(rows);
                    } else {
                      _selected.addAll(rows);
                    }
                  });
                },
        ),
      ],
    );
  }

  final _adding = <(int, int)>{};
  final _queued = <(int, int)>{};
  final _trackedJobs = <int, (DownloadJob, int)>{};
  final _selected = <(int, int)>{};
  StreamSubscription<void>? _changes;
  SourceLibrary? _downloads;
  ReadingPreferences? _prefs;
  bool _replacing = false;
  // The shell owns progress and cancellation. Only suppress repeat refresh
  // gestures here so navigation stays available during the source check.
  bool _refreshing = false;
  VoidCallback? _cancelUpdatePrompt;
  _ActivityPosition? _dismissalPosition;
  ModalRoute<dynamic>? _problemSheet;
  bool _reviewingProblems = false;
  _ProblemDraft? _problemDraft;
  bool _working = false;
  bool get _busy => _working;
  set _busy(bool value) {
    if (_working == value) return;
    _working = value;
    widget.onBusyChanged?.call(value);
  }

  bool _searching = false;
  String _appliedSearch = '';
  bool _invalidSearch = false;
  DateTimeRange? _dateRange;
  final _searchController = TextEditingController();
  final _searchFocus = FocusNode();
  Timer? _searchDebounce;
  bool _groupByNovel = false;
  _HistoryDateFilter _dateFilter = _HistoryDateFilter.allTime;
  ActivityFilter _filter = const ActivityFilter.all();
  List<Collection> _categories = const [];
  int _categoriesGeneration = 0;
  int generation = 0;
  int? _mediaVisitGeneration;
  bool loading = false, more = true, failed = false;
  bool _pickingHistory = false;
  bool get _selecting => _pickingHistory || _selected.isNotEmpty;

  bool get _updatesDateCurrent =>
      widget.history ||
      _loadedFilter == null ||
      _dateFilter == _HistoryDateFilter.allTime ||
      _loadedFilter == _activeFilter();

  bool _actionCurrent(int ticket) => !_replacing && _viewCurrent(ticket);

  bool _viewCurrent(int ticket) {
    if (!mounted ||
        ticket != generation ||
        _sealed ||
        _security?.sealed == true ||
        _security?.coverSession != _session ||
        (_prefs?.incognito == true) != _incognito ||
        _searchDebounce?.isActive == true ||
        ModalRoute.isCurrentOf(context) == false) {
      return false;
    }
    if (_updatesDateCurrent) return true;
    // A relative interval rolled over. Reopen the first window before
    // allowing an operation on rows from the previous day.
    widget.scrollMemory?.clear();
    _beforeSearch = null;
    _restartList();
    return false;
  }

  bool _sameRow(ChapterActivity event) =>
      _byKey[(event.bookId, event.index)]?.event == event;

  void _startSelection([ChapterActivity? event]) {
    if (_busy ||
        loading ||
        !_actionCurrent(generation) ||
        !widget.history ||
        (event != null && !_sameRow(event))) {
      return;
    }
    _changeSelection(() {
      _pickingHistory = true;
      if (event != null) _selected.add((event.bookId, event.index));
    });
  }

  bool get _historyFiltered =>
      widget.history &&
      (_appliedSearch.trim().isNotEmpty ||
          _dateFilter != _HistoryDateFilter.allTime);
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.history &&
        (ModalRoute.isCurrentOf(context) == false ||
            !TickerMode.valuesOf(context).enabled)) {
      _historyVisit++;
    }
    final downloads = context
        .dependOnInheritedWidgetOfExactType<DownloadScope>()
        ?.downloads;
    if (_downloads != downloads) _stopWatching();
    _downloads = downloads;
    final prefs = ReadingScope.maybeOf(context);
    final security = SecurityScope.maybeOf(context);
    final wasSealed = _sealed;
    _sealed = security?.sealed == true;
    final sessionChanged =
        _scroll != null &&
        (_session != security?.coverSession ||
            _incognito != (prefs?.incognito == true) ||
            !identical(_security, security) ||
            !identical(_prefs, prefs));
    _incognito = prefs?.incognito == true;
    _security = security;
    _session = security?.coverSession;
    _canRemember = prefs?.incognito != true && security?.sealed != true;
    if (_cancelUpdatePrompt != null &&
        (sessionChanged || _sealed || !TickerMode.valuesOf(context).enabled)) {
      _cancelUpdatePrompt?.call();
    }
    if (!_canRemember || sessionChanged) {
      _problemDraft = null;
      _dismissProblemSheet();
      _beforeSearch = null;
      widget.scrollMemory?.clear();
    }
    if (sessionChanged || _sealed && !wasSealed) {
      _restoring = null;
      _stopWatching();
      _categoriesGeneration++;
      _categories = const [];
      _filter = const ActivityFilter.all();
      _dateFilter = _HistoryDateFilter.allTime;
      _dateRange = null;
      _searchDebounce?.cancel();
      _searchController.clear();
      _appliedSearch = '';
      _invalidSearch = false;
      if (_searching) {
        _searching = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_searching) widget.onSearchingChanged?.call(false);
        });
      }
      generation++;
      _clearPage();
      loading = _replacing = failed = false;
      more = true;
      if (_selecting) {
        _selected.clear();
        _pickingHistory = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_selecting) widget.onSelectionChanged?.call(false);
        });
      }
    }
    if (_prefs != prefs) {
      _prefs = prefs;
      if (widget.history) {
        _groupByNovel = prefs?.groupHistoryByNovel ?? false;
      }
    }
    if (_sealed) return;
    if (!widget.history && (_scroll == null || sessionChanged || wasSealed)) {
      unawaited(_loadCategories());
    }
    if (_scroll == null) {
      final count = _startScroll();
      unawaited(_load(reset: true, count: count, start: _start));
    } else if (sessionChanged || wasSealed) {
      unawaited(_load(reset: true));
    }
  }

  @override
  void didUpdateWidget(ActivityPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final replaced =
        oldWidget.history != widget.history ||
        oldWidget.library != widget.library;
    if (replaced ||
        !identical(oldWidget.refreshProblems, widget.refreshProblems) ||
        oldWidget.refreshFailures != widget.refreshFailures ||
        (oldWidget.retryRefresh == null) != (widget.retryRefresh == null) ||
        (oldWidget.openRefreshProblem == null) !=
            (widget.openRefreshProblem == null)) {
      _problemDraft = null;
      _dismissProblemSheet();
    } else if (_reviewingProblems && oldWidget.revision != widget.revision) {
      _dismissProblemSheet();
    }
    if (replaced) {
      _restoring = null;
      _beforeSearch = null;
      widget.scrollMemory?.clear();
      _scroll?.dispose();
      _scroll = ScrollController(keepScrollOffset: false);
      final wasSelecting = _selecting;
      final wasSearching = _searching;
      _selected.clear();
      _pickingHistory = false;
      _searchDebounce?.cancel();
      _searchController.clear();
      _appliedSearch = '';
      _invalidSearch = false;
      _dateRange = null;
      _searching = false;
      _dateFilter = _HistoryDateFilter.allTime;
      _groupByNovel = widget.history
          ? (_prefs?.groupHistoryByNovel ?? false)
          : false;
      _filter = const ActivityFilter.all();
      _categories = const [];
      _categoriesGeneration++;
      _stopWatching();
      _clearPage();
      if (wasSelecting) widget.onSelectionChanged?.call(false);
      if (wasSearching) widget.onSearchingChanged?.call(false);
    }
    final pending = _restoring?.ticket == generation ? _restoring : null;
    if (oldWidget.revision != widget.revision) {
      _beforeSearch = null;
      final submitted =
          _searching &&
          _appliedSearch.isNotEmpty &&
          widget.scrollMemory?._saved?.filter == _activeFilter();
      widget.scrollMemory?.clear();
      final scroll = _scroll;
      if (submitted &&
          (!_replacing || pending != null) &&
          !_selecting &&
          scroll != null &&
          scroll.hasClients) {
        _rememberSubmitted(scroll.offset, position: pending?.position);
      }
    }
    if (replaced ||
        oldWidget.books != widget.books ||
        oldWidget.revision != widget.revision) {
      if (!widget.history) unawaited(_loadCategories());
      final sameList =
          !replaced &&
          _canRemember &&
          (!_replacing || pending != null) &&
          !_invalidSearch &&
          _loadedFilter == _activeFilter();
      final scroll = _scroll;
      if (sameList && pending != null) {
        // A second revision supersedes the read, not the return destination.
        unawaited(_restorePosition(pending.position, anchors: pending.anchors));
      } else if (sameList &&
          scroll != null &&
          scroll.hasClients &&
          (scroll.offset > 0 || _start > 0 || _selecting)) {
        unawaited(
          _restorePosition(
            _dismissalPosition ?? _position(scroll.offset),
            anchors: _dismissalPosition == null && scroll.offset > 0
                ? _anchors.capture()
                : const {},
          ),
        );
      } else {
        final refreshingUpdates =
            _refreshing &&
            !widget.history &&
            !replaced &&
            !_selecting &&
            !_searching &&
            _canRemember;
        unawaited(
          _load(
            reset: true,
            count: refreshingUpdates ? _refreshCount : pageSize,
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    _cancelUpdatePrompt?.call();
    _dismissProblemSheet();
    _searchDebounce?.cancel();
    _searchController.dispose();
    _searchFocus.dispose();
    _showTop.dispose();
    _scroll?.dispose();
    _stopWatching();
    super.dispose();
  }

  void _stopWatching() {
    unawaited(_changes?.cancel());
    _changes = null;
    _queued.clear();
    _trackedJobs.clear();
  }

  // Updates watch the queue. History only needs the local installation
  // snapshot when an earlier visit has no downloaded chapter.
  void _watchHistorySources() {
    final registry = _downloads?.registry;
    if (registry == null || registry.repository is! SelectedIllustratedSource) {
      return;
    }
    void changed() {
      if (mounted &&
          widget.history &&
          !_sealed &&
          _downloads?.registry == registry) {
        setState(() {});
      }
    }

    _changes = registry.changes.listen((_) => changed());
    unawaited(
      registry.load().then(
        (_) => changed(),
        onError: (Object _) {
          // The book details action remains available if local metadata fails.
        },
      ),
    );
  }

  bool _canResume(Book book, ChapterActivity event) =>
      event.available ||
      widget.history &&
          _canResumeIllustration(book, widget.library, _downloads, _security);

  void _queueChanged(DownloadQueue queue) {
    if (!mounted || _queued.isEmpty) return;
    final before = _queued.length;
    final running = {
      for (final job in queue.jobs)
        if (job.state == DownloadState.queued) job.bookId: job,
    };
    _queued.removeWhere(
      (row) => queue.issue != null || !running.containsKey(row.$1),
    );
    _trackedJobs.removeWhere((id, _) => !running.containsKey(id));
    final pending = queue.pending;
    if (pending != null && queue.issue == null) {
      final changed = <int>[];
      for (final id in _trackedJobs.keys) {
        final previous = _trackedJobs[id]!.$1;
        final job = running[id]!;
        if (previous.completed == job.completed &&
            previous.total == job.total) {
          continue;
        }
        _trackedJobs[id] = (job, queue.revision);
        changed.add(id);
      }
      if (changed.isNotEmpty) {
        unawaited(_checkPending(pending, changed, queue.revision));
      }
    }
    if (_queued.length == before) return;
    if (_queued.isEmpty) _stopWatching();
    if (queue.issue case final issue?) {
      notify(context, context.l10n.queueIssue(issue));
    }
    setState(() {});
    // A shell refresh would invalidate the rest of this multi-book operation.
    if (!_busy) widget.onChanged();
  }

  // A checkpoint or exclusion can retire one row while the same book is
  // still running. Read only the changed books, one at a time. A later
  // change to that job or a new subscription supersedes the pending read.
  Future<void> _checkPending(
    PendingDownloadIndex pending,
    List<int> changed,
    int revision,
  ) async {
    final subscription = _changes;
    final retired = <(int, int)>{};
    for (final id in changed) {
      if (!mounted || subscription != _changes) return;
      if (_trackedJobs[id]?.$2 != revision) continue;
      try {
        final remaining = await pending.pendingChapters(id);
        if (!mounted || subscription != _changes) return;
        retired.addAll(
          _queued.where((row) => row.$1 == id && !remaining.contains(row.$2)),
        );
      } catch (_) {
        // A failed projection is not evidence that the chapter completed.
      }
    }
    if (!mounted || subscription != _changes) return;
    retired.removeWhere((row) => _trackedJobs[row.$1]?.$2 != revision);
    if (retired.isEmpty) return;
    setState(() => _queued.removeAll(retired));
    final books = {for (final row in _queued) row.$1};
    _trackedJobs.removeWhere((id, _) => !books.contains(id));
    if (_queued.isEmpty) _stopWatching();
    if (!_busy) widget.onChanged();
  }

  void _changeSelection(VoidCallback edit) {
    _cancelUpdatePrompt?.call();
    final before = _selecting;
    _selectionEpoch++;
    setState(edit);
    if (before != _selecting) widget.onSelectionChanged?.call(_selecting);
  }

  void _clearSelection() {
    if (!_selecting) return;
    _changeSelection(() {
      _selected.clear();
      _pickingHistory = false;
    });
  }

  int _selectionEpoch = 0;

  void _toggleSelection((int, int) row) {
    if (_busy ||
        !_actionCurrent(generation) ||
        !_byKey.containsKey(row) ||
        (widget.history && !_pickingHistory)) {
      return;
    }
    if (_selected.isEmpty) triggerHaptic(context);
    _changeSelection(() {
      if (!_selected.add(row)) _selected.remove(row);
    });
  }

  List<(int, int)> _visibleKeys(Map<int, Book> books) => [
    for (final event in items)
      if (books.containsKey(event.bookId)) (event.bookId, event.index),
  ];

  void _selectAll(Map<int, Book> books) {
    if (_busy || loading || !_actionCurrent(generation) || !_selecting) return;
    _changeSelection(() => _selected.addAll(_visibleKeys(books)));
  }

  void _invertSelection(Map<int, Book> books) {
    if (_busy || loading || !_actionCurrent(generation) || !_selecting) return;
    final keys = _visibleKeys(books);
    _changeSelection(() {
      final next = <(int, int)>{
        for (final key in keys)
          if (!_selected.contains(key)) key,
      };
      _selected
        ..clear()
        ..addAll(next);
    });
  }

  void _selectBetween(Map<int, Book> books) {
    if (_busy ||
        loading ||
        !_actionCurrent(generation) ||
        _selected.length < 2) {
      return;
    }
    int first = -1;
    int last = -1;
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (!_selected.contains((item.bookId, item.index))) continue;
      if (first < 0) first = i;
      last = i;
    }
    if (first < 0 || last <= first) return;
    _changeSelection(() {
      for (var i = first; i <= last; i++) {
        final item = items[i];
        if (books.containsKey(item.bookId)) {
          _selected.add((item.bookId, item.index));
        }
      }
    });
  }

  // A queued book can contain other chapters, or have completed some of
  // this request before the worker returned. Only mark matching ordinals.
  Future<int> _trackDownload(
    DownloadQueue queue,
    DownloadJob job,
    List<int> requested,
    bool Function() current,
  ) async {
    final bookId = job.bookId;
    final revision = queue.revision;
    final pending = queue.pending;
    Set<int>? remaining;
    if (pending != null) {
      try {
        remaining = await pending.pendingChapters(bookId);
      } catch (_) {
        // The add succeeded. A missing projection is not a failed write.
        return 0;
      }
    }
    if (!current() || queue.revision != revision || queue.issue != null) {
      return 0;
    }
    // A cancelled job can be replaced between polls with identical counts.
    // This read covers every pending chapter of the book, including prior taps.
    final before = _queued.length;
    if (remaining case final chapters?) {
      _queued.removeWhere(
        (row) => row.$1 == bookId && !chapters.contains(row.$2),
      );
    }
    final retired = _queued.length != before;
    var count = 0;
    for (final index in requested) {
      if (remaining != null && !remaining.contains(index)) continue;
      if (_queued.add((bookId, index))) count++;
    }
    if (count > 0) {
      if (pending != null) _trackedJobs[bookId] = (job, revision);
      _changes ??= queue.changes.listen((_) => _queueChanged(queue));
      if (retired && !_busy) widget.onChanged();
    } else if (retired && !_queued.any((row) => row.$1 == bookId)) {
      _trackedJobs.remove(bookId);
      if (_queued.isEmpty) _stopWatching();
    }
    return count;
  }

  bool _canQueueUpdates(DownloadQueue queue, Iterable<(int, int)> rows) {
    if (!queue.reviewsChapters &&
        widget.library is! ActivityWindowRepository &&
        _updates.isEmpty) {
      return true;
    }
    if (queue.reviewsChapters &&
        rows.every((key) => _updates[key]?.revision.isNotEmpty == true)) {
      return true;
    }
    notify(context, context.l10n.workflowUpdateReviewRequired);
    return false;
  }

  Future<void> _queueUpdates(
    SourceLibrary service,
    Book book,
    List<int> indices,
  ) {
    if (!service.queue.reviewsChapters) return service.download(book, indices);
    // The generation and displayed rows are rechecked after the mapping read.
    // Keep the original order and never shrink a partially reviewed group.
    return service.queue.addReviewedUpdates([
      for (final index in indices) _updates[(book.id, index)]!,
    ]);
  }

  Future<void> _download(Book book, ChapterActivity event) async {
    final service = _downloads;
    final row = (book.id, event.index);
    final ticket = generation;
    if (service == null ||
        service.library != widget.library ||
        _busy ||
        widget.history ||
        _selecting ||
        event.available ||
        book.id != event.bookId ||
        !_actionCurrent(ticket) ||
        !_sameRow(event) ||
        _queued.contains(row) ||
        !_canQueueUpdates(service.queue, [row]) ||
        !_adding.add(row)) {
      return;
    }
    bool current() =>
        _actionCurrent(ticket) &&
        identical(service, _downloads) &&
        _sameRow(event);
    setState(() {});
    try {
      // A migrated book can have gaps in its source mapping. Look up only on tap.
      final mapped = await service.mappedChapters(book.id, [event.index]);
      if (!mounted || !current() || _selecting || _busy) return;
      if (!mapped.contains(event.index)) {
        notify(context, context.l10n.downloadUnavailable);
        return;
      }
      await _queueUpdates(service, book, [event.index]);
      if (!mounted || !current()) return;
      final queue = service.queue;
      final job = queue.jobs.where((job) => job.bookId == book.id).firstOrNull;
      if (queue.issue case final issue?) {
        notify(context, context.l10n.queueIssue(issue));
      } else if (job != null && job.state == DownloadState.queued) {
        final count = await _trackDownload(queue, job, [event.index], current);
        if (!mounted || !current()) return;
        if (count > 0) {
          notify(context, context.l10n.downloadQueuedChapters(count));
          return;
        }
      } else if (job?.failure case final failure?) {
        notify(context, context.l10n.failure(failure));
      } else if (job?.state == DownloadState.paused) {
        notify(context, context.l10n.activityPausedBooks);
      } else if (job?.state == DownloadState.failed) {
        notify(context, context.l10n.downloadUnavailable);
      }
      if (!_selecting && !_busy) widget.onChanged();
    } catch (error) {
      if (!mounted || !current()) return;
      notify(context, context.l10n.problem(error));
      if (error is DownloadException && error.issue == DownloadIssue.stale) {
        await _load(reset: true);
      }
    } finally {
      if (mounted) setState(() => _adding.remove(row));
    }
  }

  Future<void> _loadCategories() async {
    if (widget.history || _sealed) return;
    final ticket = ++_categoriesGeneration;
    try {
      final loaded = await widget.library.collections();
      if (!mounted || ticket != _categoriesGeneration || widget.history) return;
      final missingSelected =
          _filter.kind == ActivityFilterKind.category &&
          !loaded.any((c) => c.id == _filter.categoryId);
      final previous = _categories
          .where((c) => c.id == _filter.categoryId)
          .firstOrNull;
      final changed =
          previous != null &&
          !loaded.any((c) => c.id == previous.id && c.name == previous.name);
      if ((missingSelected || changed) && _selecting) {
        _clearSelection();
        notify(context, context.l10n.bookFlowActivityChanged);
      }
      setState(() {
        _categories = loaded;
        if (missingSelected) {
          _beforeSearch = null;
          widget.scrollMemory?.clear();
          _filter = const ActivityFilter.all();
          _clearPage();
        }
      });
      if (missingSelected) {
        await _load(reset: true);
      }
    } catch (_) {
      // Keep the last known category list so Updates stays usable.
    }
  }

  // Traverse the feed only when applying an action. Selection insertion order
  // can differ from display order after Invert, Select All or manual taps.
  Iterable<ChapterActivity> get _selectedInDisplayOrder =>
      items.where((event) => _selected.contains((event.bookId, event.index)));

  Future<void> _downloadBatch(
    Iterable<ChapterActivity> targets,
    Map<int, Book> books,
  ) async {
    final service = _downloads;
    final ticket = generation;
    if (service == null ||
        service.library != widget.library ||
        _busy ||
        widget.history ||
        !_actionCurrent(ticket)) {
      return;
    }
    final grouped = <int, List<ChapterActivity>>{};
    final rows = <(int, int)>{};
    for (final event in targets) {
      if (event.available ||
          !books.containsKey(event.bookId) ||
          !_sameRow(event)) {
        continue;
      }
      final row = (event.bookId, event.index);
      if (_selecting && !_selected.contains(row)) continue;
      if (_queued.contains(row) || _adding.contains(row) || !rows.add(row)) {
        continue;
      }
      grouped.putIfAbsent(event.bookId, () => []).add(event);
    }
    if (grouped.isEmpty || !_canQueueUpdates(service.queue, rows)) return;
    if (grouped.values.any((group) => group.length > _updateSelectionLimit)) {
      notify(context, context.l10n.workflowUpdateSelectionLimit);
      return;
    }
    final selection = _selectionEpoch;
    bool current() =>
        _actionCurrent(ticket) &&
        selection == _selectionEpoch &&
        identical(service, _downloads);
    final retry = <(int, int)>{};
    setState(() {
      _busy = true;
      _adding.addAll(rows);
    });
    var queuedCount = 0;
    var unavailable = 0;
    var paused = false;
    Object? firstFailure;
    try {
      for (final entry in grouped.entries) {
        if (!mounted || !current()) return;
        final book = books[entry.key];
        if (book == null || !entry.value.every(_sameRow)) return;
        var attempted = entry.value;
        try {
          final linked = await service.mappedChapters(
            entry.key,
            entry.value.map((event) => event.index),
          );
          if (!mounted || !current() || !entry.value.every(_sameRow)) return;
          attempted = [
            for (final event in entry.value)
              if (linked.contains(event.index)) event,
          ];
          final mapped = [for (final event in attempted) event.index];
          unavailable += entry.value.length - mapped.length;
          if (mapped.isEmpty) continue;
          await _queueUpdates(service, book, mapped);
          if (!mounted || !current() || !attempted.every(_sameRow)) return;
          final queue = service.queue;
          final job = queue.jobs
              .where((job) => job.bookId == entry.key)
              .firstOrNull;
          if (queue.issue case final issue?) {
            throw DownloadException(issue);
          } else if (job != null && job.state == DownloadState.queued) {
            queuedCount += await _trackDownload(
              queue,
              job,
              mapped,
              () => current() && attempted.every(_sameRow),
            );
          } else if (job?.state == DownloadState.paused) {
            paused = true;
          } else if (job?.state == DownloadState.failed) {
            firstFailure ??= job?.failure ?? DownloadFailure.unavailable;
            retry.addAll(mapped.map((index) => (entry.key, index)));
          }
        } catch (error) {
          if (error is DownloadException &&
              error.issue == DownloadIssue.stale) {
            firstFailure = error;
            break;
          }
          if (error is DownloadException &&
              error.issue == DownloadIssue.paused) {
            paused = true;
          } else {
            firstFailure ??= error;
            retry.addAll(attempted.map((event) => (event.bookId, event.index)));
          }
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _adding.removeAll(rows);
          _busy = false;
        });
      }
    }
    if (!mounted || !current()) return;
    if (firstFailure case DownloadException(issue: DownloadIssue.stale)) {
      _clearSelection();
      final s = context.l10n;
      notify(
        context,
        [
          if (queuedCount > 0) s.downloadQueuedChapters(queuedCount),
          s.problem(firstFailure),
        ].join('\n'),
      );
      await _load(reset: true);
      return;
    }
    if (retry.isNotEmpty) {
      retry.retainAll({
        for (final group in grouped.values)
          for (final event in group)
            if (_sameRow(event)) (event.bookId, event.index),
      });
    }
    if (retry.isNotEmpty) {
      _changeSelection(() {
        _selected
          ..clear()
          ..addAll(retry);
      });
    } else {
      if (_selecting) _clearSelection();
      widget.onChanged();
    }
    final s = context.l10n;
    final messages = [
      if (queuedCount > 0) s.downloadQueuedChapters(queuedCount),
      if (firstFailure is DownloadFailure)
        s.failure(firstFailure)
      else if (firstFailure != null)
        s.problem(firstFailure),
      if (unavailable > 0) s.downloadUnavailable,
      if (paused) s.activityPausedBooks,
    ];
    if (messages.isNotEmpty) notify(context, messages.join('\n'));
  }

  Future<void> _changeSelected({
    bool? read,
    bool? bookmarked,
    ChapterActivity? single,
  }) async {
    if (_busy ||
        !_actionCurrent(generation) ||
        widget.history ||
        (single != null && (_selecting || !_sameRow(single)))) {
      return;
    }
    if (single == null && _selected.isEmpty) return;
    final targets = single == null
        ? _selected
        : {(single.bookId, single.index)};
    final library = widget.library;
    final ticket = generation;
    final entries = [for (final key in targets) ?_updates[key]];
    if (targets.length > _updateSelectionLimit) {
      notify(context, context.l10n.workflowUpdateSelectionLimit);
      return;
    }
    if (library is ActivityWindowRepository &&
        entries.length != targets.length) {
      notify(context, context.l10n.workflowUpdateReviewRequired);
      return;
    }
    var wroteGroup = false;
    setState(() => _busy = true);
    try {
      if (library is ActivityWindowRepository) {
        await (library as ActivityWindowRepository).changeReviewedUpdates(
          entries,
          read: read,
          bookmarked: bookmarked,
        );
      } else if (single != null && read != null) {
        await library.markRead(single.bookId, single.index, read);
      } else {
        final grouped = <int, List<int>>{};
        for (final event in _selectedInDisplayOrder) {
          grouped.putIfAbsent(event.bookId, () => []).add(event.index);
        }
        for (final entry in grouped.entries) {
          await library.changeChapters(
            entry.key,
            entry.value,
            read: read,
            bookmarked: bookmarked,
          );
          wroteGroup = true;
          if (!_actionCurrent(ticket)) return;
        }
      }
      if (!mounted || !_actionCurrent(ticket)) return;
      _clearSelection();
      final s = context.l10n;
      notify(
        context,
        bookmarked == false
            ? s.activityBookmarksRemoved
            : bookmarked == true
            ? s.bookmarked
            : read == true
            ? s.shelfMarkedRead
            : s.shelfMarkedUnread,
      );
      await _publishChange();
    } on UpdateSelectionIssue {
      if (mounted && ticket == generation) {
        _clearSelection();
        notify(context, context.l10n.workflowUpdateSelectionChanged);
        await _load(reset: true);
      }
    } catch (_) {
      if (mounted && ticket == generation) {
        notify(context, context.l10n.activityChapterFailed);
        // Legacy hosts commit each book separately. A later failure must
        // not leave already-applied rows selected for another write.
        if (wroteGroup) {
          _clearSelection();
          await _publishChange();
        }
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirmUpdateDismissal(int count) async {
    ModalRoute<dynamic>? dialog;
    var cancelled = false;
    void cancel() {
      cancelled = true;
      final route = dialog;
      dialog = null;
      if (route == null) return;
      scheduleMicrotask(() {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
    }

    _cancelUpdatePrompt = cancel;
    final lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state == AppLifecycleState.detached) cancel();
      },
    );
    try {
      final s = context.l10n;
      final confirmed = await confirmReaderAction(
        context,
        s.activityDismissUpdates,
        s.activityDismissUpdatesDetail(s.formatNumber(count)),
        onRoute: (route) {
          dialog = route;
          if (cancelled) cancel();
        },
      );
      return confirmed && !cancelled;
    } finally {
      lifecycle.dispose();
      _cancelUpdatePrompt = null;
    }
  }

  Future<void> _dismissSelectedUpdates() async {
    if (_busy || widget.history || _selected.isEmpty) return;
    final ticket = generation;
    final epoch = _selectionEpoch;
    final library = widget.library;
    final filter = _activeFilter();
    final session = _session;
    bool current() =>
        _actionCurrent(ticket) &&
        !loading &&
        !widget.history &&
        identical(library, widget.library) &&
        session == _session &&
        epoch == _selectionEpoch &&
        _loadedFilter == filter &&
        _activeFilter() == filter &&
        _searchController.text.trim() == _appliedSearch;
    bool foreground() {
      final state = WidgetsBinding.instance.lifecycleState;
      return (state == null || state == AppLifecycleState.resumed) &&
          TickerMode.valuesOf(context).enabled;
    }

    if (!current() || !foreground()) return;
    final s = context.l10n;
    if (_selected.length > _updateSelectionLimit) {
      notify(context, s.workflowUpdateSelectionLimit);
      return;
    }
    if (library is! UpdateDismissalRepository) {
      notify(context, s.workflowUpdateReviewRequired);
      return;
    }
    final entries = <ReviewedUpdate>[];
    for (final key in _selected) {
      final entry = _updates[key];
      if (entry == null || entry.revision.isEmpty) {
        notify(context, s.workflowUpdateReviewRequired);
        return;
      }
      if (!_byKey.containsKey(key) || !_books.containsKey(key.$1)) {
        await _reloadAfterDismissal(removed: false);
        return;
      }
      entries.add(entry);
    }
    setState(() => _busy = true);
    try {
      if (!await _confirmUpdateDismissal(entries.length) ||
          !current() ||
          !foreground() ||
          entries.length != _selected.length) {
        return;
      }
      for (final entry in entries) {
        final key = (entry.bookId, entry.index);
        if (!_selected.contains(key) ||
            _updates[key] != entry ||
            !_byKey.containsKey(key) ||
            !_books.containsKey(entry.bookId)) {
          return;
        }
      }
      try {
        await (library as UpdateDismissalRepository).dismissReviewedUpdates(
          entries,
        );
      } catch (error) {
        if (!mounted || !current()) return;
        if (error == UpdateSelectionIssue.stale) {
          await _reloadAfterDismissal(removed: false);
        } else {
          notify(
            context,
            error == UpdateSelectionIssue.upgrade
                ? context.l10n.workflowUpdateReviewRequired
                : context.l10n.activityDismissUpdatesFailed,
          );
        }
        return;
      }
      if (current()) await _reloadAfterDismissal(removed: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reloadAfterDismissal({required bool removed}) async {
    final scroll = _scroll;
    _ActivityPosition? position;
    if (_canRemember && scroll != null && scroll.hasClients) {
      position = _position(scroll.offset);
      // Removing earlier rows shifts the first visible chapter's page offset.
      final first = _firstVisibleOffset();
      if (removed && first > _start) {
        final skipped = _selected
            .where((key) => (_byKey[key]?.offset ?? first) < first)
            .length;
        if (skipped > 0) {
          position = (start: first - skipped, count: pageSize, pixels: 0.0);
        }
      }
    }
    _beforeSearch = null;
    widget.scrollMemory?.clear();
    _clearSelection();
    if (removed) {
      await _publishChange(afterDismissal: position);
    } else {
      notify(context, context.l10n.workflowUpdateSelectionChanged);
      if (position != null) {
        await _restorePosition(position);
      } else {
        await _load(reset: true);
      }
    }
  }

  Future<void> _publishChange({_ActivityPosition? afterDismissal}) async {
    final owner = generation;
    _dismissalPosition = afterDismissal;
    try {
      widget.onChanged();
      // The shell normally starts the new query in didUpdateWidget. An embedded
      // activity list can also be hosted without a revision-driven parent.
      await WidgetsBinding.instance.endOfFrame;
    } finally {
      _dismissalPosition = null;
    }
    if (!mounted || owner != generation) return;
    if (afterDismissal != null && _canRemember) {
      await _restorePosition(afterDismissal);
    } else {
      await _load(reset: true);
    }
  }

  Future<void> _clearAll() async {
    if (_busy ||
        _searching ||
        _selecting ||
        loading ||
        (items.isEmpty && _mediaVisitGeneration != generation) ||
        !_actionCurrent(generation)) {
      return;
    }
    final ticket = generation;
    final session = _session;
    final history = widget.history;
    final library = widget.library;
    bool current() =>
        _actionCurrent(ticket) &&
        session == _session &&
        widget.history == history &&
        identical(widget.library, library) &&
        !_searching &&
        !_selecting &&
        SecurityScope.maybeOf(context)?.sealed != true;
    final reviewed = library is ActivityWindowRepository
        ? library as ActivityWindowRepository
        : null;
    setState(() => _busy = true);
    try {
      final preview = await reviewed?.previewActivityClear(history: history);
      if (!mounted || !current()) return;
      if (preview?.count == 0) {
        await _load(reset: true);
        return;
      }
      final s = context.l10n;
      final String detail;
      if (preview != null) {
        final count = s.formatNumber(preview.count);
        detail = history
            ? s.activityReviewedHistory(count)
            : s.activityReviewedUpdates(count);
      } else if (history) {
        detail = _dateFilter != _HistoryDateFilter.allTime
            ? s.activityClearAllFiltered
            : s.activityClearDetail;
      } else {
        detail = _filter.kind == ActivityFilterKind.all
            ? s.activityClearUpdatesDetail
            : s.activityClearAllCategories;
      }
      final yes = await confirmReaderAction(
        context,
        history
            ? s.activityClearTitle
            : _clearUpdatesLabel(s, confirmation: true),
        detail,
        action: s.clear,
      );
      if (!yes || !current()) return;
      if (reviewed != null && preview != null) {
        await reviewed.clearActivityReviewed(preview);
      } else if (history) {
        await library.clearHistory();
      } else {
        await library.clearUpdates();
      }
      if (current()) await _publishChange();
    } catch (error) {
      if (!mounted || !current()) return;
      final s = context.l10n;
      notify(context, switch (error) {
        ActivityClearIssue.stale => s.activityClearStale,
        ActivityClearIssue.upgrade => s.activityClearUpgrade,
        _ => history ? s.activityFailed : s.activityUpdatesClearFailed,
      });
      if (error == ActivityClearIssue.stale) await _load(reset: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _clearUpdatesLabel(AppStrings s, {bool confirmation = false}) {
    if (_dateFilter != _HistoryDateFilter.allTime ||
        _filter.kind != ActivityFilterKind.all) {
      return s.bookFlowClearEntireFeed;
    }
    return confirmation ? s.activityClearUpdatesTitle : s.activityClearUpdates;
  }

  void _selectFilter(ActivityFilter next) {
    if (_busy ||
        _selecting ||
        _sealed ||
        next == _filter ||
        (next.kind == ActivityFilterKind.category &&
            !_categories.any((c) => c.id == next.categoryId))) {
      return;
    }
    _filter = next;
    _restartFilteredList();
  }

  void _restartFilteredList() {
    final submitted =
        !widget.history &&
        _searching &&
        _appliedSearch.isNotEmpty &&
        widget.scrollMemory?._saved?.filter.search == _appliedSearch;
    widget.scrollMemory?.clear();
    _beforeSearch = null;
    if (!widget.history) _clearPage();
    _restartList();
    if (submitted) _rememberSubmitted(0);
  }

  void _setSearching(bool value) {
    if (_searching == value) return;
    setState(() => _searching = value);
    widget.onSearchingChanged?.call(value);
  }

  void openSearch() {
    if (_busy || _selecting || _sealed) return;
    if (_searching) {
      _searchFocus.requestFocus();
      _searchController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _searchController.text.length,
      );
    } else {
      _setSearching(true);
    }
  }

  void _onSearchChanged(String value) {
    if (!_searching || _selecting || _busy || _sealed) return;
    if (value.trim() != _appliedSearch) widget.scrollMemory?.clear();
    final pending = _searchDebounce?.isActive == true;
    _searchDebounce?.cancel();
    if (value.trim() == _appliedSearch) {
      if (pending) setState(() {});
      return;
    }
    if (!pending) setState(() {});
    _searchDebounce = Timer(const Duration(milliseconds: 180), () {
      if (!mounted || !_searching || _selecting) return;
      _applySearchNow(value);
    });
  }

  void _restartList() {
    if (_scroll?.hasClients == true && _scroll!.offset != 0) _scroll!.jumpTo(0);
    unawaited(_load(reset: true));
  }

  void _rememberSubmitted(double pixels, {_ActivityPosition? position}) {
    final memory = widget.scrollMemory;
    final prefs = _prefs;
    if (memory == null ||
        prefs == null ||
        prefs.incognito ||
        !_canRemember ||
        _security?.sealed == true ||
        _security?.coverSession != _session ||
        _invalidSearch ||
        _appliedSearch.isEmpty ||
        !_searching) {
      return;
    }
    memory.clear();
    memory._saved = (
      position:
          position ??
          (_replacing
              ? (start: 0, count: pageSize, pixels: 0.0)
              : _position(pixels)),
      revision: widget.revision,
      session: _session,
      history: widget.history,
      filter: _activeFilter(),
      dateFilter: _dateFilter,
      range: _dateRange,
    );
    memory._watch(prefs, _security, widget.library);
  }

  void _submitSearch(String value) {
    if (!_searching || _busy || _selecting || _sealed) return;
    final same = value.trim() == _appliedSearch;
    _applySearchNow(value);
    final scroll = _scroll;
    _rememberSubmitted(
      same && scroll != null && scroll.hasClients
          ? scroll.offset.clamp(0.0, scroll.position.maxScrollExtent).toDouble()
          : 0.0,
    );
  }

  void _applySearchNow(String value) {
    if (_busy || _selecting || _sealed) return;
    _searchDebounce?.cancel();
    final normalized = value.trim();
    if (normalized == _appliedSearch) {
      setState(() {});
      return;
    }
    final scroll = _scroll;
    if (_appliedSearch.isEmpty &&
        _canRemember &&
        !_replacing &&
        scroll != null &&
        scroll.hasClients &&
        (scroll.offset > 0 || _start > 0)) {
      _beforeSearch = (
        position: _position(scroll.offset),
        revision: widget.revision,
        session: _session,
        filter: _activeFilter(),
      );
    }
    _appliedSearch = normalized;
    // The Rust limit is in UTF-8 bytes. Keep pasted text editable without
    // issuing a failing query or acting on results from the previous search.
    _invalidSearch =
        normalized.contains('\u0000') ||
        normalized.length > 256 ||
        utf8.encode(normalized).length > 256;
    final saved = _beforeSearch;
    if (normalized.isEmpty) _beforeSearch = null;
    if (normalized.isEmpty &&
        saved != null &&
        _canRemember &&
        saved.filter == _activeFilter() &&
        saved.revision == widget.revision &&
        saved.session == _session) {
      unawaited(_restorePosition(saved.position));
    } else {
      _restartList();
    }
  }

  Future<void> _restorePosition(
    _ActivityPosition position, {
    _ActivityOffsets anchors = const {},
  }) async {
    final session = _session;
    final filter = _activeFilter();
    final revision = widget.revision;
    final intent = _scrollIntent;
    final load = _load(
      reset: true,
      count: position.count,
      start: position.start,
    );
    final ticket = generation;
    _restoring = (ticket: ticket, position: position, anchors: anchors);
    try {
      await load;
      if (!mounted || failed || ticket != generation) return;
      // The first layout of a deep replacement can still be at the old
      // absolute offset. Allow one layout at the bounded window's origin.
      for (var pass = 0; pass < 2; pass++) {
        await WidgetsBinding.instance.endOfFrame;
        final scroll = _scroll;
        if (!mounted ||
            !_canRemember ||
            session != _session ||
            _security?.sealed == true ||
            _security?.coverSession != session ||
            _prefs?.incognito == true ||
            intent != _scrollIntent ||
            filter != _activeFilter() ||
            revision != widget.revision ||
            _searchDebounce?.isActive == true ||
            ticket != generation ||
            scroll == null ||
            !scroll.hasClients ||
            scroll.position.isScrollingNotifier.value) {
          return;
        }
        final delta = anchors.isEmpty ? null : _anchors.correction(anchors);
        final target = delta == null ? position.pixels : scroll.offset + delta;
        final offset = target
            .clamp(0.0, scroll.position.maxScrollExtent)
            .toDouble();
        if ((offset - scroll.offset).abs() < .5) return;
        scroll.jumpTo(offset);
        if (delta != null || anchors.isEmpty) return;
      }
    } finally {
      if (_restoring?.ticket == ticket) _restoring = null;
    }
  }

  void _clearSearchText() {
    if (_busy || _selecting || _sealed) return;
    widget.scrollMemory?.clear();
    _searchDebounce?.cancel();
    _searchController.clear();
    _applySearchNow('');
  }

  void _closeSearch() {
    if (_busy || _selecting || _sealed) return;
    _setSearching(false);
    _clearSearchText();
  }

  Future<void> _selectDateFilter(_HistoryDateFilter next) async {
    if (_busy || _selecting || _sealed) return;
    DateTimeRange? range;
    if (next == _HistoryDateFilter.custom) {
      final owner = generation;
      final session = _session;
      final now = DateTime.now();
      final previous = _dateRange;
      range = await showDateRangePicker(
        context: context,
        firstDate: DateTime(1970),
        lastDate: now,
        initialDateRange: previous != null && !previous.end.isAfter(now)
            ? previous
            : null,
        helpText: context.l10n.activityDateRange,
      );
      if (range == null ||
          !_actionCurrent(owner) ||
          session != _session ||
          _busy ||
          _selecting) {
        return;
      }
    }
    if (next == _dateFilter && range == _dateRange) return;
    _dateRange = range;
    _dateFilter = next;
    _restartFilteredList();
  }

  void _resetHistoryFilters() {
    if (_busy || _selecting || _sealed || !widget.history) return;
    widget.scrollMemory?.clear();
    _beforeSearch = null;
    _searchDebounce?.cancel();
    _searchController.clear();
    _appliedSearch = '';
    _invalidSearch = false;
    _dateFilter = _HistoryDateFilter.allTime;
    _dateRange = null;
    _setSearching(false);
    _restartList();
  }

  String _dateRangeLabel(BuildContext context) {
    final range = _dateRange;
    if (range == null) return context.l10n.activityDateRange;
    final dates = MaterialLocalizations.of(context);
    final first = dates.formatCompactDate(range.start);
    if (range.start == range.end) return first;
    return context.l10n.activityDateSpan(
      first,
      dates.formatCompactDate(range.end),
    );
  }

  Future<void> _toggleGroupByNovel() async {
    if (!widget.history || _busy || _selecting || _sealed) return;
    widget.scrollMemory?.clear();
    final next = !_groupByNovel;
    _beforeSearch = null;
    _groupByNovel = next;
    _restartList();
    final prefs = _prefs;
    if (prefs != null) {
      try {
        await prefs.saveGroupHistoryByNovel(next);
      } catch (_) {
        if (mounted) notify(context, context.l10n.activityFailed);
      }
    }
  }

  ({double? since, double? until}) _dateBounds(_HistoryDateFilter filter) {
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    final range = _dateRange;
    return switch (filter) {
      _HistoryDateFilter.custom when range != null => (
        since:
            range.start.millisecondsSinceEpoch.clamp(0, 8640000000000000) /
            1000,
        // A local calendar day may have 23 or 25 hours. The end is exclusive.
        until:
            DateTime(
              range.end.year,
              range.end.month,
              range.end.day + 1,
            ).millisecondsSinceEpoch /
            1000,
      ),
      _HistoryDateFilter.custom ||
      _HistoryDateFilter.allTime => (since: null, until: null),
      _HistoryDateFilter.today => (
        since: todayStart.millisecondsSinceEpoch / 1000,
        until: null,
      ),
      _HistoryDateFilter.yesterday => (
        since:
            DateTime(now.year, now.month, now.day - 1).millisecondsSinceEpoch /
            1000,
        until: todayStart.millisecondsSinceEpoch / 1000,
      ),
      _HistoryDateFilter.past7Days => (
        since:
            DateTime(now.year, now.month, now.day - 6).millisecondsSinceEpoch /
            1000,
        until: null,
      ),
    };
  }

  ActivityFilter _activeFilter() {
    final query = _appliedSearch.isEmpty ? null : _appliedSearch;
    if (!widget.history &&
        query == null &&
        _dateFilter == _HistoryDateFilter.allTime) {
      return _filter;
    }
    final bounds = _dateBounds(_dateFilter);
    if (!widget.history) {
      return ActivityFilter.updates(
        _filter,
        search: query,
        since: bounds.since,
        until: bounds.until,
      );
    }
    return ActivityFilter.history(
      search: query,
      groupByNovel: _groupByNovel,
      since: bounds.since,
      until: bounds.until,
    );
  }

  Future<void> _load({
    bool reset = false,
    int count = pageSize,
    int start = 0,
  }) async {
    if (_sealed) return;
    if (!reset && (loading || !more)) return;
    if (reset) _cancelUpdatePrompt?.call();
    final filter = _activeFilter();
    // Relative dates may roll over while the page is open. Never append
    // results for a new date interval to yesterday's visits.
    if (!reset && _loadedFilter != null && _loadedFilter != filter) {
      return _load(reset: true);
    }
    final ticket = reset ? ++generation : generation;
    if (_invalidSearch) {
      setState(() {
        _clearPage();
        failed = loading = more = _replacing = false;
      });
      return;
    }
    setState(() {
      _replacing = reset;
      loading = true;
      failed = false;
    });
    try {
      final window = await widget.library.readActivityWindow(
        history: widget.history,
        offset: reset ? start : _offset,
        limit: count,
        current: () => mounted && ticket == generation,
        filter: filter,
        supplied: widget.books,
        known: reset ? const {} : _books,
      );
      if (!mounted || ticket != generation || window == null) return;
      if (!widget.history && filter != _activeFilter()) {
        await _load(reset: true);
        return;
      }
      if (reset && start > 0 && window.events.isEmpty) {
        widget.scrollMemory?.clear();
        await _load(reset: true);
        return;
      }
      final wasSelecting = _selecting;
      final selectedBefore = reset && _selected.isNotEmpty
          ? {
              for (final key in _selected)
                key: (event: _byKey[key]?.event, update: _updates[key]),
            }
          : null;
      final sameScope = _loadedFilter == filter;
      setState(() {
        if (reset) {
          _clearPage();
          _start = _offset = start;
        }
        _loadedFilter = filter;
        for (final book in window.books) {
          _books[book.id] = book;
        }
        // An overlapping pagination window must not silently replace the
        // version the reader selected on a previous page.
        for (final item in window.updates) {
          final key = (item.bookId, item.index);
          if (!_byKey.containsKey(key)) _updates[key] = item;
        }
        _appendPage(window.events);
        if (selectedBefore != null) {
          _selected.removeWhere((key) {
            final before = selectedBefore[key];
            return !sameScope ||
                before == null ||
                before.event == null ||
                before.event != _byKey[key]?.event ||
                before.update != _updates[key];
          });
        }
        if (reset &&
            (!sameScope ||
                items.isEmpty ||
                (selectedBefore != null && _selected.isEmpty))) {
          _pickingHistory = false;
        }
        more = window.hasNextPage;
      });
      if (wasSelecting && !_selecting) widget.onSelectionChanged?.call(false);
      if (selectedBefore != null &&
          _selected.length < selectedBefore.length &&
          _security?.sealed != true &&
          ModalRoute.isCurrentOf(context) != false) {
        notify(context, context.l10n.bookFlowActivityChanged);
      }
    } catch (_) {
      if (mounted && ticket == generation) {
        if (reset && _selecting) _clearSelection();
        setState(() {
          // A failed refresh must retry offset zero. A failed append keeps its page.
          if (reset) _clearPage();
          failed = true;
        });
      }
    } finally {
      if (mounted && ticket == generation) {
        setState(() {
          _replacing = false;
          loading = false;
        });
      }
    }
  }

  Future<void> _deleteSelectedHistory() async {
    if (_selected.isEmpty ||
        _selected.length > 5000 ||
        loading ||
        !_pickingHistory ||
        !_actionCurrent(generation)) {
      return;
    }
    final events = <ChapterActivity>[];
    for (final key in _selected) {
      final event = _byKey[key]?.event;
      if (event == null || !_books.containsKey(event.bookId)) return;
      events.add(event);
    }
    final library = widget.library;
    if (_busy || library is! HistorySelectionRepository || events.isEmpty) {
      return;
    }
    final ticket = generation;
    final byBook = _groupByNovel;
    final session = _session;
    final s = context.l10n;
    final confirmed = await confirmReaderAction(
      context,
      s.activityDeleteSelected,
      byBook ? s.activityDeleteBooksDetail : s.activityDeleteVisitsDetail,
      action: s.clear,
    );
    if (!mounted ||
        !confirmed ||
        session != _session ||
        SecurityScope.maybeOf(context)?.sealed == true ||
        events.length != _selected.length ||
        events.any(
          (e) => !_sameRow(e) || !_selected.contains((e.bookId, e.index)),
        ) ||
        !_actionCurrent(ticket) ||
        !_pickingHistory ||
        _busy ||
        byBook != _groupByNovel) {
      return;
    }
    setState(() => _busy = true);
    try {
      await (library as HistorySelectionRepository).removeHistorySelected(
        events,
        byBook: byBook,
      );
      if (!_actionCurrent(ticket) || library != widget.library) return;
      _clearSelection();
      await _publishChange();
    } catch (_) {
      if (mounted && _actionCurrent(ticket)) {
        notify(context, context.l10n.activityDeleteFailed);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // Keep the existing viewport attached while reloading a bounded window.
  // Don't jump back to an old offset if the user scrolls during a check.
  int get _refreshCount =>
      _offset > pageSize && _offset <= pageSize * 2 ? pageSize * 2 : pageSize;

  void _dismissProblemSheet() {
    final route = _problemSheet;
    _problemSheet = null;
    if (route == null) return;
    scheduleMicrotask(() {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  Future<void> _reviewProblems() async {
    if (_reviewingProblems ||
        _busy ||
        _selecting ||
        widget.history ||
        widget.refreshFailures <= 0 ||
        !_canRemember ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final security = _security;
    final session = _session;
    final prefs = _prefs;
    final library = widget.library;
    final revision = widget.revision;
    final total = widget.refreshFailures;
    final snapshot = widget.refreshProblems;
    final draft = _problemDraft ?? _ProblemDraft();
    _problemDraft = null;
    final shown = List<RefreshProblem>.unmodifiable(
      widget.refreshProblems.take(total),
    );
    final retry = widget.retryRefresh;
    final open = widget.openRefreshProblem;
    bool current() =>
        mounted &&
        !widget.history &&
        !_selecting &&
        !_busy &&
        identical(library, widget.library) &&
        revision == widget.revision &&
        identical(security, _security) &&
        security?.coverSession == session &&
        security?.sealed != true &&
        identical(prefs, _prefs) &&
        prefs?.incognito != true &&
        identical(snapshot, widget.refreshProblems) &&
        total == widget.refreshFailures &&
        listEquals(shown, widget.refreshProblems);

    final _ProblemChoice choice;
    _reviewingProblems = true;
    try {
      final result = await sheet<_ProblemChoice>(
        context,
        Builder(
          builder: (dialog) {
            _problemSheet = ModalRoute.of(dialog);
            if (!current()) {
              _dismissProblemSheet();
              return const SizedBox.shrink();
            }
            return _ProblemReview(
              draft: draft,
              problems: shown,
              total: total,
              canOpen: open != null,
              canRetry: retry != null,
            );
          },
        ),
      );
      if (!mounted ||
          result == null ||
          _problemSheet == null ||
          !current() ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      choice = result;
    } finally {
      _problemSheet = null;
      _reviewingProblems = false;
    }
    // The shell owns the operation. A subsequent review can remain read-only
    // while it has suspended its callbacks.
    try {
      if (choice.book case final problem?) {
        if (open != null &&
            widget.openRefreshProblem != null &&
            shown.contains(problem)) {
          _problemDraft = draft;
          await open(problem);
        }
      } else if (retry != null &&
          widget.retryRefresh != null &&
          choice.retry.isNotEmpty) {
        await retry(choice.retry);
      }
    } catch (error) {
      if (mounted && current() && ModalRoute.isCurrentOf(context) == true) {
        notify(
          context,
          error is SourceFailure
              ? error.issue.label(context.l10n)
              : context.l10n.shelfUpdateFailed,
        );
      }
    }
  }

  Future<void> _refresh() async {
    if (!mounted ||
        _refreshing ||
        _busy ||
        _selecting ||
        loading ||
        _invalidSearch ||
        _sealed ||
        _searchDebounce?.isActive == true ||
        ModalRoute.isCurrentOf(context) == false) {
      return;
    }
    if (widget.history || _searching) {
      // Pulling down in a local search must not start a library-wide update.
      await _load(reset: true, count: _refreshCount);
      return;
    }
    final owner = generation;
    final session = _session;
    final filter = _filter;
    final library = widget.library;
    final incognito = _prefs?.incognito;
    final refresh = widget.onRefreshBooks;
    final scoped = filter.kind != ActivityFilterKind.all;
    bool current() =>
        mounted &&
        owner == generation &&
        identical(library, widget.library) &&
        session == _session &&
        _security?.coverSession == session &&
        _security?.sealed != true &&
        _prefs?.incognito == incognito &&
        filter == _filter &&
        !_searching &&
        !_selecting &&
        !widget.history &&
        ModalRoute.isCurrentOf(context) != false;

    var resolving = scoped && refresh != null;
    setState(() {
      _refreshing = true;
      if (resolving) _busy = true;
    });
    try {
      if (!scoped) {
        await widget.onRefresh();
      } else if (refresh == null) {
        // A host without scoped refresh may only re-read the local feed.
        await _load(reset: true, count: _refreshCount);
        return;
      } else {
        final ids = filter.kind == ActivityFilterKind.category
            ? await library.members(filter.categoryId!)
            : (await library.queryShelf(
                ShelfView(overrides: const {ShelfDisplay.hideCategorized}),
              )).ids;
        if (!mounted || !current()) return;
        resolving = false;
        setState(() => _busy = false);
        if (ids.isEmpty) {
          notify(context, context.l10n.noNewChapters);
        } else {
          await refresh(ids);
        }
      }
      // The shell usually publishes a new revision. Only reload here for
      // hosts that didn't already invalidate this window.
      await WidgetsBinding.instance.endOfFrame;
      if (!current() || _busy) return;
      await _loadCategories();
      if (!current() || _busy) return;
      await _load(reset: true, count: _refreshCount);
    } catch (_) {
      if (mounted && current()) {
        final s = context.l10n;
        notify(
          context,
          scoped ? s.shelfCategoryUpdateFailed : s.appHomeUpdateFailed,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _refreshing = false;
          if (resolving) _busy = false;
        });
      }
    }
  }

  Future<void> _clear([Book? book]) async {
    if (book == null) {
      await _clearAll();
      return;
    }
    if (_busy ||
        _selecting ||
        !_actionCurrent(generation) ||
        !widget.history ||
        !identical(_books[book.id], book)) {
      return;
    }
    final ticket = generation;
    final session = _session;
    final s = context.l10n;
    final yes = await confirmReaderAction(
      context,
      s.activityRemoveTitle,
      s.activityRemoveDetail(book.title),
      action: s.clear,
    );
    if (!yes || !_actionCurrent(ticket) || session != _session) return;
    await _deleteHistory(book: book);
  }

  /// Use the same observed visit for single-row and selection actions. An
  /// unseen newer visit prevents the book-wide delete until it is reviewed.
  Future<void> _deleteHistory({
    required Book book,
    ChapterActivity? chapter,
  }) async {
    if (_busy ||
        _selecting ||
        !_actionCurrent(generation) ||
        !widget.history ||
        !identical(_books[book.id], book) ||
        (chapter != null &&
            (chapter.bookId != book.id || !_sameRow(chapter)))) {
      return;
    }
    final library = widget.library;
    final ticket = generation;
    setState(() => _busy = true);
    try {
      if (library is HistorySelectionRepository) {
        final observed =
            chapter ?? items.where((e) => e.bookId == book.id).firstOrNull;
        if (observed == null ||
            _byKey[(book.id, observed.index)]?.event != observed) {
          notify(context, context.l10n.activityFailed);
          return;
        }
        await (library as HistorySelectionRepository).removeHistorySelected([
          observed,
        ], byBook: chapter == null);
      } else if (chapter != null) {
        await library.removeHistoryEntry(book.id, chapter.index);
      } else {
        await library.clearHistory(id: book.id);
      }
      if (mounted && ticket == generation) await _publishChange();
    } catch (_) {
      if (mounted && ticket == generation) {
        notify(context, context.l10n.activityFailed);
        await _load(reset: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _removeHistoryRow(Book book, ChapterActivity event) async {
    if (_busy ||
        _selecting ||
        !_actionCurrent(generation) ||
        !_sameRow(event)) {
      return;
    }
    final ticket = generation;
    final session = _session;
    final s = context.l10n;
    final choice = await showDialog<_HistoryRemoveChoice>(
      context: context,
      builder: (context) => AlertDialog(
        insetPadding: MediaQuery.sizeOf(context).width < 360
            ? const EdgeInsets.all(Space.lg)
            : null,
        title: Text(s.activityRemoveTitle),
        content: Text(s.activityRemoveDetail(book.title)),
        scrollable: true,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.cancel),
          ),
          if (!_groupByNovel)
            TextButton(
              onPressed: () =>
                  Navigator.pop(context, _HistoryRemoveChoice.chapter),
              child: Text(s.activityRemoveChapter),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(context, _HistoryRemoveChoice.book),
            child: Text(s.clear),
          ),
        ],
      ),
    );
    if (choice == null ||
        !_actionCurrent(ticket) ||
        session != _session ||
        !_sameRow(event)) {
      return;
    }
    await _deleteHistory(
      book: book,
      chapter: choice == _HistoryRemoveChoice.chapter ? event : null,
    );
  }

  Future<void> _showHistoryActions(Book book, ChapterActivity event) async {
    if (_busy ||
        _selecting ||
        !_actionCurrent(generation) ||
        !_sameRow(event)) {
      return;
    }
    final ticket = generation;
    final session = _session;
    triggerHaptic(context);
    final s = context.l10n;
    final action = await sheet<String>(
      context,
      ListView(
        shrinkWrap: true,
        padding: EdgeInsets.zero,
        children: [
          if (_canResume(book, event))
            ListTile(
              leading: const Icon(Icons.menu_book_outlined),
              title: Text(s.activityGoToChapter),
              subtitle: Text(
                event.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => Navigator.pop(context, 'open'),
            ),
          ListTile(
            leading: const Icon(Icons.info_outline_rounded),
            title: Text(s.activityViewDetails),
            subtitle: Text(
              book.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () => Navigator.pop(context, 'details'),
          ),
          if (widget.library is HistorySelectionRepository)
            ListTile(
              leading: const Icon(Icons.checklist_rounded),
              title: Text(s.activitySelectHistory),
              onTap: () => Navigator.pop(context, 'select'),
            ),
          if (!_groupByNovel)
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded),
              title: Text(s.activityRemoveChapter),
              onTap: () => Navigator.pop(context, 'remove_chapter'),
            ),
          ListTile(
            leading: Icon(
              Icons.delete_forever_outlined,
              color: Theme.of(context).colorScheme.error,
            ),
            title: Text(
              s.activityRemove,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
            onTap: () => Navigator.pop(context, 'remove_book'),
          ),
        ],
      ),
    );
    if (!mounted ||
        action == null ||
        !_actionCurrent(ticket) ||
        session != _session ||
        _busy ||
        _selecting ||
        !_sameRow(event) ||
        !identical(_books[book.id], book)) {
      return;
    }
    switch (action) {
      case 'open':
        if (_canResume(book, event)) await widget.open(book, event.index);
      case 'details':
        await widget.open(book, null);
      case 'select':
        _startSelection(event);
      case 'remove_chapter':
        final yes = await confirmReaderAction(
          context,
          s.activityRemoveChapter,
          s.activityDeleteVisitsDetail,
          action: s.clear,
        );
        if (!yes || !_actionCurrent(ticket) || session != _session) return;
        await _deleteHistory(book: book, chapter: event);
      case 'remove_book':
        await _clear(book);
    }
  }

  _HistoryBucket _historyBucket(DateTime stamp, DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = DateTime(now.year, now.month, now.day - 1);
    final weekStart = DateTime(now.year, now.month, now.day - 6);
    if (!stamp.isBefore(today)) return _HistoryBucket.today;
    if (!stamp.isBefore(yesterday)) return _HistoryBucket.yesterday;
    if (!stamp.isBefore(weekStart)) return _HistoryBucket.weekly;
    return _HistoryBucket.earlier;
  }

  String _historyBucketLabel(BuildContext context, _HistoryBucket bucket) {
    final s = context.l10n;
    return switch (bucket) {
      _HistoryBucket.today => s.today,
      _HistoryBucket.yesterday => s.yesterday,
      _HistoryBucket.weekly => s.weekly,
      _HistoryBucket.earlier => s.activityEarlier,
    };
  }

  int _daysDiff(DateTime stamp, DateTime now) {
    // Compare calendar days, including 23-hour daylight saving transitions.
    final today = DateTime.utc(now.year, now.month, now.day);
    final target = DateTime.utc(stamp.year, stamp.month, stamp.day);
    return today.difference(target).inDays;
  }

  RelativeTimeMode get _relativeTime =>
      _prefs?.relativeTime ?? RelativeTimeMode.short;

  String _historyTimestamp(
    BuildContext context,
    DateTime stamp,
    _HistoryBucket bucket,
  ) {
    final mode = _relativeTime;
    if (mode == RelativeTimeMode.off) {
      return TimeOfDay.fromDateTime(stamp).format(context);
    }
    if (mode == RelativeTimeMode.long && bucket == _HistoryBucket.weekly) {
      final days = _daysDiff(stamp, DateTime.now());
      if (days >= 2 && days <= 6) return context.l10n.optionsDaysAgo(days);
    }
    return switch (bucket) {
      _HistoryBucket.today ||
      _HistoryBucket.yesterday => TimeOfDay.fromDateTime(stamp).format(context),
      _HistoryBucket.weekly || _HistoryBucket.earlier =>
        MaterialLocalizations.of(context).formatMediumDate(stamp),
    };
  }

  DateTime _date(ChapterActivity event) =>
      DateTime.fromMillisecondsSinceEpoch((event.time * 1000).round());
  String _day(BuildContext context, DateTime stamp) {
    final mode = _relativeTime;
    if (mode == RelativeTimeMode.off) {
      return MaterialLocalizations.of(context).formatMediumDate(stamp);
    }
    final now = DateTime.now();
    final days = _daysDiff(stamp, now);
    if (days == 0) return context.l10n.today;
    if (days == 1) return context.l10n.yesterday;
    if (mode == RelativeTimeMode.long && days >= 2 && days <= 6) {
      return context.l10n.optionsDaysAgo(days);
    }
    return MaterialLocalizations.of(context).formatMediumDate(stamp);
  }

  Widget _filterOption(
    BuildContext context,
    String label,
    bool selected, {
    bool bidi = false,
  }) => Row(
    children: [
      Expanded(
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textDirection: bidi ? context.labelDirection(label) : null,
        ),
      ),
      const SizedBox(width: Space.sm),
      if (selected)
        Icon(
          Icons.check_rounded,
          size: 18,
          color: Theme.of(context).colorScheme.primary,
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final ticket = generation;
    final loadedCount = _offset;
    final categories = _categories;
    final partial = more || _start > 0;
    bool menuCurrent() => _actionCurrent(ticket) && !_busy && !_selecting;
    final selectionEpoch = _selectionEpoch;
    VoidCallback? selectedAction(VoidCallback action) {
      if (_busy || _replacing) return null;
      return () {
        if (_actionCurrent(ticket) &&
            !_busy &&
            _selecting &&
            selectionEpoch == _selectionEpoch) {
          action();
        }
      };
    }

    final history = widget.history;
    final selecting = _selecting;
    final filtered = !history && _filter.kind != ActivityFilterKind.all;
    final canDownload = !history && _downloads?.library == widget.library;
    final books = _books;
    final now = DateTime.now();
    if (history && selecting) _indexHistory(now);
    final selectedEvents = <ChapterActivity>[];
    final selectedCounts = <int, int>{};
    for (final key in _selected) {
      final event = _byKey[key]?.event;
      if (event == null || !books.containsKey(event.bookId)) continue;
      if (!history) selectedEvents.add(event);
      final day = _sectionKey(_date(event), now);
      selectedCounts[day] = (selectedCounts[day] ?? 0) + 1;
    }
    final hasVisibleMissing = canDownload && _hasMissing;
    final historyFiltered = _historyFiltered;
    final searchingUpdates = !history && _appliedSearch.isNotEmpty;
    final showQuickActions = MediaQuery.sizeOf(context).width >= 460;
    final dateFiltered = _dateFilter != _HistoryDateFilter.allTime;
    final pending = _searchDebounce?.isActive == true;
    // Media visits use a different ID namespace. Keep the chapter
    // selection, date filters and window offsets scoped to real chapters.
    final Object queries = widget.library;
    final access =
        history &&
            !dateFiltered &&
            !_sealed &&
            !_incognito &&
            _start == 0 &&
            identical(_downloads?.library, widget.library) &&
            queries is LibraryMediaQueries
        ? savedMediaAccess(context, watchReading: false)
        : null;
    Widget mediaHistory(Widget fallback) {
      if (access == null || queries is! LibraryMediaQueries) return fallback;
      final blocked = _busy || selecting || pending || _replacing;
      return ExcludeFocus(
        excluding: blocked,
        child: IgnorePointer(
          ignoring: blocked,
          child: LibraryMediaView(
            key: ValueKey((
              ticket,
              access.session,
              access.security.artRevision,
            )),
            queries: queries,
            registry: access.registry,
            settings: access.reading,
            mode: LibraryMode.universal,
            style: access.reading.libraryModes.style(LibraryMode.universal),
            search: _appliedSearch,
            history: true,
            showResume: false,
            openItem: (context, item) => _withHistorySession(
              context,
              current: () => mounted && ticket == generation && access.current,
              run: (_, active) =>
                  SavedMediaShelf.openItem(context, item, stillCurrent: active),
            ),
            openVisit: (context, visit, current) => _withHistorySession(
              context,
              current: current,
              run: (_, active) => SavedMediaShelf.openVisit(
                context,
                visit,
                stillCurrent: active,
                onSave: widget.onSave,
              ),
            ),
            onSources: () => unawaited(SavedMediaShelf.open(context)),
            emptyBooks: items.isEmpty ? fallback : null,
            onPresence: (present) {
              if (!mounted || ticket != generation || !access.current) return;
              final visit = present ? ticket : null;
              if (items.isEmpty && _mediaVisitGeneration != visit) {
                setState(() => _mediaVisitGeneration = visit);
              }
            },
          ),
        ),
      );
    }

    final limitedDownloads = partial || filtered || dateFiltered;
    final refreshLabel =
        !dateFiltered || filtered && widget.onRefreshBooks == null
        ? s.refresh
        : filtered
        ? s.updateCategory
        : s.updateLibrary;
    String dateLabel(_HistoryDateFilter value) => switch (value) {
      _HistoryDateFilter.today => s.today,
      _HistoryDateFilter.yesterday => s.yesterday,
      _HistoryDateFilter.past7Days => s.activityPast7Days,
      _HistoryDateFilter.custom => s.activityDateRange,
      _HistoryDateFilter.allTime => s.activityAllTime,
    };
    final dateMenu = PopupMenuButton<_HistoryDateFilter>(
      enabled: !_busy && !pending,
      tooltip: history ? s.filter : s.activityDateRange,
      icon: Icon(
        history ? Icons.filter_list_rounded : Icons.date_range_rounded,
        color: dateFiltered ? Theme.of(context).colorScheme.primary : null,
      ),
      onSelected: (filter) {
        if (menuCurrent()) unawaited(_selectDateFilter(filter));
      },
      itemBuilder: (context) => [
        for (final value in _HistoryDateFilter.values)
          PopupMenuItem(
            value: value,
            child: _filterOption(
              context,
              dateLabel(value),
              _dateFilter == value,
            ),
          ),
      ],
    );
    final categoryMenu = PopupMenuButton<ActivityFilter>(
      enabled: !_busy && !pending,
      tooltip: s.activityFilterCategory,
      icon: Icon(
        Icons.filter_list_rounded,
        color: filtered ? Theme.of(context).colorScheme.primary : null,
      ),
      onSelected: (filter) {
        // A category change starts a new generation even while the previous
        // category is loading. Row actions still require a settled view.
        if (_viewCurrent(ticket) && identical(categories, _categories)) {
          _selectFilter(filter);
        }
      },
      itemBuilder: (context) => [
        PopupMenuItem(
          value: const ActivityFilter.all(),
          child: _filterOption(
            context,
            s.activityAllCategories,
            _filter.kind == ActivityFilterKind.all,
          ),
        ),
        PopupMenuItem(
          value: const ActivityFilter.uncategorized(),
          child: _filterOption(
            context,
            s.categoryRuleUncategorized,
            _filter.kind == ActivityFilterKind.uncategorized,
          ),
        ),
        for (final c in _categories)
          PopupMenuItem(
            value: ActivityFilter.category(c.id),
            child: _filterOption(
              context,
              c.name,
              _filter == ActivityFilter.category(c.id),
              bidi: true,
            ),
          ),
      ],
    );
    return PopScope(
      canPop: !selecting && !_searching && !_busy,
      onPopInvokedWithResult: (popped, _) {
        if (popped || _busy) return;
        if (selecting) {
          _clearSelection();
        } else if (_searching) {
          _closeSearch();
        }
      },
      child: Column(
        children: [
          if (selecting)
            chapterSelectionBar(
              context,
              count: _selected.length,
              busy: _busy,
              loading: loading,
              close: _clearSelection,
              selectAll: () {
                if (ticket == generation && loadedCount == _offset) {
                  _selectAll(books);
                }
              },
              invert: () {
                if (ticket == generation &&
                    loadedCount == _offset &&
                    selectionEpoch == _selectionEpoch) {
                  _invertSelection(books);
                }
              },
              between: () {
                if (ticket == generation &&
                    loadedCount == _offset &&
                    selectionEpoch == _selectionEpoch) {
                  _selectBetween(books);
                }
              },
            )
          else if (_searching)
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _searchController,
              builder: (context, input, _) {
                final toolbar = HomeToolbar(
                  history ? s.history : s.updates,
                  hint: history
                      ? s.activitySearchHistory
                      : s.activitySearchUpdates,
                  controller: _searchController,
                  searchFocus: _searchFocus,
                  onSearch: _onSearchChanged,
                  onSubmit: _submitSearch,
                  onClose: _closeSearch,
                  onClear: input.text.isEmpty ? null : _clearSearchText,
                );
                if (history) return toolbar;
                return Row(
                  children: [
                    Expanded(child: toolbar),
                    dateMenu,
                    categoryMenu,
                  ],
                );
              },
            )
          else
            HomeToolbar(
              history ? s.history : s.updates,
              actions: [
                IconButton(
                  tooltip: s.search,
                  onPressed: _busy ? null : openSearch,
                  icon: const Icon(Icons.search_rounded),
                ),
                dateMenu,
                if (history) ...[
                  PopupMenuButton<_HistoryMenuAction>(
                    enabled: !_busy,
                    tooltip: s.moreOptions,
                    icon: const Icon(Icons.more_vert_rounded),
                    onSelected: (action) {
                      if (!menuCurrent()) return;
                      switch (action) {
                        case _HistoryMenuAction.select:
                          _startSelection();
                        case _HistoryMenuAction.groupByNovel:
                          unawaited(_toggleGroupByNovel());
                        case _HistoryMenuAction.refresh:
                          unawaited(_refresh());
                        case _HistoryMenuAction.clearAll:
                          unawaited(_clear());
                      }
                    },
                    itemBuilder: (context) => [
                      if (widget.library is HistorySelectionRepository &&
                          items.isNotEmpty &&
                          !loading &&
                          !_busy)
                        PopupMenuItem(
                          value: _HistoryMenuAction.select,
                          child: Text(s.activitySelectHistory),
                        ),
                      PopupMenuItem(
                        value: _HistoryMenuAction.groupByNovel,
                        child: _filterOption(
                          context,
                          s.activityGroupByNovel,
                          _groupByNovel,
                        ),
                      ),
                      PopupMenuItem(
                        value: _HistoryMenuAction.refresh,
                        child: Row(
                          children: [
                            const Icon(Icons.refresh_rounded, size: 18),
                            const SizedBox(width: Space.sm),
                            Expanded(
                              child: Text(
                                s.refresh,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (items.isNotEmpty ||
                          access != null &&
                              _mediaVisitGeneration == ticket) ...[
                        const PopupMenuDivider(),
                        PopupMenuItem(
                          value: _HistoryMenuAction.clearAll,
                          child: Row(
                            children: [
                              Icon(
                                Icons.delete_forever_outlined,
                                size: 18,
                                color: Theme.of(context).colorScheme.error,
                              ),
                              const SizedBox(width: Space.sm),
                              Expanded(
                                child: Text(
                                  s.activityClear,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
                if (!history) categoryMenu,
                if (!history && showQuickActions) ...[
                  if (hasVisibleMissing)
                    IconButton(
                      tooltip: limitedDownloads
                          ? s.activityDownloadLoaded
                          : s.activityDownloadUpdates,
                      onPressed: loading || _busy
                          ? null
                          : () {
                              if (menuCurrent() && loadedCount == _offset) {
                                unawaited(_downloadBatch(items, books));
                              }
                            },
                      icon: const Icon(Icons.download_outlined),
                    ),
                  IconButton(
                    tooltip: refreshLabel,
                    onPressed: loading || _busy || _refreshing
                        ? null
                        : _refresh,
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                ],
                if (!history && (!showQuickActions || items.isNotEmpty))
                  PopupMenuButton<_UpdateMenuAction>(
                    tooltip: s.moreOptions,
                    enabled: !loading && !_busy,
                    onSelected: (action) {
                      if (!menuCurrent() || loadedCount != _offset) return;
                      switch (action) {
                        case _UpdateMenuAction.refresh:
                          unawaited(_refresh());
                        case _UpdateMenuAction.download:
                          unawaited(_downloadBatch(items, books));
                        case _UpdateMenuAction.clear:
                          unawaited(_clearAll());
                      }
                    },
                    itemBuilder: (context) => [
                      if (!showQuickActions) ...[
                        PopupMenuItem(
                          enabled: !_refreshing,
                          value: _UpdateMenuAction.refresh,
                          child: Text(refreshLabel),
                        ),
                        if (hasVisibleMissing)
                          PopupMenuItem(
                            value: _UpdateMenuAction.download,
                            child: Text(
                              limitedDownloads
                                  ? s.activityDownloadLoaded
                                  : s.activityDownloadUpdates,
                            ),
                          ),
                        if (items.isNotEmpty) const PopupMenuDivider(),
                      ],
                      if (items.isNotEmpty)
                        PopupMenuItem(
                          value: _UpdateMenuAction.clear,
                          child: Text(
                            _clearUpdatesLabel(s),
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          if (!history &&
              !selecting &&
              _canRemember &&
              widget.refreshFailures > 0)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.lg),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  onPressed: _busy ? null : _reviewProblems,
                  icon: const Icon(Icons.error_outline_rounded),
                  label: Text(s.bookFlowReviewFailures(widget.refreshFailures)),
                ),
              ),
            ),
          if (!selecting && (filtered || dateFiltered))
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Space.lg),
                child: Wrap(
                  spacing: Space.sm,
                  children: [
                    if (dateFiltered)
                      InputChip(
                        label: Text(
                          _dateFilter == _HistoryDateFilter.custom
                              ? _dateRangeLabel(context)
                              : dateLabel(_dateFilter),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        deleteButtonTooltipMessage: history
                            ? s.clearFilters
                            : s.activityAllTime,
                        onDeleted: _busy
                            ? null
                            : () =>
                                  _selectDateFilter(_HistoryDateFilter.allTime),
                      ),
                    if (filtered)
                      InputChip(
                        label: Text(
                          _categories
                                  .where((c) => c.id == _filter.categoryId)
                                  .firstOrNull
                                  ?.name ??
                              s.categoryRuleUncategorized,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        deleteButtonTooltipMessage: s.activityAllCategories,
                        onDeleted: _busy
                            ? null
                            : () => _selectFilter(const ActivityFilter.all()),
                      ),
                  ],
                ),
              ),
            ),
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                _invalidSearch
                    ? EmptyPanel(
                        title: s.activityShorterSearch,
                        message: history
                            ? s.activitySearchHistory
                            : s.activitySearchUpdates,
                        icon: Icons.search_off_rounded,
                        action: TextButton(
                          onPressed: _clearSearchText,
                          child: Text(s.clear),
                        ),
                      )
                    : items.isEmpty && loading
                    ? const Center(child: LoadingSpinner.page())
                    : items.isEmpty && !more && !failed
                    ? mediaHistory(
                        EmptyPanel(
                          title: history
                              ? historyFiltered
                                    ? s.activityNoHistoryMatches
                                    : s.activityNoHistory
                              : searchingUpdates || dateFiltered
                              ? s.activityNoUpdateMatches
                              : s.activityNoUpdates,
                          message: history
                              ? historyFiltered
                                    ? s.activityFilteredHistoryHint
                                    : s.emptyHistoryHint
                              : searchingUpdates
                              ? s.activitySearchUpdatesHint
                              : dateFiltered
                              ? s.bookFlowUpdatesDatesHint
                              : filtered
                              ? s.activityFilteredUpdatesHint
                              : s.activityUpdatesHint,
                          icon: history
                              ? historyFiltered
                                    ? Icons.search_off_rounded
                                    : Icons.history_rounded
                              : searchingUpdates || dateFiltered
                              ? Icons.search_off_rounded
                              : Icons.notifications_none_rounded,
                          action: searchingUpdates
                              ? TextButton(
                                  onPressed: _clearSearchText,
                                  child: Text(s.clear),
                                )
                              : !history && dateFiltered
                              ? TextButton(
                                  onPressed: () => _selectDateFilter(
                                    _HistoryDateFilter.allTime,
                                  ),
                                  child: Text(s.activityAllTime),
                                )
                              : filtered
                              ? TextButton(
                                  onPressed: () =>
                                      _selectFilter(const ActivityFilter.all()),
                                  child: Text(s.activityAllCategories),
                                )
                              : historyFiltered
                              ? TextButton(
                                  onPressed: _resetHistoryFilters,
                                  child: Text(s.clearFilters),
                                )
                              : null,
                        ),
                      )
                    : NotificationListener<ScrollNotification>(
                        onNotification: _onScroll,
                        child: RefreshIndicator(
                          onRefresh: _refresh,
                          child: ListView.builder(
                            controller: _scroll,
                            physics: const AlwaysScrollableScrollPhysics(),
                            padding: const EdgeInsets.only(
                              bottom: Space.section,
                            ),
                            itemCount: items.length + (access == null ? 1 : 2),
                            itemBuilder: (context, index) {
                              if (access != null && index == 0) {
                                return mediaHistory(const SizedBox.shrink());
                              }
                              final i = access == null ? index : index - 1;
                              if (i == items.length) {
                                if (loading) {
                                  return const Center(child: LoadingSpinner());
                                }
                                if (!failed && !more) {
                                  return const SizedBox.shrink();
                                }
                                return Center(
                                  child: TextButton(
                                    onPressed: _busy
                                        ? null
                                        : () => _load(reset: _offset == 0),
                                    child: Text(
                                      failed ? s.retry : s.activityMore,
                                    ),
                                  ),
                                );
                              }
                              final event = items[i];
                              final book = books[event.bookId];
                              if (book == null) return const SizedBox.shrink();
                              final row = (book.id, event.index);
                              final isSelected = _selected.contains(row);
                              final adding =
                                  canDownload &&
                                  !event.available &&
                                  (_replacing || _adding.contains(row));
                              final queued =
                                  canDownload && _queued.contains(row);
                              final date = _date(event);
                              final historyBucket = history
                                  ? _historyBucket(date, now)
                                  : null;
                              final first =
                                  history &&
                                      _relativeTime != RelativeTimeMode.off
                                  ? i == 0 ||
                                        historyBucket !=
                                            _historyBucket(
                                              _date(items[i - 1]),
                                              now,
                                            )
                                  : i == 0 ||
                                        !DateUtils.isSameDay(
                                          date,
                                          _date(items[i - 1]),
                                        );
                              final locked =
                                  _busy ||
                                  _replacing ||
                                  _searchDebounce?.isActive == true;
                              void open(int? chapter) {
                                if (menuCurrent() &&
                                    _sameRow(event) &&
                                    identical(book, _books[book.id])) {
                                  unawaited(widget.open(book, chapter));
                                }
                              }

                              void details() => open(null);
                              final resumable = _canResume(book, event);
                              void resume() => open(
                                _canResume(book, event) ? event.index : null,
                              );
                              void select() {
                                if (ticket == generation && _sameRow(event)) {
                                  _toggleSelection(row);
                                }
                              }

                              Widget tile(
                                FocusNode? focusNode,
                              ) => _ActivityTile(
                                anchors: _anchors,
                                position: i,
                                book: book,
                                event: event,
                                library: widget.library,
                                history: history,
                                resumable: resumable,
                                selecting: selecting,
                                selected: isSelected,
                                bookmarked: _updates[row]?.bookmarked ?? false,
                                stamp: !resumable
                                    ? s.activityUnavailable
                                    : history
                                    ? _historyTimestamp(
                                        context,
                                        date,
                                        historyBucket!,
                                      )
                                    : TimeOfDay.fromDateTime(date)
                                          .format(context),
                                focusNode: focusNode,
                                onTap: locked || adding
                                    ? null
                                    : selecting
                                    ? select
                                    : resume,
                                onDetails: locked
                                    ? null
                                    : selecting
                                    ? select
                                    : details,
                                onLongPress: locked
                                    ? null
                                    : selecting
                                    ? select
                                    : history
                                    ? () => _showHistoryActions(book, event)
                                    : details,
                                actions: [
                                  if (!history || selecting)
                                    Semantics(
                                      label: isSelected
                                          ? s.selectionRemoveItem
                                          : s.selectionAddItem,
                                      child: Checkbox(
                                        value: isSelected,
                                        onChanged: locked
                                            ? null
                                            : (_) => select(),
                                      ),
                                    ),
                                  if (history && !selecting) ...[
                                    IconButton.filled(
                                      icon: Icon(
                                        resumable
                                            ? Icons.play_arrow_rounded
                                            : Icons.info_outline_rounded,
                                      ),
                                      tooltip: resumable
                                          ? s.resume
                                          : s.activityViewDetails,
                                      onPressed: locked ? null : resume,
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.delete_outline),
                                      tooltip: s.activityRemove,
                                      onPressed: locked
                                          ? null
                                          : () =>
                                                _removeHistoryRow(book, event),
                                    ),
                                  ] else if (!selecting) ...[
                                    IconButton(
                                      icon: Icon(
                                        event.wasRead
                                            ? Icons.done_all_rounded
                                            : Icons.done_rounded,
                                      ),
                                      tooltip: event.wasRead
                                          ? s.markAsUnread
                                          : s.markAsRead,
                                      onPressed: locked
                                          ? null
                                          : () => _changeSelected(
                                              single: event,
                                              read: !event.wasRead,
                                            ),
                                    ),
                                    if (event.available)
                                      SizedBox.square(
                                        dimension: Space.target,
                                        child: Icon(
                                          Icons.check_circle_outline_rounded,
                                          semanticLabel: s.offline,
                                          color: Theme.of(context)
                                              .colorScheme
                                              .primary,
                                        ),
                                      )
                                    else if (canDownload)
                                      IconButton(
                                        tooltip: queued
                                            ? s.downloads
                                            : s.download,
                                        onPressed: adding || locked
                                            ? null
                                            : queued
                                            ? () => showDownloads(context)
                                            : () => _download(book, event),
                                        icon: Icon(
                                          adding || queued
                                              ? Icons.schedule_rounded
                                              : Icons.download_outlined,
                                        ),
                                      ),
                                  ],
                                ],
                              );
                              return Column(
                                key: ValueKey(row),
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (i == 0 && _start > 0 && !selecting)
                                    Center(
                                      child: TextButton.icon(
                                        icon: const Icon(
                                          Icons.keyboard_arrow_up_rounded,
                                        ),
                                        label: Text(
                                          MaterialLocalizations.of(context)
                                              .previousPageTooltip,
                                        ),
                                        onPressed: locked || loading
                                            ? null
                                            : () {
                                                if (!menuCurrent()) return;
                                                widget.scrollMemory?.clear();
                                                unawaited(
                                                  _restorePosition((
                                                    start: _start > pageSize
                                                        ? _start - pageSize
                                                        : 0,
                                                    count: pageSize * 2,
                                                    pixels: 0.0,
                                                  )),
                                                );
                                              },
                                      ),
                                    ),
                                  if (first && (!history || selecting))
                                    _selectionHeader(date, now, selectedCounts)
                                  else if (first)
                                    SectionHeader(
                                      _relativeTime != RelativeTimeMode.off
                                          ? _historyBucketLabel(
                                              context,
                                              historyBucket!,
                                            )
                                          : _day(context, date),
                                      color: Theme.of(context)
                                          .colorScheme
                                          .primary,
                                    ),
                                  if (history)
                                    Card.outlined(
                                      margin: const EdgeInsets.symmetric(
                                        horizontal: Space.lg,
                                        vertical: Space.xs,
                                      ),
                                      clipBehavior: Clip.antiAlias,
                                      child: tile(null),
                                    )
                                  else
                                    SelectionShortcut(
                                      selected: isSelected,
                                      onSelect: locked ? null : select,
                                      builder: tile,
                                    ),
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                if (!selecting && items.isNotEmpty && !_replacing)
                  PositionedDirectional(
                    bottom: Space.lg,
                    end: Space.lg,
                    child: ValueListenableBuilder<bool>(
                      valueListenable: _showTop,
                      builder: (context, visible, _) => visible
                          ? FloatingActionButton.small(
                              heroTag: null,
                              tooltip: s.activityBackToTop,
                              onPressed: _backToTop,
                              child: const Icon(
                                Icons.vertical_align_top_rounded,
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ),
              ],
            ),
          ),
          if (selecting && history)
            SafeArea(
              top: false,
              minimum: const EdgeInsets.all(Space.md),
              child: FilledButton.icon(
                onPressed:
                    _busy ||
                        loading ||
                        _selected.isEmpty ||
                        _selected.length > 5000
                    ? null
                    : selectedAction(_deleteSelectedHistory),
                icon: const Icon(Icons.delete_outline_rounded),
                label: Text(
                  _selected.length > 5000
                      ? s.activityTooMany
                      : s.activityDeleteSelected,
                ),
              ),
            )
          else if (selecting)
            Material(
              color: Theme.of(context).colorScheme.surfaceContainer,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: Space.xs),
                  child: Wrap(
                    alignment: WrapAlignment.spaceEvenly,
                    children: [
                      if (canDownload &&
                          selectedEvents.any((e) => !e.available))
                        IconButton(
                          tooltip: s.download,
                          icon: const Icon(Icons.download_outlined),
                          onPressed: selectedAction(
                            () =>
                                _downloadBatch(_selectedInDisplayOrder, books),
                          ),
                        ),
                      IconButton(
                        tooltip: s.bookmark,
                        icon: const Icon(Icons.bookmark_add_outlined),
                        onPressed: selectedAction(
                          () => _changeSelected(bookmarked: true),
                        ),
                      ),
                      IconButton(
                        tooltip: s.readerRemoveBookmark,
                        icon: const Icon(Icons.bookmark_remove_outlined),
                        onPressed: selectedAction(
                          () => _changeSelected(bookmarked: false),
                        ),
                      ),
                      if (selectedEvents.any((e) => !e.wasRead))
                        IconButton(
                          tooltip: s.markAsRead,
                          icon: const Icon(Icons.done_rounded),
                          onPressed: selectedAction(
                            () => _changeSelected(read: true),
                          ),
                        ),
                      if (selectedEvents.any((e) => e.wasRead))
                        IconButton(
                          tooltip: s.markAsUnread,
                          icon: const Icon(Icons.remove_done_rounded),
                          onPressed: selectedAction(
                            () => _changeSelected(read: false),
                          ),
                        ),
                      IconButton(
                        tooltip: s.activityDismissUpdates,
                        icon: const Icon(Icons.delete_outline_rounded),
                        onPressed: loading
                            ? null
                            : selectedAction(_dismissSelectedUpdates),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
