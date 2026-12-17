import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../settings.dart';
import '../domain/library.dart';
import 'activity_page.dart';
import 'collections_sheet.dart';
import 'library_options.dart';
import 'shelf_tile.dart';

typedef _Group = ({Collection category, Set<int>? members});

enum _Action { importFile, random, refresh, categories }

class LibraryShelf extends StatefulWidget {
  const LibraryShelf({
    super.key,
    required this.library,
    required this.books,
    required this.settings,
    required this.open,
    required this.onImport,
    required this.onRefresh,
    required this.onSources,
  });
  final LibraryRepository library;
  final List<Book> books;
  final ReadingPreferences settings;
  final OpenChapter open;
  final VoidCallback onImport, onSources;
  final Future<void> Function() onRefresh;
  @override
  State<LibraryShelf> createState() => _LibraryShelfState();
}

class _LibraryShelfState extends State<LibraryShelf> {
  bool searching = false;
  String query = '';
  LibraryOptions options = (filter: ShelfFilter.all, order: Order.recent);
  int categoryId = 0;
  late Future<List<_Group>> groups = _loadGroups();

  @override
  void didUpdateWidget(LibraryShelf old) {
    super.didUpdateWidget(old);
    if (widget.books != old.books || widget.library != old.library) {
      groups = _loadGroups();
    }
  }

  Future<List<_Group>> _loadGroups() async {
    final repo = widget.library;
    final rows = await repo.collections();
    return [
      (category: Collection.all, members: null),
      for (final row in rows)
        (category: row, members: await repo.members(row.id)),
    ];
  }

  Future<void> _categories({int? bookId}) async {
    final selected = await sheet<Collection>(
      context,
      CollectionsSheet(library: widget.library, bookId: bookId),
    );
    if (!mounted) return;
    setState(() {
      if (selected != null) categoryId = selected.id;
      groups = _loadGroups();
    });
  }

  Future<void> _filter() async {
    final result = await sheet<LibraryOptions>(
      context,
      LibraryOptionsSheet(options: options, settings: widget.settings),
    );
    if (result != null && mounted) setState(() => options = result);
  }

  void _action(_Action action) {
    switch (action) {
      case _Action.importFile:
        widget.onImport();
      case _Action.categories:
        _categories();
      case _Action.refresh:
        widget.onRefresh();
      case _Action.random:
        if (widget.books.isNotEmpty) {
          widget.open(
            widget.books[math.Random().nextInt(widget.books.length)],
            null,
          );
        }
    }
  }

  void _closeSearch() => setState(() {
    query = '';
    searching = false;
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final items = const SelectBooks()(
      widget.books,
      query: query,
      filter: options.filter,
      order: options.order,
    );
    return PopScope(
      canPop: !searching,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _closeSearch();
      },
      child: Column(
        children: [
          HomeToolbar(
            context.l10n.library,
            hint: 'Search library',
            onSearch: (v) => setState(() => query = v),
            onClose: searching ? _closeSearch : null,
            actions: [
              if (widget.settings.incognito)
                const Tooltip(
                  message: 'Incognito mode',
                  child: Icon(Icons.visibility_off_outlined, size: 18),
                ),
              IconButton(
                tooltip: 'Filter',
                onPressed: _filter,
                icon: Icon(
                  Icons.tune_rounded,
                  color: options.filter == ShelfFilter.all
                      ? null
                      : theme.colorScheme.primary,
                ),
              ),
              IconButton(
                tooltip: 'Search library',
                icon: const Icon(Icons.search_rounded),
                onPressed: () => setState(() => searching = true),
              ),
              PopupMenuButton<_Action>(
                tooltip: 'More options',
                onSelected: _action,
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    value: _Action.importFile,
                    child: Text('Import a file'),
                  ),
                  PopupMenuItem(
                    value: _Action.categories,
                    child: Text(context.l10n.categories),
                  ),
                  if (widget.books.isNotEmpty)
                    const PopupMenuItem(
                      value: _Action.random,
                      child: Text('Open random book'),
                    ),
                  PopupMenuItem(
                    value: _Action.refresh,
                    child: Text(context.l10n.refresh),
                  ),
                ],
              ),
            ],
          ),
          Expanded(
            child: searching
                ? _books(items, 0)
                : FutureBuilder<List<_Group>>(
                    future: groups,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return EmptyPanel(
                          title: 'Categories unavailable',
                          message: 'Could not load your categories.',
                          action: TextButton(
                            onPressed: () => setState(() {
                              groups = _loadGroups();
                            }),
                            child: const Text('Retry'),
                          ),
                        );
                      }
                      final rows = snapshot.data;
                      if (rows == null) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      final initial = math.max(
                        0,
                        rows.indexWhere((row) => row.category.id == categoryId),
                      );
                      final pages = [
                        for (final group in rows)
                          group.members == null
                              ? items
                              : items
                                    .where((b) => group.members!.contains(b.id))
                                    .toList(),
                      ];
                      return DefaultTabController(
                        key: ValueKey((rows.length, initial)),
                        length: rows.length,
                        initialIndex: initial,
                        child: Column(
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: TabBar(
                                    isScrollable: true,
                                    tabAlignment: TabAlignment.start,
                                    dividerColor: Colors.transparent,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 4,
                                    ),
                                    labelPadding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                    ),
                                    labelStyle: theme.textTheme.labelLarge
                                        ?.copyWith(fontWeight: FontWeight.w600),
                                    unselectedLabelStyle:
                                        theme.textTheme.labelLarge,
                                    indicatorSize: TabBarIndicatorSize.label,
                                    indicatorWeight: 3,
                                    onTap: (i) =>
                                        categoryId = rows[i].category.id,
                                    tabs: [
                                      for (final (i, row) in rows.indexed)
                                        Tab(
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              ConstrainedBox(
                                                constraints:
                                                    const BoxConstraints(
                                                      maxWidth: 205,
                                                    ),
                                                child: Text(
                                                  row.category.name,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              CountBadge(pages[i].length),
                                            ],
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  tooltip: context.l10n.categories,
                                  onPressed: () => _categories(),
                                  icon: const Icon(
                                    Icons.category_outlined,
                                    size: 20,
                                  ),
                                ),
                              ],
                            ),
                            Expanded(
                              child: TabBarView(
                                children: [
                                  for (final (i, list) in pages.indexed)
                                    _books(list, rows[i].category.id),
                                ],
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _books(List<Book> books, int page) {
    if (books.isEmpty) {
      final filtered = options.filter != ShelfFilter.all || searching;
      return EmptyPanel(
        icon: filtered ? Icons.search_off_rounded : null,
        title: filtered
            ? 'No matches found'
            : page == 0
            ? 'Your library is empty'
            : 'This category is empty',
        message: filtered ? 'Try another search or change your filters.' : 'Browse sources to find a book, or import an EPUB or PDF from your device.',
        action: filtered
            ? FilledButton.icon(
                onPressed: searching ? _closeSearch : _filter,
                icon: const Icon(Icons.filter_list_rounded),
                label: Text(searching ? 'Close search' : 'Filter'),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FilledButton.icon(
                    onPressed: widget.onSources,
                    icon: const Icon(Icons.explore_rounded, size: 20),
                    label: const Text('Browse sources'),
                  ),
                  const SizedBox(height: 4),
                  TextButton.icon(
                    onPressed: widget.onImport,
                    icon: const Icon(Icons.folder_open_rounded, size: 20),
                    label: const Text('Import a file'),
                  ),
                ],
              ),
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        final scaler = MediaQuery.textScalerOf(context);
        final layout = scaler.scale(14) > 20
            ? ShelfLayout.list
            : widget.settings.layout;
        final spacing = Space.shelfGap;
        final area = box.maxWidth - 2 * Space.shelfMargin;
        final auto = box.maxWidth < 600
            ? 2
            : ((area + spacing) / (152 + spacing)).floor();
        final desired = widget.settings.columns;
        final columns = (desired == 0 ? auto : desired).clamp(
          1,
          math.max(1, ((area + spacing) / (112 + spacing)).floor()),
        );
        final width = (area - (columns - 1) * spacing) / columns;
        final caption = layout == ShelfLayout.comfortable
            ? 10 + scaler.scale(56)
            : 0;
        Widget tile(BuildContext context, int i) {
          final b = books[i];
          return ShelfTile(
            key: ValueKey(b.id),
            book: b,
            library: widget.library,
            layout: layout,
            open: () => widget.open(b, null),
            resume: () => widget.open(b, b.chapter),
            onLongPress: () => _categories(bookId: b.id),
          );
        }

        final storage = PageStorageKey(('library', page, layout, searching));
        return RefreshIndicator(
          onRefresh: widget.onRefresh,
          child: layout == ShelfLayout.list
              ? ListView.builder(
                  key: storage,
                  physics: const AlwaysScrollableScrollPhysics(),
                  itemCount: books.length,
                  itemBuilder: tile,
                )
              : GridView.builder(
                  key: storage,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(
                    Space.shelfMargin,
                    10,
                    Space.shelfMargin,
                    12,
                  ),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns.toInt(),
                    mainAxisSpacing: Space.shelfRow,
                    crossAxisSpacing: spacing,
                    mainAxisExtent: width * Space.coverRatio + caption,
                  ),
                  itemCount: books.length,
                  itemBuilder: tile,
                ),
        );
      },
    );
  }
}
