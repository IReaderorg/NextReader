import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../settings.dart';
import '../../reader/presentation/reader_page.dart';
import '../domain/library.dart';
import 'book_cover.dart';
import 'collections_sheet.dart';

class BookPage extends StatefulWidget {
  const BookPage({
    super.key,
    required this.book,
    required this.library,
    required this.settings,
  });
  final Book book;
  final LibraryRepository library;
  final ReadingPreferences settings;

  @override
  State<BookPage> createState() => _BookPageState();
}

class _BookPageState extends State<BookPage> {
  late Book book = widget.book;
  late Future<List<ChapterInfo>> rows = widget.library.contents(book.id);
  bool marked = false;
  String query = '';
  bool busy = false;

  Future<void> _open(List<ChapterInfo> parts, int start) async {
    await openChapter(
      context,
      book: book,
      library: widget.library,
      settings: widget.settings,
      index: start,
      chapters: parts,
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
          rows = widget.library.contents(book.id);
        });
      }
    } catch (_) {
      if (mounted) notify(context, 'Could not refresh this book.');
    }
  }

  Future<void> _action(String action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      switch (action) {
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
          await widget.library.remove(book.id);
          if (mounted) Navigator.pop(context);
      }
    } catch (_) {
      if (mounted) notify(context, 'Could not complete this action.');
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
            enabled: !busy,
            onSelected: _action,
            itemBuilder: (_) => const [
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
            child: FutureBuilder<List<ChapterInfo>>(
              future: rows,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return EmptyPanel(
                    title: 'Chapters unavailable',
                    message: 'Try reading the library again.',
                    action: FilledButton(
                      onPressed: _refresh,
                      child: const Text('Retry'),
                    ),
                  );
                }
                final parts = snapshot.data;
                if (parts == null) {
                  return const Center(child: CircularProgressIndicator());
                }
                final available = parts.where((p) => p.available).length;
                final resume = book.finished ? 0 : book.chapter;
                final start = resume < parts.length && parts[resume].available
                    ? resume
                    : parts.indexWhere((p) => p.available);
                final selected = parts.indexed
                    .where(
                      (p) =>
                          (!marked || p.$2.bookmarked) &&
                          p.$2.title.toLowerCase().contains(query),
                    )
                    .toList();
                return ListView.builder(
                  padding: Space.gutter,
                  itemCount: 1 + selected.length,
                  itemBuilder: (context, i) {
                    if (i == 0) {
                      return Column(
                        children: [
                          BookCover(
                            book: book,
                            library: widget.library,
                            width: 132,
                          ),
                          const SizedBox(height: Space.lg),
                          Text(
                            book.title,
                            style: type.headlineMedium,
                            textAlign: TextAlign.center,
                          ),
                          if (book.author.isNotEmpty)
                            Text(book.author, style: type.bodyLarge),
                          const SizedBox(height: Space.xs),
                          Text(
                            available == book.count
                                ? '${book.count} ${book.count == 1 ? 'chapter' : 'chapters'} · Offline'
                                : '$available of ${book.count} chapters available offline',
                            style: type.bodyMedium,
                          ),
                          const SizedBox(height: Space.xl),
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
                                child: Text('Chapters', style: type.titleLarge),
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
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        info.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      enabled: info.available,
                      subtitle: info.available
                          ? null
                          : const Text('Chapter text unavailable'),
                      selected: index == book.chapter && book.started,
                      leading: Text('${index + 1}'),
                      trailing: Icon(
                        info.bookmarked
                            ? Icons.bookmark_rounded
                            : info.wasRead
                            ? Icons.check_rounded
                            : Icons.chevron_right_rounded,
                      ),
                      onTap: info.available ? () => _open(parts, index) : null,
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
