import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../settings.dart';
import '../domain/library.dart';
import '../domain/shelf/shelf_mutations.dart';
import '../domain/shelf/shelf_selection.dart';
import '../domain/shelf/shelf_transfer.dart';
import '../../downloads/download_services.dart';
import '../../downloads/domain/source_library.dart';
import 'book_cover.dart';
import 'book_viewport.dart';
import 'chapter_actions/chapter_bar.dart';
import 'shelf_actions.dart';
import 'shelf_tabs.dart';
import '../domain/shelf/shelf_view.dart';
import 'activity_page.dart';
import 'collections_sheet.dart';
import 'library_options.dart';
import 'shelf_tile.dart';

typedef _Groups = Map<Collection, Set<int>>;

enum _Action { importFile, random, refresh, categories, updateCategory }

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
    this.onChanged,
    this.onSelectionChanged,
  });
  final LibraryRepository library;
  final List<Book> books;
  final ReadingPreferences settings;
  final OpenChapter open;
  final VoidCallback onImport, onSources;
  final VoidCallback? onChanged;
  final ValueChanged<bool>? onSelectionChanged;
  final Future<void> Function() onRefresh;
  @override
  State<LibraryShelf> createState() => _LibraryShelfState();
}

class _LibraryShelfState extends State<LibraryShelf> {
  bool searching = false;
  String query = '';
  List<Book>? _matches;
  void _search(String value) {
    query = value;
    _matches = null;
  }

  late ShelfView view = ShelfView.decode(widget.settings.shelfView);
  late Future<_Groups> groups = _loadGroups();
  final selection = ShelfSelection();
  List<int> scope = const [];
  bool busy = false;
  bool transferring = false;
  bool stopped = false;

  SourceLibrary? get downloads =>
      context.getInheritedWidgetOfExactType<DownloadScope>()?.downloads;

  @override
  void didUpdateWidget(LibraryShelf old) {
    super.didUpdateWidget(old);
    if (widget.books != old.books || widget.library != old.library) {
      _matches = null;
      groups = _loadGroups();
      if (selection.active) {
        final ids = widget.books.map((b) => b.id).toSet();
        scope = scope.where(ids.contains).toList();
        selection.restrict(scope);
        if (!selection.active) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !selection.active) {
              widget.onSelectionChanged?.call(false);
            }
          });
        }
      }
    }
  }

  Future<_Groups> _loadGroups() async {
    final repo = widget.library;
    final rows = await repo.collections();
    return {for (final row in rows) row: await repo.members(row.id)};
  }

  void _reloadGroups() {
    final fresh = _loadGroups();
    setState(() {
      groups = fresh;
    });
  }

  void _setCategory(int id) {
    if (id == view.category) return;
    setState(() => view = view.inCategory(id));
    widget.settings.update(shelfView: view.encode()).catchError((Object _) {
      if (mounted) notify(context, context.l10n.categoryRuleSelectionFailed);
    });
  }

  Future<void> _categories({int? bookId}) async {
    final selected = await sheet<Collection>(
      context,
      CollectionsSheet(library: widget.library, bookId: bookId),
    );
    if (!mounted) return;
    if (selected != null) _setCategory(selected.id);
    _reloadGroups();
  }

  Future<void> _filter() async {
    final result = await sheet<ShelfView>(
      context,
      LibraryOptionsSheet(view: view, settings: widget.settings),
    );
    if (result != null && mounted) {
      setState(() {
        view = result;
        _matches = null;
      });
    }
  }

  void _changeSelection(VoidCallback change) {
    final before = selection.active;
    setState(change);
    if (before != selection.active) {
      if (selection.active) FocusScope.of(context).unfocus();
      widget.onSelectionChanged?.call(selection.active);
    }
  }

  void _toggle(Book book, List<Book> list) {
    if (busy) return;
    if (widget.library is! ShelfMutations) {
      _categories(bookId: book.id);
      return;
    }
    if (!selection.active) scope = [for (final b in list) b.id];
    _changeSelection(() => selection.toggle(book.id));
  }

  Future<void> _restore(ShelfMutations repository, String token) async {
    try {
      final restored = await repository.restoreShelfRead(token);
      if (!mounted) return;
      if (restored) {
        widget.onChanged?.call();
      } else {
        notify(context, 'The chapters changed. Undo is no longer available.');
      }
    } catch (_) {
      if (mounted) {
        notify(context, 'Could not restore the previous read status.');
      }
    }
  }

  Future<void> _edit(ShelfAction action) async {
    if (busy || !selection.active) return;
    final ids = selection.ids;
    final repo = widget.library as ShelfMutations;
    final strings = context.l10n;
    setState(() => busy = true);
    try {
      String? undo;
      switch (action) {
        case ShelfAction.categories:
          var memberships = await groups;
          if (!mounted) return;
          if (memberships.isEmpty) {
            await _categories();
            if (!mounted) return;
            memberships = await groups;
          }
          if (!mounted || memberships.isEmpty) return;
          final edits = await editShelfCategories(context, memberships, ids);
          if (!mounted || edits == null) return;
          await edits.apply(repo);
          if (mounted) _reloadGroups();
        case ShelfAction.read:
        case ShelfAction.unread:
          undo = await repo.markShelfRead(
            ids.toList(),
            action == ShelfAction.read,
          );
        case ShelfAction.remove:
          if (!await confirmUnfile(context, ids.length) || !mounted) return;
          await repo.unfileShelf(ids.toList());
          if (mounted) _reloadGroups();
        case ShelfAction.download:
        case ShelfAction.downloadUnread:
          await _transfer(
            widget.books.where((b) => ids.contains(b.id)),
            action == ShelfAction.download
                ? TransferKind.all
                : TransferKind.unread,
          );
      }
      if (!mounted) return;
      _changeSelection(selection.clear);
      widget.onChanged?.call();
      if (undo != null) {
        final token = undo;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                action == ShelfAction.read
                    ? 'Marked as read'
                    : 'Marked as unread',
              ),
              action: SnackBarAction(
                label: strings.undo,
                onPressed: () => _restore(repo, token),
              ),
            ),
          );
      }
    } catch (_) {
      if (mounted) {
        notify(context, 'Could not update the selected books. Try again.');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _transfer(Iterable<Book> books, TransferKind kind) async {
    final service = downloads;
    if (service == null) return;
    stopped = false;
    setState(() => transferring = true);
    try {
      final result = await ShelfTransfer(
        linkedIds: service.library.linkedIds,
        contents: service.library.contents,
        download: service.download,
        refresh: (id, cancelled) => service.refresh(id, cancelled: cancelled),
      ).run(books, kind, cancelled: () => !mounted || stopped);
      if (!mounted) return;
      final s = context.l10n;
      final message = result.stopped
          ? 'Stopped'
          : kind == TransferKind.refresh
          ? (result.amount == 0
                ? s.noNewChapters
                : '${s.formatNumber(result.amount)} new chapters')
          : (result.amount == 0
                ? 'No missing chapters to download.'
                : s.chaptersQueuedForDownload(s.formatNumber(result.amount)));
      notify(
        context,
        result.failed == 0 ? message : '$message · ${result.failed} failed',
      );
    } finally {
      if (mounted) setState(() => transferring = false);
    }
  }

  Future<void> _updateCategory() async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final rows = await groups;
      if (!mounted) return;
      if (rows.isEmpty) {
        notify(context, 'Create a category first.');
        return;
      }
      final selected = await chooseUpdateCategory(context, rows.keys);
      if (!mounted || selected == null) return;
      await _transfer(
        widget.books.where((b) => rows[selected]!.contains(b.id)),
        TransferKind.refresh,
      );
      if (mounted) widget.onChanged?.call();
    } catch (_) {
      if (mounted) {
        notify(context, 'Could not check the selected category for updates.');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void _action(_Action action) {
    switch (action) {
      case _Action.importFile:
        widget.onImport();
      case _Action.categories:
        _categories();
      case _Action.refresh:
        widget.onRefresh();
      case _Action.updateCategory:
        _updateCategory();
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
    _search('');
    searching = false;
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final items = _matches ??= view.select(widget.books, query: query);
    final strings = context.l10n;
    return PopScope(
      canPop: !searching && !selection.active && !busy,
      onPopInvokedWithResult: (popped, _) {
        if (popped || busy) return;
        if (selection.active) {
          _changeSelection(selection.clear);
        } else {
          _closeSearch();
        }
      },
      child: Column(
        children: [
          if (selection.active)
            SizedBox(
              height: kToolbarHeight,
              child: chapterSelectionBar(
                context,
                count: selection.count,
                busy: busy,
                close: () => _changeSelection(selection.clear),
                selectAll: () => _changeSelection(() => selection.all(scope)),
                invert: () => _changeSelection(() => selection.invert(scope)),
                between: () => _changeSelection(() => selection.between(scope)),
              ),
            ),
          Offstage(
            offstage: selection.active,
            child: IgnorePointer(
              ignoring: busy,
              child: HomeToolbar(
                context.l10n.library,
                hint: 'Search library',
                onSearch: (v) => setState(() => _search(v)),
                onClose: searching ? _closeSearch : null,
                actions: [
                  if (widget.settings.incognito)
                    const Tooltip(
                      message: 'Incognito mode',
                      child: Icon(Icons.visibility_off_outlined, size: 18),
                    ),
                  if (!view.show(ShelfDisplay.tabs))
                    IconButton(
                      tooltip: strings.categories,
                      onPressed: () => _categories(),
                      icon: const Icon(Icons.category_outlined),
                    ),
                  IconButton(
                    tooltip: strings.filter,
                    onPressed: _filter,
                    icon: Icon(
                      Icons.tune_rounded,
                      color: view.filters.isEmpty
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
                    tooltip: strings.moreOptions,
                    onSelected: _action,
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: _Action.importFile,
                        child: Text(strings.importFile),
                      ),
                      if (downloads != null)
                        PopupMenuItem(
                          value: _Action.updateCategory,
                          child: Text(strings.updateCategory),
                        ),
                      PopupMenuItem(
                        value: _Action.categories,
                        child: Text(context.l10n.categories),
                      ),
                      if (widget.books.isNotEmpty)
                        PopupMenuItem(
                          value: _Action.random,
                          child: Text(strings.openRandom),
                        ),
                      PopupMenuItem(
                        value: _Action.refresh,
                        child: Text(context.l10n.refresh),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (transferring)
            Row(
              children: [
                const Expanded(child: LinearProgressIndicator()),
                TextButton(
                  onPressed: () => stopped = true,
                  child: Text(strings.stop),
                ),
              ],
            ),
          Expanded(
            child: searching
                ? _books(items, 0)
                : FutureBuilder<_Groups>(
                    future: groups,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return EmptyPanel(
                          title: 'Categories unavailable',
                          message: 'Could not load your categories.',
                          action: TextButton(
                            onPressed: _reloadGroups,
                            child: const Text('Retry'),
                          ),
                        );
                      }
                      final rows = snapshot.data;
                      if (rows == null) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      return ShelfTabs(
                        groups: rows,
                        books: items,
                        view: view,
                        selecting: selection.active,
                        onChoose: _setCategory,
                        onManage: () => _categories(),
                        page: _books,
                      );
                    },
                  ),
          ),
          if (selection.active)
            ShelfActionBar(
              canDownload: downloads != null,
              onAction: busy ? null : _edit,
            ),
        ],
      ),
    );
  }

  Widget _books(List<Book> books, int page) {
    final list = _bookList(books, page);
    if (searching ||
        !view.show(ShelfDisplay.resume) ||
        widget.settings.incognito ||
        selection.active) {
      return list;
    }
    Book? recent;
    for (final book in books) {
      if (book.started &&
          !book.finished &&
          (recent == null || recent.lastRead < book.lastRead)) {
        recent = book;
      }
    }
    if (recent == null) return list;
    final book = recent;
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxHeight < 250) return list;
        return Column(
          children: [
            ListTile(
              leading: BookCover(
                book: book,
                library: widget.library,
                width: 36,
              ),
              title: Text(
                context.l10n.continueReading,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                book.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.play_arrow_rounded),
              onTap: () => widget.open(book, book.chapter),
            ),
            Expanded(child: list),
          ],
        );
      },
    );
  }

  Widget _bookList(List<Book> books, int page) {
    if (books.isEmpty) {
      final filtered = view.filters.isNotEmpty || searching;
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
    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      notificationPredicate: (n) => !selection.active && !busy && n.depth == 0,
      child: BookViewport(
        key: PageStorageKey((
          'library',
          page,
          widget.settings.layout,
          searching,
        )),
        layout: widget.settings.layout,
        columns: widget.settings.columns,
        itemCount: books.length,
        itemBuilder: (context, i, layout) {
          final b = books[i];
          return ShelfTile(
            key: ValueKey(b.id),
            book: b,
            library: widget.library,
            layout: layout,
            view: view,
            selecting: selection.active,
            selected: selection.contains(b.id),
            open: () {
              if (selection.active) {
                _toggle(b, books);
              } else if (!busy) {
                widget.open(b, null);
              }
            },
            resume: () => widget.open(b, b.chapter),
            onLongPress: () => _toggle(b, books),
          );
        },
      ),
    );
  }
}
