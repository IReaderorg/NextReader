import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../downloads/domain/downloads.dart';
import '../../downloads/domain/source_library.dart';
import '../../downloads/download_services.dart';
import '../../downloads/download_actions.dart';
import '../domain/library.dart';
import 'book_cover.dart';
import 'chapter_actions/chapter_bar.dart';
import 'selection_shortcut.dart';

typedef OpenChapter = Future<void> Function(Book book, int? chapter);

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
  });
  final bool history;
  final LibraryRepository library;
  final List<Book> books;
  final OpenChapter open;
  final VoidCallback onChanged;
  final Future<void> Function() onRefresh;
  final ValueChanged<bool>? onSelectionChanged;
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
  bool _replacing = false;
  bool _busy = false;
  ActivityFilter _filter = const ActivityFilter.all();
  List<Collection> _categories = const [];
  int _categoriesGeneration = 0;
  int generation = 0;
  bool loading = false, more = true, failed = false;
  bool get _selecting => !widget.history && _selected.isNotEmpty;
  @override
  void initState() {
    super.initState();
    if (!widget.history) unawaited(_loadCategories());
    _load(reset: true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final downloads = context
        .dependOnInheritedWidgetOfExactType<DownloadScope>()
        ?.downloads;
    if (_downloads != downloads) _stopWatching();
    _downloads = downloads;
  }

  @override
  void didUpdateWidget(ActivityPage old) {
    super.didUpdateWidget(old);
    final replaced =
        old.history != widget.history || old.library != widget.library;
    if (replaced) {
      final wasSelecting = _selecting;
      _selected.clear();
      _filter = const ActivityFilter.all();
      _categories = const [];
      _categoriesGeneration++;
      _stopWatching();
      items.clear();
      if (wasSelecting) widget.onSelectionChanged?.call(false);
    }
    if (replaced || old.books != widget.books) {
      if (!widget.history) unawaited(_loadCategories());
      _load(reset: true);
    }
  }

  @override
  void dispose() {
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

  Future<void> _load({bool reset = false}) async {
    if (!reset && (loading || !more)) return;
    final ticket = reset ? ++generation : generation;
    final filter = widget.history ? const ActivityFilter.all() : _filter;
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

  DateTime _date(ChapterActivity event) =>
      DateTime.fromMillisecondsSinceEpoch((event.time * 1000).round());
  String _day(BuildContext context, DateTime stamp) {
    final now = DateTime.now();
    if (DateUtils.isSameDay(now, stamp)) return context.l10n.today;
    if (DateUtils.isSameDay(
      DateTime(now.year, now.month, now.day - 1),
      stamp,
    )) {
      return context.l10n.yesterday;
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
    final type = Theme.of(context).textTheme;
    return PopScope(
      canPop: !selecting && !_busy,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && selecting && !_busy) _clearSelection();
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
          else
            HomeToolbar(
              history ? s.history : s.updates,
              actions: [
                if (history && items.isNotEmpty)
                  IconButton(
                    tooltip: s.activityClear,
                    onPressed: () => _clear(),
                    icon: const Icon(Icons.delete_outline_rounded),
                  ),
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
          if (loading && items.isEmpty) const LinearProgressIndicator(),
          Expanded(
            child: items.isEmpty && !loading && !failed
                ? EmptyPanel(
                    title: history ? s.activityNoHistory : s.activityNoUpdates,
                    message: history
                        ? s.emptyHistoryHint
                        : filtered
                        ? s.activityFilteredUpdatesHint
                        : s.activityUpdatesHint,
                    icon: history
                        ? Icons.history_rounded
                        : Icons.notifications_none_rounded,
                    action: filtered
                        ? TextButton(
                            onPressed: () =>
                                _selectFilter(const ActivityFilter.all()),
                            child: Text(s.activityAllCategories),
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
                            return const Center(
                              child: CircularProgressIndicator(),
                            );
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
                        final first =
                            i == 0 ||
                            !DateUtils.isSameDay(date, _date(items[i - 1]));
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
                                  if (history)
                                    IconButton(
                                      icon: const Icon(Icons.delete_outline),
                                      tooltip: s.activityRemove,
                                      onPressed: () => _clear(book),
                                    )
                                  else if (!selecting) ...[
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
                            if (first) SectionHeader(_day(context, date)),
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
