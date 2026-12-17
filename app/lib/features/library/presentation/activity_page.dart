import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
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
  int generation = 0;
  bool loading = false, more = true, failed = false;
  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  @override
  void didUpdateWidget(ActivityPage old) {
    super.didUpdateWidget(old);
    if (old.history != widget.history || old.books != widget.books) {
      _load(reset: true);
    }
  }

  Future<void> _load({bool reset = false}) async {
    if (!reset && (loading || !more)) return;
    final ticket = ++generation;
    setState(() {
      loading = true;
      failed = false;
    });
    try {
      final events = await widget.library.activity(
        history: widget.history,
        offset: reset ? 0 : items.length,
        limit: pageSize,
      );
      if (!mounted || ticket != generation) return;
      setState(() {
        if (reset) items.clear();
        items.addAll(events);
        more = events.length == pageSize;
      });
    } catch (_) {
      if (mounted && ticket == generation) setState(() => failed = true);
    } finally {
      if (mounted && ticket == generation) setState(() => loading = false);
    }
  }

  Future<void> _refresh() =>
      widget.history ? _load(reset: true) : widget.onRefresh();

  Future<void> _clear([Book? book]) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(book == null ? 'Clear history?' : 'Remove from history?'),
        content: Text(
          book == null
              ? 'This clears reading history for all books. Progress and bookmarks stay on your device.'
              : 'Clear the reading history for “${book.title}”? Your progress is kept.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.clear),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    try {
      await widget.library.clearHistory(id: book?.id);
      if (mounted) await _load(reset: true);
    } catch (_) {
      if (mounted) notify(context, 'Could not update history.');
    }
  }

  DateTime _date(ChapterActivity event) =>
      DateTime.fromMillisecondsSinceEpoch((event.time * 1000).round());
  String _day(BuildContext context, DateTime stamp) {
    final now = DateTime.now();
    if (DateUtils.isSameDay(now, stamp)) return 'Today';
    if (DateUtils.isSameDay(
      DateTime(now.year, now.month, now.day - 1),
      stamp,
    )) {
      return 'Yesterday';
    }
    return MaterialLocalizations.of(context).formatMediumDate(stamp);
  }

  @override
  Widget build(BuildContext context) {
    final history = widget.history;
    final books = {for (final b in widget.books) b.id: b};
    final type = Theme.of(context).textTheme;
    return Column(
      children: [
        HomeToolbar(
          history ? context.l10n.history : context.l10n.updates,
          actions: [
            if (history && items.isNotEmpty)
              IconButton(
                tooltip: 'Clear history',
                onPressed: () => _clear(),
                icon: const Icon(Icons.delete_outline_rounded),
              ),
            IconButton(
              tooltip: context.l10n.refresh,
              onPressed: loading ? null : _refresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        if (loading && items.isEmpty) const LinearProgressIndicator(),
        Expanded(
          child: items.isEmpty && !loading && !failed
              ? EmptyPanel(
                  title: history ? 'No reading history' : 'No recent updates',
                  message: history
                      ? 'Open a chapter to find it here later.'
                      : 'New chapters added to your library will appear here.',
                  icon: history
                      ? Icons.history_rounded
                      : Icons.notifications_none_rounded,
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
                            child: Text(failed ? 'Retry' : 'Load more'),
                          ),
                        );
                      }
                      final event = items[i];
                      final book = books[event.bookId];
                      if (book == null) return const SizedBox.shrink();
                      final date = _date(event);
                      final first =
                          i == 0 ||
                          !DateUtils.isSameDay(date, _date(items[i - 1]));
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (first) SectionHeader(_day(context, date)),
                          InkWell(
                            onTap: () => widget.open(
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
                                              : 'Text unavailable',
                                          style: type.bodySmall,
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (history)
                                    IconButton(
                                      icon: const Icon(Icons.delete_outline),
                                      tooltip: 'Remove from history',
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
                                          ? 'Mark as unread'
                                          : 'Mark as read',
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
                                              'Could not update this chapter.',
                                            );
                                          }
                                        }
                                      },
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
