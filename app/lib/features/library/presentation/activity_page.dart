import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../../design/chapter_body.dart';
import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../settings.dart';
import '../../downloads/domain/downloads.dart';
import '../../downloads/domain/source_library.dart';
import '../../downloads/download_services.dart';
import '../../downloads/download_actions.dart';
import '../domain/library.dart';
import '../domain/shelf/shelf_view.dart';
import 'book_cover.dart';
import 'chapter_actions/chapter_bar.dart';
import 'selection_shortcut.dart';

typedef OpenChapter = Future<void> Function(Book book, int? chapter);

enum _HistoryDateFilter { allTime, today, yesterday, past7Days }

enum _HistoryBucket { today, yesterday, weekly, earlier }

enum _HistoryMenuAction { select, groupByNovel, refresh, clearAll }

enum _HistoryRemoveChoice { chapter, book }

class ActivityPage extends StatefulWidget {
  const ActivityPage({
    super.key,
    required this.history,
    required this.library,
    this.books = const [],
    this.revision = 0,
    required this.open,
    required this.onChanged,
    required this.onRefresh,
    this.onRefreshBooks,
    this.onSelectionChanged,
    this.onSearchingChanged,
  });
  final bool history;
  final LibraryRepository library;

  /// A parent with an existing page can provide the books it already has.
  /// The app shell otherwise requests only the IDs in each activity window.
  final List<Book> books;
  final int revision;
  final OpenChapter open;
  final VoidCallback onChanged;
  final Future<void> Function() onRefresh;
  final Future<void> Function(Iterable<int>)? onRefreshBooks;
  final ValueChanged<bool>? onSelectionChanged;
  final ValueChanged<bool>? onSearchingChanged;
  @override
  State<ActivityPage> createState() => _ActivityPageState();
}

class _ActivityPageState extends State<ActivityPage> {
  static const pageSize = 60;
  final items = <ChapterActivity>[];
  final _books = <int, Book>{};
  final _byKey = <(int, int), ChapterActivity>{};
  final _days = <int, List<(int, int)>>{};
  int _offset = 0;
  bool _hasMissing = false;

  int _dayKey(DateTime date) => date.year * 10000 + date.month * 100 + date.day;

  void _clearPage() {
    _books.clear();
    items.clear();
    _byKey.clear();
    _days.clear();
    _offset = 0;
    _hasMissing = false;
  }

  void _appendPage(List<ChapterActivity> events) {
    // Offset counts database rows, including overlaps if the feed changed.
    _offset += events.length;
    for (final event in events) {
      final key = (event.bookId, event.index);
      if (!_books.containsKey(event.bookId) || _byKey.containsKey(key)) {
        continue;
      }
      _byKey[key] = event;
      items.add(event);
      if (widget.history) continue;
      if (!event.available) _hasMissing = true;
      (_days[_dayKey(_date(event))] ??= []).add(key);
    }
  }

  Widget _updateHeader(DateTime date, Map<int, int> selectedCounts) {
    final day = _dayKey(date);
    final rows = _days[day] ?? const <(int, int)>[];
    final label = _day(context, date);
    final all = rows.isNotEmpty && selectedCounts[day] == rows.length;
    final s = context.l10n;
    return Row(
      children: [
        Expanded(child: SectionHeader(label, count: rows.length)),
        IconButton(
          tooltip: all
              ? s.activityUnselectDay(label)
              : s.activitySelectDay(label),
          icon: Icon(all ? Icons.deselect_rounded : Icons.select_all_rounded),
          onPressed: _busy || _replacing || rows.isEmpty
              ? null
              : () {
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
  final _selected = <(int, int)>{};
  StreamSubscription<void>? _changes;
  SourceLibrary? _downloads;
  ReadingPreferences? _prefs;
  bool _replacing = false;
  bool _busy = false;
  bool _searching = false;
  String _appliedSearch = '';
  final _searchController = TextEditingController();
  Timer? _searchDebounce;
  bool _groupByNovel = false;
  _HistoryDateFilter _dateFilter = _HistoryDateFilter.allTime;
  ActivityFilter _filter = const ActivityFilter.all();
  List<Collection> _categories = const [];
  int _categoriesGeneration = 0;
  int generation = 0;
  bool loading = false, more = true, failed = false;
  bool _pickingHistory = false;
  bool get _selecting => _pickingHistory || _selected.isNotEmpty;

  void _startSelection([ChapterActivity? event]) {
    if (_busy || loading || _searchDebounce?.isActive == true) return;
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
  void initState() {
    super.initState();
    if (!widget.history) unawaited(_loadCategories());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final downloads = context
        .dependOnInheritedWidgetOfExactType<DownloadScope>()
        ?.downloads;
    if (_downloads != downloads) _stopWatching();
    _downloads = downloads;
    final prefs = ReadingScope.maybeOf(context);
    final initialLoad = _prefs == null && items.isEmpty && !loading && !failed;
    if (_prefs != prefs) {
      _prefs = prefs;
      if (widget.history) {
        _groupByNovel = prefs?.groupHistoryByNovel ?? false;
      }
      if (initialLoad) {
        _load(reset: true);
      }
    } else if (initialLoad) {
      _load(reset: true);
    }
  }

  @override
  void didUpdateWidget(ActivityPage old) {
    super.didUpdateWidget(old);
    final replaced =
        old.history != widget.history || old.library != widget.library;
    if (replaced) {
      final wasSelecting = _selecting;
      final wasSearching = _searching;
      _selected.clear();
      _pickingHistory = false;
      _searchDebounce?.cancel();
      _searchController.clear();
      _appliedSearch = '';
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
    if (replaced ||
        old.books != widget.books ||
        old.revision != widget.revision) {
      if (!widget.history) unawaited(_loadCategories());
      _load(reset: true);
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    _stopWatching();
    super.dispose();
  }

  void _stopWatching() {
    unawaited(_changes?.cancel());
    _changes = null;
    _queued.clear();
  }

  void _queueChanged(DownloadQueue queue) {
    if (!mounted || _queued.isEmpty) return;
    final before = _queued.length;
    final running = {
      for (final job in queue.jobs)
        if (job.state == DownloadState.queued) job.bookId,
    };
    _queued.removeWhere(
      (row) => queue.issue != null || !running.contains(row.$1),
    );
    if (_queued.length == before) return;
    if (_queued.isEmpty) _stopWatching();
    if (queue.issue case final issue?) {
      notify(context, context.l10n.queueIssue(issue));
    }
    setState(() {});
    // A shell refresh would invalidate the rest of this multi-book operation.
    if (!_busy) widget.onChanged();
  }

  void _changeSelection(VoidCallback edit) {
    final before = _selecting;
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

  void _toggleSelection((int, int) row) {
    if (_busy || (widget.history && !_pickingHistory)) return;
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
    if (_busy || (widget.history && !_pickingHistory)) return;
    _changeSelection(() => _selected.addAll(_visibleKeys(books)));
  }

  void _invertSelection(Map<int, Book> books) {
    if (_busy || (widget.history && !_pickingHistory)) return;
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
    if (_busy || (widget.history && !_pickingHistory) || _selected.length < 2) {
      return;
    }
    final keys = _visibleKeys(books);
    final positions = [
      for (var i = 0; i < keys.length; i++)
        if (_selected.contains(keys[i])) i,
    ];
    if (positions.length < 2) return;
    _changeSelection(() {
      for (var i = positions.first; i <= positions.last; i++) {
        _selected.add(keys[i]);
      }
    });
  }

  Future<void> _download(Book book, ChapterActivity event) async {
    final service = _downloads;
    final row = (book.id, event.index);
    if (service == null ||
        _busy ||
        _replacing ||
        _queued.contains(row) ||
        !_adding.add(row)) {
      return;
    }
    final ticket = generation;
    bool current() => ticket == generation && service == _downloads;
    setState(() {});
    try {
      // A migrated book can have gaps in its source mapping. Look up only on tap.
      final link = await service.library.linkedBook(book.id);
      if (!mounted || !current()) return;
      if (link == null || !link.byIndex.containsKey(event.index)) {
        notify(context, context.l10n.downloadUnavailable);
        return;
      }
      await service.download(book, [event.index]);
      if (!mounted || !current()) return;
      final queue = service.queue;
      final job = queue.jobs.where((job) => job.bookId == book.id).firstOrNull;
      if (job?.state == DownloadState.queued) {
        _queued.add(row);
        _changes ??= queue.changes.listen((_) => _queueChanged(queue));
        notify(context, context.l10n.downloadQueuedChapters(1));
      } else {
        if (job?.failure case final failure?) {
          notify(context, context.l10n.failure(failure));
        }
        widget.onChanged();
      }
    } catch (error) {
      if (mounted && current()) notify(context, context.l10n.problem(error));
    } finally {
      if (mounted) setState(() => _adding.remove(row));
    }
  }

  Future<void> _loadCategories({bool reloadOnReset = true}) async {
    if (widget.history) return;
    final ticket = ++_categoriesGeneration;
    try {
      final loaded = await widget.library.collections();
      if (!mounted || ticket != _categoriesGeneration || widget.history) return;
      final missingSelected =
          _filter.kind == ActivityFilterKind.category &&
          !loaded.any((c) => c.id == _filter.categoryId);
      setState(() {
        _categories = loaded;
        if (missingSelected) {
          _filter = const ActivityFilter.all();
          _clearPage();
        }
      });
      if (missingSelected && reloadOnReset) {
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
    if (service == null || _busy || _replacing || widget.history) return;
    final grouped = <int, List<int>>{};
    final rows = <(int, int)>{};
    for (final event in targets) {
      if (event.available || !books.containsKey(event.bookId)) continue;
      final row = (event.bookId, event.index);
      if (_queued.contains(row) || _adding.contains(row) || !rows.add(row)) {
        continue;
      }
      grouped.putIfAbsent(event.bookId, () => []).add(event.index);
    }
    if (grouped.isEmpty) return;
    final ticket = generation;
    bool current() => ticket == generation && service == _downloads;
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
        if (book == null) continue;
        try {
          final link = await service.library.linkedBook(entry.key);
          if (!mounted || !current()) return;
          final mapped = [
            for (final index in entry.value)
              if (link != null && link.byIndex.containsKey(index)) index,
          ];
          unavailable += entry.value.length - mapped.length;
          if (mapped.isEmpty) continue;
          await service.download(book, mapped);
          if (!mounted || !current()) return;
          final queue = service.queue;
          final job = queue.jobs
              .where((job) => job.bookId == entry.key)
              .firstOrNull;
          if (job?.state == DownloadState.queued) {
            for (final index in mapped) {
              _queued.add((entry.key, index));
            }
            _changes ??= queue.changes.listen((_) => _queueChanged(queue));
            queuedCount += mapped.length;
          } else if (job?.failure case final failure?) {
            firstFailure ??= failure;
          } else if (job?.state == DownloadState.paused) {
            paused = true;
          }
        } catch (error) {
          firstFailure ??= error;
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
    if (_selecting) _clearSelection();
    widget.onChanged();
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

  Future<void> _changeSelected({bool? read, bool? bookmarked}) async {
    if (!_selecting || _busy || _replacing || widget.history) return;
    final grouped = <int, List<int>>{};
    for (final event in _selectedInDisplayOrder) {
      grouped.putIfAbsent(event.bookId, () => []).add(event.index);
    }
    final ticket = generation;
    setState(() => _busy = true);
    try {
      for (final entry in grouped.entries) {
        await widget.library.changeChapters(
          entry.key,
          entry.value,
          read: read,
          bookmarked: bookmarked,
        );
        if (!mounted || ticket != generation) return;
      }
      if (!mounted || ticket != generation) return;
      _clearSelection();
      widget.onChanged();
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
      await _load(reset: true);
    } catch (_) {
      if (mounted && ticket == generation) {
        notify(context, context.l10n.activityChapterFailed);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clearUpdates() async {
    if (_busy || widget.history) return;
    final s = context.l10n;
    final yes = await confirmReaderAction(
      context,
      s.activityClearUpdatesTitle,
      _filter.kind == ActivityFilterKind.all
          ? s.activityClearUpdatesDetail
          : s.activityClearAllCategories,
      action: s.clear,
    );
    if (!yes || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.library.clearUpdates();
      if (!mounted) return;
      _clearSelection();
      widget.onChanged();
      await _load(reset: true);
    } catch (_) {
      if (mounted) notify(context, context.l10n.activityUpdatesClearFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _selectFilter(ActivityFilter next) {
    if (_busy || next == _filter) return;
    _changeSelection(() {
      _selected.clear();
      _filter = next;
      _clearPage();
    });
    _load(reset: true);
  }

  void _setSearching(bool value) {
    if (_searching == value) return;
    setState(() => _searching = value);
    widget.onSearchingChanged?.call(value);
  }

  void _openSearch() {
    if (!widget.history || _busy) return;
    _setSearching(true);
  }

  void _onSearchChanged(String value) {
    setState(() {});
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 180), () {
      if (!mounted || !widget.history) return;
      _applySearchNow(value);
    });
  }

  void _applySearchNow(String value) {
    _searchDebounce?.cancel();
    final normalized = value.trim();
    if (normalized == _appliedSearch) return;
    _appliedSearch = normalized;
    _load(reset: true);
  }

  void _clearSearchText() {
    _searchDebounce?.cancel();
    _searchController.clear();
    final changed = _appliedSearch.isNotEmpty;
    _appliedSearch = '';
    setState(() {});
    if (changed) _load(reset: true);
  }

  void _closeSearch() {
    _searchDebounce?.cancel();
    final changed = _appliedSearch.isNotEmpty;
    _searchController.clear();
    _appliedSearch = '';
    _setSearching(false);
    if (changed) _load(reset: true);
  }

  void _selectDateFilter(_HistoryDateFilter next) {
    if (next == _dateFilter) return;
    setState(() {
      _dateFilter = next;
      _clearPage();
    });
    _load(reset: true);
  }

  void _resetHistoryFilters() {
    _searchDebounce?.cancel();
    _searchController.clear();
    final wasSearching = _searching;
    setState(() {
      _searching = false;
      _appliedSearch = '';
      _dateFilter = _HistoryDateFilter.allTime;
      _clearPage();
    });
    if (wasSearching) widget.onSearchingChanged?.call(false);
    _load(reset: true);
  }

  Future<void> _toggleGroupByNovel() async {
    if (!widget.history || _busy) return;
    final next = !_groupByNovel;
    setState(() {
      _groupByNovel = next;
      _clearPage();
    });
    final prefs = _prefs;
    if (prefs != null) {
      try {
        await prefs.saveGroupHistoryByNovel(next);
      } catch (_) {
        if (mounted) notify(context, context.l10n.activityFailed);
      }
    }
    if (mounted) await _load(reset: true);
  }

  ({double? since, double? until}) _dateBounds(_HistoryDateFilter filter) {
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    return switch (filter) {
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
    if (!widget.history) return _filter;
    final bounds = _dateBounds(_dateFilter);
    final query = _appliedSearch.trim();
    return ActivityFilter.history(
      search: query.isEmpty ? null : query,
      groupByNovel: _groupByNovel,
      since: bounds.since,
      until: bounds.until,
    );
  }

  Future<void> _load({bool reset = false}) async {
    if (!reset && (loading || !more)) return;
    final ticket = reset ? ++generation : generation;
    final filter = _activeFilter();
    setState(() {
      _replacing = reset;
      loading = true;
      failed = false;
    });
    try {
      final events = await widget.library.activity(
        history: widget.history,
        offset: reset ? 0 : _offset,
        limit: pageSize,
        filter: filter,
      );
      if (!mounted || ticket != generation) return;
      final requiredIds = {
        for (final event in events)
          if (reset || !_books.containsKey(event.bookId)) event.bookId,
      };
      final added = <int, Book>{
        for (final book in widget.books)
          if (requiredIds.remove(book.id)) book.id: book,
      };
      if (requiredIds.isNotEmpty) {
        final page = await widget.library.shelfPage(
          requiredIds.toList(growable: false),
        );
        if (!mounted || ticket != generation) return;
        for (final book in page) {
          if (requiredIds.contains(book.id)) added[book.id] = book;
        }
      }
      final wasSelecting = _selecting;
      setState(() {
        if (reset) _clearPage();
        _books.addAll(added);
        _appendPage(events);
        if (reset) {
          if (widget.history) {
            _selected.clear();
            _pickingHistory = false;
          } else {
            _selected.removeWhere((key) => !_byKey.containsKey(key));
          }
        }
        more = events.length == pageSize;
      });
      if (wasSelecting && !_selecting) widget.onSelectionChanged?.call(false);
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

  Future<void> _deleteSelectedHistory(List<ChapterActivity> events) async {
    final library = widget.library;
    if (_busy || library is! HistorySelectionRepository || events.isEmpty) {
      return;
    }
    final ticket = generation;
    final byBook = _groupByNovel;
    final s = context.l10n;
    final confirmed = await confirmReaderAction(
      context,
      s.activityDeleteSelected,
      byBook ? s.activityDeleteBooksDetail : s.activityDeleteVisitsDetail,
      action: s.clear,
    );
    if (!mounted ||
        !confirmed ||
        ticket != generation ||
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
      if (!mounted || library != widget.library) return;
      _clearSelection();
      widget.onChanged();
      if (mounted) await _load(reset: true);
    } catch (_) {
      if (mounted) notify(context, context.l10n.activityDeleteFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refresh() async {
    if (_busy || _selecting) return;
    if (widget.history) {
      await _load(reset: true);
      return;
    }
    final filter = _filter;
    if (filter.kind == ActivityFilterKind.all) {
      await widget.onRefresh();
    } else {
      final refresh = widget.onRefreshBooks;
      if (refresh == null) {
        await _load(reset: true);
        return;
      }
      final library = widget.library;
      setState(() => _busy = true);
      try {
        final ids = filter.kind == ActivityFilterKind.category
            ? await library.members(filter.categoryId!)
            : (await library.queryShelf(
                ShelfView(overrides: const {ShelfDisplay.hideCategorized}),
              )).ids;
        if (!mounted || library != widget.library || filter != _filter) return;
        if (ids.isEmpty) {
          notify(context, context.l10n.noNewChapters);
        } else {
          await refresh(ids);
        }
      } catch (_) {
        if (mounted) notify(context, context.l10n.shelfCategoryUpdateFailed);
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }
    if (!mounted) return;
    await _loadCategories(reloadOnReset: false);
    if (!mounted) return;
    await _load(reset: true);
  }

  Future<void> _clear([Book? book]) async {
    final s = context.l10n;
    final yes = await confirmReaderAction(
      context,
      book == null ? s.activityClearTitle : s.activityRemoveTitle,
      book == null ? s.activityClearDetail : s.activityRemoveDetail(book.title),
      action: s.clear,
    );
    if (!yes || !mounted) return;
    try {
      await widget.library.clearHistory(id: book?.id);
      if (mounted) await _load(reset: true);
    } catch (_) {
      if (mounted) notify(context, context.l10n.activityFailed);
    }
  }

  Future<void> _removeHistoryRow(Book book, ChapterActivity event) async {
    if (_busy) return;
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
    if (choice == null || !mounted) return;
    setState(() => _busy = true);
    try {
      switch (choice) {
        case _HistoryRemoveChoice.chapter:
          await widget.library.removeHistoryEntry(book.id, event.index);
        case _HistoryRemoveChoice.book:
          await widget.library.clearHistory(id: book.id);
      }
      if (mounted) await _load(reset: true);
    } catch (_) {
      if (mounted) notify(context, context.l10n.activityFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showHistoryActions(Book book, ChapterActivity event) async {
    if (_busy) return;
    triggerHaptic(context);
    final s = context.l10n;
    final action = await sheet<String>(
      context,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.menu_book_outlined),
            title: Text(s.activityGoToChapter),
            onTap: () => Navigator.pop(context, 'open'),
          ),
          ListTile(
            leading: const Icon(Icons.info_outline_rounded),
            title: Text(s.activityViewDetails),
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
    if (action == null || !mounted) return;
    switch (action) {
      case 'open':
        await widget.open(book, event.available ? event.index : null);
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
        if (!mounted || !yes) return;
        setState(() => _busy = true);
        try {
          await widget.library.removeHistoryEntry(book.id, event.index);
          if (mounted) await _load(reset: true);
        } catch (_) {
          if (mounted) notify(context, context.l10n.activityFailed);
        } finally {
          if (mounted) setState(() => _busy = false);
        }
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
    final history = widget.history;
    final selecting = _selecting;
    final filtered = !history && _filter.kind != ActivityFilterKind.all;
    final canDownload = !history && _downloads?.library == widget.library;
    final books = _books;
    final selectedEvents = <ChapterActivity>[];
    final selectedCounts = <int, int>{};
    for (final key in _selected) {
      final event = _byKey[key];
      if (event == null || !books.containsKey(event.bookId)) continue;
      selectedEvents.add(event);
      if (!history) {
        final day = _dayKey(_date(event));
        selectedCounts[day] = (selectedCounts[day] ?? 0) + 1;
      }
    }
    final hasVisibleMissing = canDownload && _hasMissing;
    final historyFiltered = _historyFiltered;
    final showClear =
        history &&
        !selecting &&
        !_searching &&
        !historyFiltered &&
        items.isNotEmpty;
    final dateFiltered = history && _dateFilter != _HistoryDateFilter.allTime;
    final now = DateTime.now();
    final type = Theme.of(context).textTheme;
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
              selectAll: () => _selectAll(books),
              invert: () => _invertSelection(books),
              between: () => _selectBetween(books),
            )
          else if (history && _searching)
            HomeToolbar(
              s.history,
              hint: s.activitySearchHistory,
              controller: _searchController,
              onSearch: _onSearchChanged,
              onSubmit: _applySearchNow,
              onClose: _closeSearch,
              onClear: _searchController.text.isEmpty ? null : _clearSearchText,
            )
          else
            HomeToolbar(
              history ? s.history : s.updates,
              actions: [
                if (history) ...[
                  IconButton(
                    tooltip: s.search,
                    onPressed: _busy ? null : _openSearch,
                    icon: const Icon(Icons.search_rounded),
                  ),
                  PopupMenuButton<_HistoryDateFilter>(
                    tooltip: s.filter,
                    icon: Icon(
                      Icons.filter_list_rounded,
                      color: dateFiltered
                          ? Theme.of(context).colorScheme.primary
                          : null,
                    ),
                    onSelected: _selectDateFilter,
                    itemBuilder: (context) => [
                      PopupMenuItem(
                        value: _HistoryDateFilter.allTime,
                        child: _filterOption(
                          context,
                          s.activityAllTime,
                          _dateFilter == _HistoryDateFilter.allTime,
                        ),
                      ),
                      PopupMenuItem(
                        value: _HistoryDateFilter.today,
                        child: _filterOption(
                          context,
                          s.today,
                          _dateFilter == _HistoryDateFilter.today,
                        ),
                      ),
                      PopupMenuItem(
                        value: _HistoryDateFilter.yesterday,
                        child: _filterOption(
                          context,
                          s.yesterday,
                          _dateFilter == _HistoryDateFilter.yesterday,
                        ),
                      ),
                      PopupMenuItem(
                        value: _HistoryDateFilter.past7Days,
                        child: _filterOption(
                          context,
                          s.activityPast7Days,
                          _dateFilter == _HistoryDateFilter.past7Days,
                        ),
                      ),
                    ],
                  ),
                  PopupMenuButton<_HistoryMenuAction>(
                    tooltip: s.moreOptions,
                    icon: const Icon(Icons.more_vert_rounded),
                    onSelected: (action) {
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
                      if (items.isNotEmpty) ...[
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
                if (!history)
                  PopupMenuButton<ActivityFilter>(
                    tooltip: s.activityFilterCategory,
                    icon: Icon(
                      Icons.filter_list_rounded,
                      color: filtered
                          ? Theme.of(context).colorScheme.primary
                          : null,
                    ),
                    onSelected: _selectFilter,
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
                  ),
                if (!history && hasVisibleMissing)
                  IconButton(
                    tooltip: more
                        ? s.activityDownloadLoaded
                        : s.activityDownloadUpdates,
                    onPressed: (loading || _busy)
                        ? null
                        : () => _downloadBatch(items, books),
                    icon: const Icon(Icons.download_outlined),
                  ),
                if (!history)
                  IconButton(
                    tooltip: s.refresh,
                    onPressed: (loading || _busy) ? null : _refresh,
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                if (!history && items.isNotEmpty)
                  IconButton(
                    tooltip: s.activityClearUpdates,
                    onPressed: (loading || _busy) ? null : _clearUpdates,
                    icon: const Icon(Icons.delete_outline_rounded),
                  ),
              ],
            ),
          if (loading && items.isEmpty) const LoadingBar(),
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                items.isEmpty && !more && !loading && !failed
                    ? EmptyPanel(
                        title: history
                            ? historyFiltered
                                  ? s.activityNoHistoryMatches
                                  : s.activityNoHistory
                            : s.activityNoUpdates,
                        message: history
                            ? historyFiltered
                                  ? s.activityFilteredHistoryHint
                                  : s.emptyHistoryHint
                            : filtered
                            ? s.activityFilteredUpdatesHint
                            : s.activityUpdatesHint,
                        icon: history
                            ? historyFiltered
                                  ? Icons.search_off_rounded
                                  : Icons.history_rounded
                            : Icons.notifications_none_rounded,
                        action: filtered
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
                      )
                    : RefreshIndicator(
                        onRefresh: _refresh,
                        child: ListView.builder(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: EdgeInsets.only(
                            bottom: showClear ? 92 : Space.section,
                          ),
                          itemCount: items.length + 1,
                          itemBuilder: (context, i) {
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
                            final queued = canDownload && _queued.contains(row);
                            final date = _date(event);
                            final historyBucket = history
                                ? _historyBucket(date, now)
                                : null;
                            final first =
                                history && _relativeTime != RelativeTimeMode.off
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
                            final muted =
                                !history && event.wasRead && !isSelected;
                            final colors = Theme.of(context).colorScheme;
                            Widget tile(FocusNode? focusNode) => ColoredBox(
                              color: isSelected
                                  ? Theme.of(context)
                                        .colorScheme
                                        .secondaryContainer
                                        .withValues(alpha: 0.45)
                                  : Colors.transparent,
                              child: InkWell(
                                focusNode: focusNode,
                                onTap: selecting
                                    ? () => _toggleSelection(row)
                                    : adding
                                    ? null
                                    : () => widget.open(
                                        book,
                                        event.available ? event.index : null,
                                      ),
                                onLongPress: selecting
                                    ? () => _toggleSelection(row)
                                    : history
                                    ? () => _showHistoryActions(book, event)
                                    : () => widget.open(book, null),
                                child: Padding(
                                  padding: const EdgeInsetsDirectional.fromSTEB(
                                    16,
                                    8,
                                    4,
                                    8,
                                  ),
                                  child: Row(
                                    children: [
                                      GestureDetector(
                                        onTap: selecting
                                            ? () => _toggleSelection(row)
                                            : () => widget.open(book, null),
                                        child: BookCover(
                                          book: book,
                                          library: widget.library,
                                          width: 46,
                                        ),
                                      ),
                                      const SizedBox(width: Space.md),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              book.title,
                                              style: type.titleMedium?.copyWith(
                                                color: muted
                                                    ? colors.onSurfaceVariant
                                                    : colors.onSurface,
                                                fontWeight: history
                                                    ? FontWeight.w600
                                                    : FontWeight.w500,
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                            Text(
                                              event.title,
                                              maxLines: history ? 1 : 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: type.bodyMedium?.copyWith(
                                                color: Theme.of(context)
                                                    .colorScheme
                                                    .onSurfaceVariant,
                                              ),
                                            ),
                                            if (history)
                                              Row(
                                                children: [
                                                  Icon(
                                                    Icons.schedule_rounded,
                                                    size: 14,
                                                    color: Theme.of(context)
                                                        .colorScheme
                                                        .primary,
                                                  ),
                                                  const SizedBox(width: 4),
                                                  Expanded(
                                                    child: Text(
                                                      event.available
                                                          ? _historyTimestamp(
                                                              context,
                                                              date,
                                                              historyBucket!,
                                                            )
                                                          : s.activityUnavailable,
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: type.bodySmall
                                                          ?.copyWith(
                                                            color:
                                                                event.available
                                                                ? Theme.of(
                                                                        context,
                                                                      )
                                                                      .colorScheme
                                                                      .primary
                                                                : null,
                                                          ),
                                                    ),
                                                  ),
                                                ],
                                              )
                                            else
                                              Text(
                                                event.available
                                                    ? TimeOfDay.fromDateTime(
                                                        date,
                                                      ).format(context)
                                                    : s.activityUnavailable,
                                                style: type.bodySmall,
                                              ),
                                          ],
                                        ),
                                      ),
                                      if (!history || selecting)
                                        Semantics(
                                          label: isSelected
                                              ? s.selectionRemoveItem
                                              : s.selectionAddItem,
                                          child: Checkbox(
                                            value: isSelected,
                                            onChanged: _busy
                                                ? null
                                                : (_) => _toggleSelection(row),
                                          ),
                                        ),
                                      if (history && !selecting) ...[
                                        IconButton.filled(
                                          icon: const Icon(
                                            Icons.play_arrow_rounded,
                                          ),
                                          tooltip: s.resume,
                                          onPressed: _busy
                                              ? null
                                              : () => widget.open(
                                                  book,
                                                  event.available
                                                      ? event.index
                                                      : null,
                                                ),
                                        ),
                                        IconButton(
                                          icon: const Icon(
                                            Icons.delete_outline,
                                          ),
                                          tooltip: s.activityRemove,
                                          onPressed: _busy
                                              ? null
                                              : () => _removeHistoryRow(
                                                  book,
                                                  event,
                                                ),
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
                                          onPressed: _busy
                                              ? null
                                              : () async {
                                                  try {
                                                    await widget.library
                                                        .markRead(
                                                          book.id,
                                                          event.index,
                                                          !event.wasRead,
                                                        );
                                                    if (mounted) {
                                                      widget.onChanged();
                                                    }
                                                  } catch (_) {
                                                    if (context.mounted) {
                                                      notify(
                                                        context,
                                                        context
                                                            .l10n
                                                            .activityChapterFailed,
                                                      );
                                                    }
                                                  }
                                                },
                                        ),
                                        if (event.available)
                                          SizedBox.square(
                                            dimension: Space.target,
                                            child: Icon(
                                              Icons
                                                  .check_circle_outline_rounded,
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
                                            onPressed: (adding || _busy)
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
                                  ),
                                ),
                              ),
                            );
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (first && !history)
                                  _updateHeader(date, selectedCounts)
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
                                    onSelect: _busy
                                        ? null
                                        : () => _toggleSelection(row),
                                    builder: tile,
                                  ),
                              ],
                            );
                          },
                        ),
                      ),
                if (showClear)
                  PositionedDirectional(
                    bottom: Space.lg,
                    end: Space.lg,
                    child: FloatingActionButton(
                      heroTag: null,
                      backgroundColor: Theme.of(context)
                          .colorScheme
                          .errorContainer,
                      foregroundColor: Theme.of(context)
                          .colorScheme
                          .onErrorContainer,
                      tooltip: s.activityClear,
                      onPressed: _busy || loading ? null : () => _clear(),
                      child: const Icon(Icons.delete_sweep_rounded),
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
                        selectedEvents.isEmpty ||
                        selectedEvents.length != _selected.length ||
                        selectedEvents.length > 5000
                    ? null
                    : () => _deleteSelectedHistory(selectedEvents),
                icon: const Icon(Icons.delete_outline_rounded),
                label: Text(
                  selectedEvents.length > 5000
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
                          onPressed: _busy
                              ? null
                              : () => _downloadBatch(
                                  _selectedInDisplayOrder,
                                  books,
                                ),
                        ),
                      IconButton(
                        tooltip: s.bookmark,
                        icon: const Icon(Icons.bookmark_add_outlined),
                        onPressed: _busy
                            ? null
                            : () => _changeSelected(bookmarked: true),
                      ),
                      IconButton(
                        tooltip: s.readerRemoveBookmark,
                        icon: const Icon(Icons.bookmark_remove_outlined),
                        onPressed: _busy
                            ? null
                            : () => _changeSelected(bookmarked: false),
                      ),
                      if (selectedEvents.any((e) => !e.wasRead))
                        IconButton(
                          tooltip: s.markAsRead,
                          icon: const Icon(Icons.done_rounded),
                          onPressed: _busy
                              ? null
                              : () => _changeSelected(read: true),
                        ),
                      if (selectedEvents.any((e) => e.wasRead))
                        IconButton(
                          tooltip: s.markAsUnread,
                          icon: const Icon(Icons.remove_done_rounded),
                          onPressed: _busy
                              ? null
                              : () => _changeSelected(read: false),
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
