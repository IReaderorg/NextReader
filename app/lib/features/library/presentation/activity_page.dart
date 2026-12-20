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
import 'book_cover.dart';
import 'chapter_actions/chapter_bar.dart';
import 'selection_shortcut.dart';

typedef OpenChapter = Future<void> Function(Book book, int? chapter);

enum _HistoryDateFilter { allTime, today, yesterday, past7Days }

enum _HistoryBucket { today, yesterday, weekly, earlier }

enum _HistoryMenuAction { groupByNovel, refresh, clearAll }

enum _HistoryRemoveChoice { chapter, book }

class ActivityPage extends StatefulWidget {
  const ActivityPage({
    super.key,
    required this.history,
    required this.library,
    required this.books,
    required this.open,
    required this.onChanged,
    required this.onRefresh,
    this.onSelectionChanged,
    this.onSearchingChanged,
  });
  final bool history;
  final LibraryRepository library;
  final List<Book> books;
  final OpenChapter open;
  final VoidCallback onChanged;
  final Future<void> Function() onRefresh;
  final ValueChanged<bool>? onSelectionChanged;
  final ValueChanged<bool>? onSearchingChanged;
  @override
  State<ActivityPage> createState() => _ActivityPageState();
}

class _ActivityPageState extends State<ActivityPage> {
  static const pageSize = 60;
  final items = <ChapterActivity>[];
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
  bool get _selecting => !widget.history && _selected.isNotEmpty;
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
      items.clear();
      if (wasSelecting) widget.onSelectionChanged?.call(false);
      if (wasSearching) widget.onSearchingChanged?.call(false);
    }
    if (replaced || old.books != widget.books) {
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
    _queued.removeWhere(
      (row) =>
          queue.issue != null ||
          !queue.jobs.any(
            (job) => job.bookId == row.$1 && job.state == DownloadState.queued,
          ),
    );
    if (_queued.length == before) return;
    if (_queued.isEmpty) _stopWatching();
    if (queue.issue case final issue?) {
      notify(context, context.l10n.queueIssue(issue));
    }
    setState(() {});
    widget.onChanged();
  }

  void _changeSelection(VoidCallback edit) {
    final before = _selecting;
    setState(edit);
    if (before != _selecting) widget.onSelectionChanged?.call(_selecting);
  }

  void _clearSelection() {
    if (_selected.isEmpty) return;
    _changeSelection(_selected.clear);
  }

  void _toggleSelection((int, int) row) {
    if (_busy || widget.history) return;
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
    if (_busy || widget.history) return;
    _changeSelection(() => _selected.addAll(_visibleKeys(books)));
  }

  void _invertSelection(Map<int, Book> books) {
    if (_busy || widget.history) return;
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
    if (_busy || widget.history || _selected.length < 2) return;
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
          items.clear();
        }
      });
      if (missingSelected && reloadOnReset) {
        await _load(reset: true);
      }
    } catch (_) {
      // Keep the last known category list so Updates stays usable.
    }
  }

  Future<void> _downloadBatch(
    List<ChapterActivity> targets,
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
    Object? firstFailure;
    try {
      for (final entry in grouped.entries) {
        if (!mounted || !current()) return;
        final book = books[entry.key];
        if (book == null) continue;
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
        }
      }
    } catch (error) {
      firstFailure ??= error;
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
    if (queuedCount > 0) {
      notify(context, s.downloadQueuedChapters(queuedCount));
    } else if (firstFailure is DownloadFailure) {
      notify(context, s.failure(firstFailure));
    } else if (firstFailure != null) {
      notify(context, s.problem(firstFailure));
    } else if (unavailable > 0) {
      notify(context, s.downloadUnavailable);
    }
  }

  Future<void> _changeSelected({bool? read, bool? bookmarked}) async {
    if (!_selecting || _busy || _replacing) return;
    final grouped = <int, List<int>>{};
    for (final row in _selected) {
      grouped.putIfAbsent(row.$1, () => []).add(row.$2);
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
        bookmarked == true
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
      s.activityClearUpdatesDetail,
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
    if (next == _filter) return;
    _changeSelection(() {
      _selected.clear();
      _filter = next;
      items.clear();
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
      items.clear();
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
      items.clear();
    });
    if (wasSearching) widget.onSearchingChanged?.call(false);
    _load(reset: true);
  }

  Future<void> _toggleGroupByNovel() async {
    if (!widget.history || _busy) return;
    final next = !_groupByNovel;
    setState(() {
      _groupByNovel = next;
      items.clear();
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
        offset: reset ? 0 : items.length,
        limit: pageSize,
        filter: filter,
      );
      if (!mounted || ticket != generation) return;
      final wasSelecting = _selecting;
      setState(() {
        if (reset) {
          items.clear();
          items.addAll(events);
          final present = {for (final e in events) (e.bookId, e.index)};
          _selected.retainAll(present);
        } else {
          items.addAll(events);
        }
        more = events.length == pageSize;
      });
      if (wasSelecting && !_selecting) widget.onSelectionChanged?.call(false);
    } catch (_) {
      if (mounted && ticket == generation) {
        setState(() {
          // A failed refresh must retry offset zero. A failed append keeps its page.
          if (reset) items.clear();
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

  Future<void> _refresh() async {
    if (widget.history) {
      await _load(reset: true);
      return;
    }
    await widget.onRefresh();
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
      case 'remove_chapter':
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
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(stamp.year, stamp.month, stamp.day);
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
    final books = {for (final b in widget.books) b.id: b};
    final selectedEvents = [
      for (final event in items)
        if (_selected.contains((event.bookId, event.index)) &&
            books.containsKey(event.bookId))
          event,
    ];
    final hasVisibleMissing =
        canDownload &&
        items.any((e) => !e.available && books.containsKey(e.bookId));
    final historyFiltered = _historyFiltered;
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
                  if (items.isNotEmpty)
                    IconButton(
                      tooltip: s.activityClear,
                      onPressed: _busy ? null : () => _clear(),
                      icon: const Icon(Icons.delete_outline_rounded),
                    ),
                  PopupMenuButton<_HistoryMenuAction>(
                    tooltip: s.moreOptions,
                    icon: const Icon(Icons.more_vert_rounded),
                    onSelected: (action) {
                      switch (action) {
                        case _HistoryMenuAction.groupByNovel:
                          unawaited(_toggleGroupByNovel());
                        case _HistoryMenuAction.refresh:
                          unawaited(_refresh());
                        case _HistoryMenuAction.clearAll:
                          unawaited(_clear());
                      }
                    },
                    itemBuilder: (context) => [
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
                    tooltip: s.activityDownloadUpdates,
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
            child: items.isEmpty && !loading && !failed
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
                      padding: const EdgeInsets.only(bottom: Space.section),
                      itemCount: items.length + 1,
                      itemBuilder: (context, i) {
                        if (i == items.length) {
                          if (loading) {
                            return const Center(child: LoadingSpinner());
                          }
                          if (!failed && !more) return const SizedBox.shrink();
                          return Center(
                            child: TextButton(
                              onPressed: () => _load(reset: items.isEmpty),
                              child: Text(failed ? s.retry : s.activityMore),
                            ),
                          );
                        }
                        final event = items[i];
                        final book = books[event.bookId];
                        if (book == null) return const SizedBox.shrink();
                        final row = (book.id, event.index);
                        final isSelected = !history && _selected.contains(row);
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
                                      _historyBucket(_date(items[i - 1]), now)
                            : i == 0 ||
                                  !DateUtils.isSameDay(
                                    date,
                                    _date(items[i - 1]),
                                  );
                        final textOpacity =
                            !history && event.wasRead && !isSelected
                            ? 0.6
                            : 1.0;
                        Widget tile(FocusNode? focusNode) => ColoredBox(
                          color: isSelected
                              ? Theme.of(context).colorScheme.secondaryContainer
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
                                    child: Opacity(
                                      opacity: textOpacity,
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            book.title,
                                            style: type.titleMedium,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          Text(
                                            event.title,
                                            maxLines: 1,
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
                                                          color: event.available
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
                                                  ? TimeOfDay.fromDateTime(date)
                                                        .format(context)
                                                  : s.activityUnavailable,
                                              style: type.bodySmall,
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  if (!history)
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
                                  if (history) ...[
                                    IconButton.filledTonal(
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
                                      icon: const Icon(Icons.delete_outline),
                                      tooltip: s.activityRemove,
                                      onPressed: _busy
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
                                      onPressed: _busy
                                          ? null
                                          : () async {
                                              try {
                                                await widget.library.markRead(
                                                  book.id,
                                                  event.index,
                                                  !event.wasRead,
                                                );
                                                if (mounted) widget.onChanged();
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
                            if (first)
                              SectionHeader(
                                history && _relativeTime != RelativeTimeMode.off
                                    ? _historyBucketLabel(
                                        context,
                                        historyBucket!,
                                      )
                                    : _day(context, date),
                              ),
                            if (history)
                              tile(null)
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
          ),
          if (selecting)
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
                              : () => _downloadBatch(selectedEvents, books),
                        ),
                      IconButton(
                        tooltip: s.bookmark,
                        icon: const Icon(Icons.bookmark_add_outlined),
                        onPressed: _busy
                            ? null
                            : () => _changeSelected(bookmarked: true),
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
