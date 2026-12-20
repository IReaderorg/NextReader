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
  });
  final bool history;
  final LibraryRepository library;
  final List<Book> books;
  final OpenChapter open;
  final VoidCallback onChanged;
  final Future<void> Function() onRefresh;
  @override
  State<ActivityPage> createState() => _ActivityPageState();
}

class _ActivityPageState extends State<ActivityPage> {
  static const pageSize = 60;
  final items = <ChapterActivity>[];
  final _adding = <(int, int)>{};
  final _queued = <(int, int)>{};
  StreamSubscription<void>? _changes;
  SourceLibrary? _downloads;
  bool _replacing = false;
  ActivityFilter _filter = const ActivityFilter.all();
  List<Collection> _categories = const [];
  int _categoriesGeneration = 0;
  int generation = 0;
  bool loading = false, more = true, failed = false;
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
      _filter = const ActivityFilter.all();
      _categories = const [];
      _categoriesGeneration++;
      _stopWatching();
      items.clear();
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

  Future<void> _download(Book book, ChapterActivity event) async {
    final service = _downloads;
    final row = (book.id, event.index);
    if (service == null ||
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

  void _selectFilter(ActivityFilter next) {
    if (next == _filter) return;
    setState(() {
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
      setState(() {
        if (reset) items.clear();
        items.addAll(events);
        more = events.length == pageSize;
      });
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
    final filtered = !history && _filter.kind != ActivityFilterKind.all;
    final canDownload = !history && _downloads?.library == widget.library;
    final books = {for (final b in widget.books) b.id: b};
    final type = Theme.of(context).textTheme;
    return Column(
      children: [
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
            IconButton(
              tooltip: s.refresh,
              onPressed: loading ? null : _refresh,
              icon: const Icon(Icons.refresh_rounded),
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
                      final adding =
                          canDownload &&
                          !event.available &&
                          (_replacing || _adding.contains(row));
                      final queued = canDownload && _queued.contains(row);
                      final date = _date(event);
                      final first =
                          i == 0 ||
                          !DateUtils.isSameDay(date, _date(items[i - 1]));
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (first) SectionHeader(_day(context, date)),
                          InkWell(
                            onTap: adding
                                ? null
                                : () => widget.open(
                                    book,
                                    event.available ? event.index : null,
                                  ),
                            onLongPress: () => widget.open(book, null),
                            child: Padding(
                              padding: const EdgeInsetsDirectional.fromSTEB(
                                16,
                                8,
                                4,
                                8,
                              ),
                              child: Row(
                                children: [
                                  BookCover(
                                    book: book,
                                    library: widget.library,
                                    width: 46,
                                  ),
                                  const SizedBox(width: Space.md),
                                  Expanded(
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
                                  if (history)
                                    IconButton(
                                      icon: const Icon(Icons.delete_outline),
                                      tooltip: s.activityRemove,
                                      onPressed: () => _clear(book),
                                    )
                                  else
                                    IconButton(
                                      icon: Icon(
                                        event.wasRead
                                            ? Icons.done_all_rounded
                                            : Icons.done_rounded,
                                      ),
                                      tooltip: event.wasRead
                                          ? s.markAsUnread
                                          : s.markAsRead,
                                      onPressed: () async {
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
                                  if (!history && event.available)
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
                                      onPressed: adding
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
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }
}
