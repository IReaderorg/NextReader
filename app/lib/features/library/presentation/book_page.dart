import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../settings.dart';
import '../../reader/presentation/reader_page.dart';
import '../../reader/presentation/notebook/notebook.dart';
import '../../tracking/tracking.dart';
import '../../downloads/domain/source_library.dart';
import '../../migration/domain/migration.dart';
import '../../migration/presentation/migration_dialog.dart';
import '../domain/library.dart';
import '../../downloads/download_services.dart';
import '../../downloads/domain/linked_library.dart';
import '../../downloads/presentation/downloads_page.dart';
import '../../sources/domain/source.dart';
import 'book_header.dart';
import 'book_cover.dart';
import 'collections_sheet.dart';

typedef _BookData = ({
  List<ChapterInfo> rows,
  LinkedBook? link,
  MigrationOrigin? origin,
});

class BookPage extends StatefulWidget {
  const BookPage({
    super.key,
    required this.book,
    required this.library,
    required this.settings,
  });
  final Book book;
  final LinkedLibrary library;
  final ReadingPreferences settings;

  @override
  State<BookPage> createState() => _BookPageState();
}

class _BookPageState extends State<BookPage> {
  late Book book = widget.book;
  late final service = DownloadScope.of(context);
  late Future<_BookData> data = _load();
  late final StreamSubscription<void> _subscription;
  bool downloading = false;
  late Future<bool> tracked;

  void _checkTracking() {
    final status = isTracked(book.id);
    setState(() => tracked = status);
  }

  Future<_BookData> _load() async {
    final (rows, link, origin) = await (
      widget.library.contents(book.id),
      widget.library.linkedBook(book.id),
      service.migrationOrigin(book.id),
    ).wait;
    return (rows: rows, link: link, origin: origin);
  }

  @override
  void initState() {
    super.initState();
    tracked = isTracked(book.id);
    trackingChanges.addListener(_checkTracking);
    downloading = service.queue.jobs.any((j) => j.bookId == book.id);
    _subscription = service.queue.changes.listen((_) {
      if (!mounted) return;
      final active = service.queue.jobs.any((j) => j.bookId == book.id);
      if (downloading != active) {
        setState(() => downloading = active);
        if (!active) unawaited(_refresh());
      }
    });
    unawaited(
      service.queue.load().catchError((Object _) {
        if (mounted) notify(context, 'Could not open downloads.');
      }),
    );
  }

  @override
  void dispose() {
    trackingChanges.removeListener(_checkTracking);
    unawaited(_subscription.cancel());
    super.dispose();
  }

  bool marked = false;
  String query = '';
  bool busy = false;

  Future<void> _open(
    List<ChapterInfo> parts,
    int start, {
    NotebookTarget? focus,
  }) async {
    await openChapter(
      context,
      book: book,
      library: widget.library,
      settings: widget.settings,
      index: start,
      chapters: parts,
      focus: focus,
    );
    if (mounted) await _refresh();
  }

  Future<void> _refresh() async {
    try {
      final updated = (await widget.library.books()).firstWhere(
        (b) => b.id == book.id,
      );
      if (mounted) {
        setState(() {
          book = updated;
          data = _load();
        });
      }
    } catch (_) {
      if (mounted) notify(context, 'Could not refresh this book.');
    }
  }

  Future<void> _offline(int index, bool available) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      if (available) {
        final remove = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Remove download?'),
            content: const Text(
              'The chapter, bookmark and reading progress stay in your library.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Remove'),
              ),
            ],
          ),
        );
        if (remove != true || !mounted) return;
        await service.evict(book.id, index);
        await _refresh();
      } else {
        await service.download(book, [index]);
      }
    } catch (_) {
      if (mounted) notify(context, 'Could not update the download.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _action(String action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      switch (action) {
        case 'search':
        case 'notes':
          final focus = await showNotebook(
            context,
            notebook: widget.library,
            bookId: book.id,
            search: action == 'search',
          );
          if (mounted && focus != null && focus.bookId == book.id) {
            final snapshot = await data;
            if (mounted) await _open(snapshot.rows, focus.index, focus: focus);
          }
        case 'migrate':
          final current = await data;
          if (!mounted || current.origin == null) return;
          final changed = await showMigration(
            context,
            book: book,
            service: service,
            origin: current.origin!,
            revision: current.link?.revision,
          );
          if (mounted && changed) {
            await _refresh();
            if (mounted) notify(context, 'Source links updated.');
          }
        case 'refresh':
          final added = await service.refresh(book.id);
          await _refresh();
          if (mounted) {
            notify(
              context,
              added == 0 ? 'No new chapters' : '$added new chapters',
            );
          }
        case 'download':
          if (downloading) {
            await showDownloads(context);
            if (mounted) await _refresh();
          } else {
            await service.download(book, Iterable<int>.generate(book.count));
            if (mounted) notify(context, 'Download request saved.');
          }
        case 'favorite':
          await widget.library.favorite(book.id, !book.favorite);
          await _refresh();
        case 'export':
          if (book.downloaded != null && book.downloaded! < book.count) {
            if (mounted) {
              notify(
                context,
                'Download the missing chapters before exporting this book.',
              );
            }
            return;
          }
          final saved = await widget.library.export(book);
          if (mounted && saved) notify(context, 'EPUB exported.');
        case 'remove':
          final confirm = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('Remove from library?'),
              content: Text(
                'This removes “${book.title}”, its offline chapters and progress. The original file stays on your device.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Remove'),
                ),
              ],
            ),
          );
          if (confirm != true) return;
          if (downloading) await service.queue.cancel(book.id);
          service.forget(book.id);
          await widget.library.remove(book.id);
          if (mounted) Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) {
        notify(
          context,
          error is SourceFailure
              ? error.message
              : 'Could not complete this action.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        actions: [
          IconButton(
            tooltip: 'Organize book',
            icon: const Icon(Icons.category_outlined),
            onPressed: () => sheet<void>(
              context,
              CollectionsSheet(library: widget.library, bookId: book.id),
            ),
          ),
          IconButton(
            tooltip: book.favorite ? 'Remove favorite' : 'Add to favorites',
            onPressed: busy ? null : () => _action('favorite'),
            icon: Icon(
              book.favorite
                  ? Icons.favorite_rounded
                  : Icons.favorite_border_rounded,
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'Book actions',
            enabled: !busy,
            onSelected: _action,
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'search', child: Text('Search in book')),
              PopupMenuItem(value: 'notes', child: Text('Notes')),
              if (!kIsWeb)
                PopupMenuItem(value: 'export', child: Text('Export EPUB')),
              PopupMenuItem(
                value: 'remove',
                child: Text('Remove from library'),
              ),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: FutureBuilder<_BookData>(
              future: data,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return EmptyPanel(
                    title: 'Chapters unavailable',
                    message: 'Try reading the library again.',
                    action: FilledButton(
                      onPressed: _refresh,
                      child: Text(context.l10n.retry),
                    ),
                  );
                }
                final parts = snapshot.data?.rows;
                final link = snapshot.data?.link;
                if (parts == null) {
                  return const Center(child: CircularProgressIndicator());
                }
                final available = parts.where((p) => p.available).length;
                final resume = book.finished ? 0 : book.chapter;
                final start =
                    resume < parts.length &&
                        (parts[resume].available ||
                            link?.byIndex.containsKey(resume) == true)
                    ? resume
                    : parts.indexed
                              .where(
                                (r) =>
                                    r.$2.available ||
                                    link?.byIndex.containsKey(r.$1) == true,
                              )
                              .firstOrNull
                              ?.$1 ??
                          -1;
                final selected = parts.indexed
                    .where(
                      (p) =>
                          (!marked || p.$2.bookmarked) &&
                          p.$2.title.toLowerCase().contains(query),
                    )
                    .toList();
                return ListView.builder(
                  padding: const EdgeInsets.symmetric(horizontal: Space.lg),
                  itemCount: 1 + selected.length,
                  itemBuilder: (context, i) {
                    if (i == 0) {
                      return Column(
                        children: [
                          FutureBuilder<bool>(
                            future: tracked,
                            builder: (_, status) => BookHeader(
                              title: book.title,
                              tracked: status.data ?? false,
                              onTrack: trackingSupported
                                  ? () => showBookTracking(
                                      context,
                                      bookId: book.id,
                                      title: book.title,
                                      chapter:
                                          parts.lastIndexWhere(
                                            (row) => row.wasRead,
                                          ) +
                                          1,
                                      chapterCount: parts.length,
                                    )
                                  : null,
                              author: book.author,
                              source: link == null
                                  ? null
                                  : service.registry
                                            .find(link.sourceId)
                                            ?.source
                                            .name ??
                                        link.details.book.url.host,
                              chapters: parts.length,
                              read: parts.where((c) => c.wasRead).length,
                              cover: (width) => BookCover(
                                book: book,
                                library: widget.library,
                                width: width,
                              ),
                            ),
                          ),
                          if (link != null)
                            BookSynopsis(text: link.details.summary),
                          if (link != null || snapshot.data?.origin != null)
                            Wrap(
                              alignment: WrapAlignment.center,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (snapshot.data?.origin != null)
                                  TextButton.icon(
                                    onPressed: busy
                                        ? null
                                        : () => _action('migrate'),
                                    icon: const Icon(Icons.swap_horiz_rounded),
                                    label: const Text('Migrate'),
                                  ),
                                if (link != null) ...[
                                  TextButton.icon(
                                    onPressed: busy
                                        ? null
                                        : () => _action('refresh'),
                                    icon: const Icon(Icons.refresh_rounded),
                                    label: const Text('Update'),
                                  ),
                                  TextButton.icon(
                                    onPressed:
                                        busy ||
                                            (available == parts.length &&
                                                !downloading)
                                        ? null
                                        : () => _action('download'),
                                    icon: const Icon(Icons.download_outlined),
                                    label: Text(
                                      downloading
                                          ? 'Downloads'
                                          : 'Download all',
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          Text(
                            available == book.count
                                ? '${book.count} ${book.count == 1 ? 'chapter' : 'chapters'} · Offline'
                                : '$available of ${book.count} chapters available offline',
                            style: type.bodyMedium,
                          ),
                          const SizedBox(height: Space.md),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton.icon(
                              icon: const Icon(Icons.menu_book_rounded),
                              onPressed: start < 0
                                  ? null
                                  : () => _open(parts, start),
                              label: Text(
                                start < 0
                                    ? 'No offline chapters'
                                    : book.finished
                                    ? 'Read again'
                                    : book.started
                                    ? 'Continue reading'
                                    : 'Start reading',
                              ),
                            ),
                          ),
                          const SizedBox(height: Space.xl),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  context.l10n.chapters,
                                  style: type.titleLarge,
                                ),
                              ),
                              IconButton(
                                isSelected: marked,
                                onPressed: () =>
                                    setState(() => marked = !marked),
                                icon: const Icon(Icons.bookmarks_outlined),
                                selectedIcon: const Icon(
                                  Icons.bookmarks_rounded,
                                ),
                                tooltip: marked
                                    ? 'Show all chapters'
                                    : 'Show bookmarks',
                              ),
                            ],
                          ),
                          if (parts.length > 6)
                            TextField(
                              onChanged: (v) => setState(
                                () => query = v.trim().toLowerCase(),
                              ),
                              decoration: const InputDecoration(
                                prefixIcon: Icon(Icons.search),
                                hintText: 'Find a chapter',
                              ),
                            ),
                          if (selected.isEmpty)
                            Padding(
                              padding: Space.sheet,
                              child: Text(
                                marked
                                    ? 'No matching bookmarks'
                                    : 'No matching chapters',
                              ),
                            ),
                        ],
                      );
                    }
                    final (index, info) = selected[i - 1];
                    final mapped = link?.byIndex.containsKey(index) == true;
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        info.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      enabled: info.available || mapped,
                      subtitle: info.available
                          ? null
                          : Text(
                              mapped
                                  ? 'Read online'
                                  : 'Chapter text unavailable',
                            ),
                      selected: index == book.chapter && book.started,
                      leading: Text('${index + 1}'),
                      trailing: !mapped
                          ? Icon(
                              info.bookmarked
                                  ? Icons.bookmark_rounded
                                  : info.wasRead
                                  ? Icons.check_rounded
                                  : Icons.chevron_right_rounded,
                            )
                          : IconButton(
                              tooltip: info.available
                                  ? 'Remove download'
                                  : 'Download chapter',
                              icon: Icon(
                                info.available
                                    ? Icons.download_done_rounded
                                    : Icons.download_outlined,
                              ),
                              onPressed: busy
                                  ? null
                                  : () => _offline(index, info.available),
                            ),
                      onTap: info.available || mapped
                          ? () => _open(parts, index)
                          : null,
                      onLongPress: () async {
                        try {
                          await widget.library.markRead(
                            book.id,
                            index,
                            !info.wasRead,
                          );
                          if (mounted) await _refresh();
                        } catch (_) {
                          if (context.mounted) {
                            notify(context, 'Could not update this chapter.');
                          }
                        }
                      },
                    );
                  },
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
