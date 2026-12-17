import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../settings.dart';
import '../domain/library.dart';
import 'book_cover.dart';

class LibraryShelf extends StatefulWidget {
  const LibraryShelf({
    super.key,
    required this.library,
    required this.books,
    required this.history,
    required this.settings,
    required this.open,
    required this.onImport,
    required this.onSources,
  });
  final LibraryRepository library;
  final List<Book> books;
  final bool history;
  final ReadingPreferences settings;
  final ValueChanged<Book> open;
  final VoidCallback onImport;
  final VoidCallback onSources;
  @override
  State<LibraryShelf> createState() => _LibraryShelfState();
}

class _LibraryShelfState extends State<LibraryShelf> {
  String query = '';
  ShelfFilter filter = ShelfFilter.all;
  Order order = Order.recent;
  static const select = SelectBooks();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final history = widget.history;
    final all = history ? widget.books.where((b) => b.started) : widget.books;
    if (all.isEmpty) {
      return history
          ? const EmptyPanel(
              title: 'No history yet',
              message: 'The books you open will appear here.',
              icon: Icons.history_rounded,
            )
          : EmptyPanel(
              title: 'Your library',
              message: 'Bring your own EPUB or text files, or find a story through a source.',
              action: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FilledButton.icon(
                    onPressed: widget.onImport,
                    icon: const Icon(Icons.add_rounded),
                    label: const Text('Import book'),
                  ),
                  const SizedBox(height: Space.sm),
                  TextButton(
                    onPressed: widget.onSources,
                    child: const Text('Explore sources'),
                  ),
                ],
              ),
            );
    }
    final visible = select(all, query: query, filter: filter, order: order);
    final resume = select(all, filter: ShelfFilter.reading).firstOrNull;
    final grid =
        !history &&
        widget.settings.grid &&
        MediaQuery.textScalerOf(context).scale(16) < 23;
    return CustomScrollView(
      key: PageStorageKey(history ? 'history' : 'library'),
      slivers: [
        if (!history &&
            resume != null &&
            query.isEmpty &&
            filter == ShelfFilter.all)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.page,
                Space.sm,
                Space.page,
                Space.xl,
              ),
              child: Material(
                color: theme.colorScheme.primaryContainer,
                borderRadius: Space.card,
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => widget.open(resume),
                  child: Padding(
                    padding: const EdgeInsets.all(Space.lg),
                    child: Row(
                      children: [
                        BookCover(
                          book: resume,
                          library: widget.library,
                          width: 78,
                        ),
                        const SizedBox(width: Space.lg),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Continue reading',
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: theme.colorScheme.onPrimaryContainer,
                                ),
                              ),
                              const SizedBox(height: Space.sm),
                              Text(
                                resume.title,
                                style: theme.textTheme.titleLarge,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: Space.md),
                              LinearProgressIndicator(
                                value: resume.fraction,
                                borderRadius: Space.control,
                              ),
                              const SizedBox(height: Space.xs),
                              Text(
                                'Chapter ${resume.chapter + 1} of ${resume.count}  ·  ${(resume.fraction * 100).round()}%',
                                style: theme.textTheme.labelMedium,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        SliverToBoxAdapter(
          child: Padding(
            padding: Space.gutter,
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        decoration: const InputDecoration(
                          prefixIcon: Icon(Icons.search_rounded),
                          hintText: 'Title or author',
                          isDense: true,
                        ),
                        onChanged: (v) => setState(() => query = v),
                      ),
                    ),
                    if (!history) ...[
                      PopupMenuButton<Order>(
                        tooltip: 'Sort library',
                        icon: const Icon(Icons.sort_rounded),
                        initialValue: order,
                        onSelected: (v) => setState(() => order = v),
                        itemBuilder: (_) => [
                          for (final option in Order.values)
                            PopupMenuItem(
                              value: option,
                              child: Text(switch (option) {
                                Order.title => 'Title',
                                Order.recent => 'Recently read',
                                Order.author => 'Author',
                                Order.progress => 'Progress',
                              }),
                            ),
                        ],
                      ),
                      IconButton(
                        tooltip: grid ? 'List view' : 'Grid view',
                        icon: Icon(
                          grid
                              ? Icons.view_list_outlined
                              : Icons.grid_view_outlined,
                        ),
                        onPressed: () =>
                            widget.settings.update(grid: !widget.settings.grid),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: Space.md),
                if (!history)
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final choice in ShelfFilter.values)
                          Padding(
                            padding: const EdgeInsetsDirectional.only(
                              end: Space.sm,
                            ),
                            child: ChoiceChip(
                              showCheckmark: false,
                              label: Text(switch (choice) {
                                ShelfFilter.all => 'All  ${all.length}',
                                ShelfFilter.favorites => 'Favorites',
                                ShelfFilter.reading => 'Reading',
                                ShelfFilter.unread => 'Unread',
                                ShelfFilter.finished => 'Finished',
                              }),
                              selected: choice == filter,
                              onSelected: (_) =>
                                  setState(() => filter = choice),
                            ),
                          ),
                      ],
                    ),
                  ),
                const SizedBox(height: Space.lg),
              ],
            ),
          ),
        ),
        if (visible.isEmpty)
          const SliverToBoxAdapter(
            child: Center(child: Text('No matching books')),
          )
        else if (grid)
          SliverPadding(
            padding: Space.gutter,
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 180,
                mainAxisSpacing: Space.lg,
                crossAxisSpacing: Space.md,
                childAspectRatio: .53,
              ),
              itemCount: visible.length,
              itemBuilder: (context, i) {
                final b = visible[i];
                return LayoutBuilder(
                  builder: (context, box) => InkWell(
                    borderRadius: Space.control,
                    onTap: () => widget.open(b),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        BookCover(
                          book: b,
                          library: widget.library,
                          width: box.maxWidth,
                        ),
                        const SizedBox(height: Space.sm),
                        Expanded(
                          child: Text(
                            b.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          )
        else
          SliverList.builder(
            itemCount: visible.length,
            itemBuilder: (context, i) {
              final b = visible[i];
              return InkWell(
                onTap: () => widget.open(b),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: Space.page,
                    vertical: Space.sm,
                  ),
                  child: Row(
                    children: [
                      BookCover(book: b, library: widget.library, width: 60),
                      const SizedBox(width: Space.lg),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              b.title,
                              style: theme.textTheme.titleMedium,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (b.author.isNotEmpty)
                              Text(b.author, style: theme.textTheme.bodyMedium),
                            Text(
                              '${(b.fraction * 100).round()}% · Chapter ${b.chapter + 1} of ${b.count}',
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      if (b.favorite)
                        Icon(
                          Icons.favorite_rounded,
                          color: theme.colorScheme.primary,
                          size: 18,
                        ),
                      const Icon(Icons.chevron_right_rounded),
                    ],
                  ),
                ),
              );
            },
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 96)),
      ],
    );
  }
}
