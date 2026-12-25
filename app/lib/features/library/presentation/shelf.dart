import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../settings.dart';
import '../domain/library.dart';
import '../domain/shelf/shelf_mutations.dart';
import '../domain/shelf/shelf_selection.dart';
import '../domain/shelf/shelf_queries.dart';
import '../domain/shelf/shelf_transfer.dart';
import '../../downloads/download_services.dart';
import '../../downloads/domain/downloads.dart';
import '../../downloads/domain/source_library.dart';
import '../../downloads/download_actions.dart';
import '../../security/security_controller.dart';
import 'book_cover.dart';
import 'book_viewport.dart';
import 'chapter_actions/chapter_bar.dart';
import 'shelf_actions.dart';
import 'shelf_tabs.dart';
import 'shelf_pages.dart';
import '../domain/shelf/shelf_view.dart';
import 'activity_page.dart';
import 'collections_sheet.dart';
import 'library_options.dart';
import 'shelf_tile.dart';

enum _Action {
  archive,
  updateLibrary,
  updateVisible,
  updateCategory,
  opds,
  importFile,
  categories,
  random,
  sync,
  refresh,
}

class LibraryShelf extends StatefulWidget {
  const LibraryShelf({
    super.key,
    required this.library,
    this.revision = 0,
    required this.settings,
    required this.open,
    required this.onImport,
    required this.onRefresh,
    this.onRefreshBooks,
    required this.onSources,
    this.onSync,
    this.onOpds,
    this.onChanged,
    this.onSelectionChanged,
  });
  final LibraryRepository library;
  final int revision;
  final ReadingPreferences settings;
  final OpenChapter open;
  final VoidCallback onImport, onSources;
  final VoidCallback? onSync, onOpds;
  final VoidCallback? onChanged;
  final ValueChanged<bool>? onSelectionChanged;
  final Future<void> Function() onRefresh;
  final Future<void> Function(Iterable<int>)? onRefreshBooks;
  @override
  State<LibraryShelf> createState() => LibraryShelfState();
}

class LibraryShelfState extends State<LibraryShelf> {
  String? _query;
  bool _archiveOpen = false;
  bool get _archived =>
      _archiveOpen || view.filters[ShelfRule.archived] == true;

  void _archive(bool open) {
    if (busy || selection.active) return;
    setState(() {
      _query = null;
      _archiveOpen = open;
      _reload();
    });
  }

  bool get searching => _query != null;
  late String _savedView = widget.settings.shelfView;
  late ShelfView view = ShelfView.decode(_savedView);
  final selection = ShelfSelection();
  final _searchScroll = ScrollController(keepScrollOffset: false);
  final _pageArrived = ValueNotifier(0);
  List<int> scope = const [];
  List<ShelfTab> _tabs = const [];
  ShelfPages? _pages;
  Timer? _debounce;
  int _request = 0;
  bool _failed = false;
  bool busy = false;
  bool transferring = false;
  bool stopped = false;
  DownloadIssue? _downloadIssue;

  SourceLibrary? get downloads =>
      context.getInheritedWidgetOfExactType<DownloadScope>()?.downloads;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void didUpdateWidget(LibraryShelf oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed = _savedView != widget.settings.shelfView;
    if (changed) {
      _savedView = widget.settings.shelfView;
      view = ShelfView.decode(_savedView);
    }
    if (changed ||
        widget.library != oldWidget.library ||
        widget.revision != oldWidget.revision) {
      _reload();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _pages?.dispose();
    _pageArrived.dispose();
    _searchScroll.dispose();
    super.dispose();
  }

  void _search(String? query) {
    setState(() {
      _query = query;
      _reload(debounce: query != null && query.isNotEmpty);
    });
  }

  void _reload({bool debounce = false, bool retryStale = true}) {
    _debounce?.cancel();
    _pages?.dispose();
    _pages = null;
    _failed = false;
    final request = ++_request;
    void run() => unawaited(_load(request, retryStale));
    if (debounce) {
      _debounce = Timer(const Duration(milliseconds: 180), run);
    } else {
      scheduleMicrotask(run);
    }
  }

  Future<void> _load(int request, bool retryStale) async {
    if (!mounted || request != _request) return;
    final library = widget.library;
    void failed(Object error) {
      if (!mounted || request != _request) return;
      setState(() {
        if (error is StaleShelf && retryStale) {
          _reload(retryStale: false);
        } else {
          _pages?.dispose();
          _pages = null;
          _failed = true;
        }
      });
    }

    late final ShelfSnapshot result;
    try {
      result = await library.queryShelf(
        _archiveOpen ? view.archive : view,
        search: _query ?? (_archiveOpen ? '' : null),
        limit: ShelfPages.size,
      );
    } catch (error) {
      failed(error);
      return;
    }
    if (!mounted || request != _request) return;
    final wasSelecting = selection.active;
    setState(() {
      if (!searching && !_archiveOpen) {
        _tabs = result.tabs;
        if (result.category != view.category) {
          view = view.inCategory(result.category);
        }
      }
      scope = result.ids;
      if (selection.active) selection.restrict(scope);
      _pages = ShelfPages(
        result,
        load: library.shelfPage,
        changed: () => _pageArrived.value++,
        failed: failed,
      );
    });
    if (wasSelecting && !selection.active) {
      widget.onSelectionChanged?.call(false);
    }
  }

  void _setCategory(int id) {
    if (id == view.category) return;
    setState(() {
      view = view.inCategory(id);
      _reload();
    });
    _savedView = view.encode();
    widget.settings.update(shelfView: _savedView).catchError((Object _) {
      if (mounted) notify(context, context.l10n.categoryRuleSelectionFailed);
    });
  }

  Future<void> _categories({int? bookId}) async {
    final selected = await sheet<Collection>(
      context,
      CollectionsSheet(
        library: widget.library,
        bookId: bookId,
        selectedCategoryId: view.category,
      ),
    );
    if (!mounted) return;
    if (selected != null && selected.id != view.category && !selection.active) {
      _setCategory(selected.id);
    } else {
      setState(_reload);
    }
  }

  Future<void> showFilters() async {
    if (selection.active || busy || _archiveOpen) return;
    final result = await sheet<ShelfView>(
      context,
      LibraryOptionsSheet(view: view, settings: widget.settings),
    );
    if (result != null && mounted) {
      setState(() {
        view = result;
        _reload();
      });
    }
  }

  void _changeSelection(VoidCallback change) {
    final before = selection.active;
    setState(() {
      _downloadIssue = null;
      change();
    });
    if (before != selection.active) {
      // Move focus out of the hidden search field without losing the
      // surrounding home keyboard shortcuts.
      if (selection.active) Focus.maybeOf(context)?.requestFocus();
      widget.onSelectionChanged?.call(selection.active);
    }
  }

  void _toggle(Book book) {
    if (busy) return;
    if (widget.library is! ShelfMutations) {
      _categories(bookId: book.id);
      return;
    }
    if (!selection.active) triggerHaptic(context);
    _changeSelection(() => selection.toggle(book.id));
  }

  void _changed() {
    setState(_reload);
    widget.onChanged?.call();
  }

  Future<void> _restore(
    ShelfMutations repository,
    String token,
    bool Function() current,
  ) async {
    if (!current()) return;
    try {
      final restored = await repository.restoreShelfRead(token);
      if (!mounted || !identical(repository, widget.library)) return;
      if (restored) {
        _changed();
      } else if (current()) {
        notify(context, context.l10n.shelfUndoExpired);
      }
    } catch (_) {
      if (mounted && current()) {
        notify(context, context.l10n.shelfUndoFailed);
      }
    }
  }

  Future<void> _edit(ShelfAction action) async {
    if (busy || !selection.active) return;
    final ids = selection.ids;
    final repo = widget.library as ShelfMutations;
    final revision = widget.revision;
    final route = ModalRoute.of(context);
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    bool visible() =>
        mounted &&
        identical(repo, widget.library) &&
        route?.isCurrent != false &&
        security?.sealed != true &&
        security?.coverSession == session &&
        identical(security, SecurityScope.maybeOf(context));

    // The shelf can refresh behind a dialog. Never apply the old selection
    // or silently retarget its approval to the books that remain.
    bool current({bool submitting = false}) {
      if (!visible()) return false;
      if (revision == widget.revision &&
          selection.count == ids.length &&
          ids.every(selection.contains) &&
          (!submitting || _pages != null)) {
        return true;
      }
      if (submitting) notify(context, context.l10n.shelfUpdateFailed);
      return false;
    }

    if (!visible()) return;
    final strings = context.l10n;
    setState(() {
      busy = true;
      _downloadIssue = null;
    });
    try {
      String? undo;
      switch (action) {
        case ShelfAction.archive:
        case ShelfAction.unarchive:
        case ShelfAction.pin:
        case ShelfAction.unpin:
          if (repo is! BookOrganizer || !current(submitting: true)) return;
          if (ids.length > 10000) {
            notify(context, strings.organizeLimit);
            return;
          }
          final archiving =
              action == ShelfAction.archive || action == ShelfAction.unarchive;
          await (repo as BookOrganizer).organizeBooks(
            ids.toList(),
            archived: archiving ? action == ShelfAction.archive : null,
            pinned: archiving ? null : action == ShelfAction.pin,
          );
          if (mounted && visible()) {
            notify(context, switch (action) {
              ShelfAction.archive => strings.organizeArchivedDone,
              ShelfAction.unarchive => strings.organizeRestored,
              ShelfAction.pin => strings.organizePinnedDone,
              _ => strings.organizeUnpinned,
            });
          }
        case ShelfAction.categories:
          var review = await widget.library.reviewShelfFiling(ids.toList());
          if (review.memberships.isEmpty) {
            if (!current()) return;
            await _categories();
            if (!current()) return;
            review = await widget.library.reviewShelfFiling(ids.toList());
          }
          if (!mounted || review.memberships.isEmpty || !current()) return;
          final edits = await editShelfCategories(
            context,
            review.memberships,
            ids,
          );
          if (edits == null || !current(submitting: true)) return;
          await edits.apply(repo, revision: review.revision);
        case ShelfAction.read:
        case ShelfAction.unread:
          undo = await repo.markShelfRead(
            ids.toList(),
            action == ShelfAction.read,
          );
        case ShelfAction.remove:
          final removal = await widget.library.reviewShelfFiling(
            ids.toList(),
            unfile: true,
          );
          if (!mounted || !current()) return;
          if (!await confirmUnfile(context, ids.length) ||
              !current(submitting: true)) {
            return;
          }
          await repo.unfileShelf(ids.toList(), revision: removal.revision);
        case ShelfAction.download:
        case ShelfAction.downloadUnread:
          await _transfer(
            ids,
            action == ShelfAction.download
                ? TransferKind.all
                : TransferKind.unread,
          );
      }
      if (!mounted || !identical(repo, widget.library)) return;
      _changeSelection(selection.clear);
      _changed();
      if (undo != null && visible()) {
        final token = undo;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                action == ShelfAction.read
                    ? strings.shelfMarkedRead
                    : strings.shelfMarkedUnread,
              ),
              action: SnackBarAction(
                label: strings.undo,
                onPressed: () => _restore(repo, token, visible),
              ),
            ),
          );
      }
    } on DownloadException catch (error) {
      // A floating message would cover the buttons needed for a retry.
      if (current()) setState(() => _downloadIssue = error.issue);
    } catch (error) {
      if (mounted && current()) {
        if (error is StaleShelf) setState(_reload);
        notify(context, strings.shelfUpdateFailed);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _transfer(Iterable<int> ids, TransferKind kind) async {
    final service = downloads;
    if (service == null) return;
    stopped = false;
    setState(() => transferring = true);
    try {
      final result = await ShelfTransfer(
        download: service.queue.addBooks,
        refresh: service.refreshAll,
      ).run(ids, kind, cancelled: () => !mounted || stopped);
      if (!mounted) return;
      final s = context.l10n;
      final messages = [
        if (result.stopped)
          s.shelfStopped
        else if (result.amount > 0)
          kind == TransferKind.refresh
              ? s.shelfNewChapters(result.amount)
              : s.downloadQueuedChapters(result.amount)
        else if (result.failed == 0)
          kind == TransferKind.refresh ? s.noNewChapters : s.shelfNoMissing,
        if (result.failed > 0)
          kind == TransferKind.refresh
              ? s.shelfTransferFailures(result.failed)
              : s.downloadSkippedBooks(result.failed),
      ];
      notify(context, messages.join('\n'));
    } finally {
      if (mounted) setState(() => transferring = false);
    }
  }

  Future<void> _updateCategory() async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final rows = await widget.library.collections();
      if (!mounted) return;
      if (rows.isEmpty) {
        notify(context, context.l10n.shelfCreateFirst);
        return;
      }
      final selected = await chooseUpdateCategory(context, rows);
      if (!mounted || selected == null) return;
      final members = await widget.library.members(selected.id);
      if (!mounted) return;
      await _transfer(members, TransferKind.refresh);
      if (mounted) _changed();
    } catch (_) {
      if (mounted) {
        notify(context, context.l10n.shelfCategoryUpdateFailed);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void _action(_Action action) {
    switch (action) {
      case _Action.archive:
        _archive(!_archiveOpen);
      case _Action.updateVisible:
        if (!busy && scope.isNotEmpty) {
          widget.onRefreshBooks?.call(List.of(scope));
        }
      case _Action.updateLibrary:
        widget.onRefresh();
      case _Action.updateCategory:
        _updateCategory();
      case _Action.opds:
        widget.onOpds?.call();
      case _Action.importFile:
        widget.onImport();
      case _Action.categories:
        _categories();
      case _Action.random:
        unawaited(_randomBook());
      case _Action.sync:
        widget.onSync?.call();
      case _Action.refresh:
        setState(_reload);
    }
  }

  Future<void> _randomBook() async {
    try {
      final book = await widget.library.randomBook();
      if (mounted && book != null) await widget.open(book, null);
    } catch (_) {
      if (mounted) notify(context, context.l10n.shelfLoadFailed);
    }
  }

  void _closeSearch() => _search(null);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strings = context.l10n;
    return PopScope(
      canPop: !_archiveOpen && !searching && !selection.active && !busy,
      onPopInvokedWithResult: (popped, _) {
        if (popped || busy) return;
        if (selection.active) {
          _changeSelection(selection.clear);
        } else if (searching) {
          _closeSearch();
        } else {
          _archive(false);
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
                _archiveOpen ? strings.organizeArchive : strings.library,
                leading: _archiveOpen
                    ? BackButton(onPressed: () => _archive(false))
                    : null,
                hint: strings.shelfSearch,
                onSearch: _search,
                onClose: searching ? _closeSearch : null,
                actions: [
                  if (widget.settings.incognito)
                    Tooltip(
                      message: strings.incognitoMode,
                      child: Icon(Icons.visibility_off_outlined, size: 18),
                    ),
                  if (!_archiveOpen && !view.show(ShelfDisplay.tabs))
                    IconButton(
                      tooltip: strings.categories,
                      onPressed: () => _categories(),
                      icon: const Icon(Icons.category_outlined),
                    ),
                  if (!_archiveOpen)
                    IconButton(
                      tooltip: strings.filter,
                      onPressed: showFilters,
                      icon: Icon(
                        Icons.tune_rounded,
                        color: view.filters.isEmpty
                            ? null
                            : theme.colorScheme.primary,
                      ),
                    ),
                  IconButton(
                    tooltip: strings.shelfSearch,
                    icon: const Icon(Icons.search_rounded),
                    onPressed: () => _search(''),
                  ),
                  PopupMenuButton<_Action>(
                    tooltip: strings.moreOptions,
                    onSelected: _action,
                    itemBuilder: (_) {
                      PopupMenuItem<_Action> item(
                        _Action value,
                        IconData icon,
                        String label,
                      ) => PopupMenuItem(
                        value: value,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(icon, size: 20),
                            const SizedBox(width: Space.md),
                            Flexible(child: Text(label)),
                          ],
                        ),
                      );
                      return [
                        if (widget.library is BookOrganizer)
                          item(
                            _Action.archive,
                            _archiveOpen
                                ? Icons.library_books_outlined
                                : Icons.archive_outlined,
                            _archiveOpen
                                ? strings.library
                                : strings.organizeArchive,
                          ),
                        if (downloads != null) ...[
                          item(
                            _Action.updateLibrary,
                            Icons.update_rounded,
                            strings.updateAllBooks,
                          ),
                          if (widget.onRefreshBooks != null &&
                              scope.isNotEmpty &&
                              (view.category != 0 ||
                                  view.filters.isNotEmpty ||
                                  searching ||
                                  view.show(ShelfDisplay.hideCategorized)))
                            item(
                              _Action.updateVisible,
                              Icons.filter_list_rounded,
                              strings.activityUpdateVisible,
                            ),
                          item(
                            _Action.updateCategory,
                            Icons.category_outlined,
                            strings.updateCategory,
                          ),
                        ],
                        if (widget.onOpds != null)
                          item(_Action.opds, Icons.public, strings.opdsCatalog),
                        item(
                          _Action.importFile,
                          Icons.upload_file_outlined,
                          strings.importFile,
                        ),
                        item(
                          _Action.categories,
                          Icons.label_outline_rounded,
                          strings.categories,
                        ),
                        if ((_pages?.snapshot.libraryCount ?? 0) > 0)
                          item(
                            _Action.random,
                            Icons.shuffle_rounded,
                            strings.openRandom,
                          ),
                        if (widget.onSync != null)
                          item(
                            _Action.sync,
                            Icons.cloud_sync_outlined,
                            strings.cloudTitle,
                          ),
                        item(
                          _Action.refresh,
                          Icons.refresh_rounded,
                          strings.refresh,
                        ),
                      ];
                    },
                  ),
                ],
              ),
            ),
          ),
          if (transferring)
            Row(
              children: [
                const Expanded(child: LoadingBar()),
                TextButton(
                  onPressed: () => stopped = true,
                  child: Text(strings.stop),
                ),
              ],
            ),
          Expanded(
            child: ListenableBuilder(
              listenable: widget.settings,
              builder: (context, _) {
                final resumeBook = _pages?.snapshot.resume;
                final showFab =
                    !_archived &&
                    widget.settings.showLibraryFab &&
                    !searching &&
                    !selection.active &&
                    !widget.settings.incognito &&
                    resumeBook != null;
                final content = _content();
                if (!showFab) return content;
                return Stack(
                  children: [
                    Positioned.fill(child: content),
                    PositionedDirectional(
                      end: Space.lg,
                      bottom: MediaQuery.paddingOf(context).bottom + Space.lg,
                      child: FloatingActionButton.extended(
                        key: const Key('library-resume-fab'),
                        onPressed: () =>
                            widget.open(resumeBook, resumeBook.chapter),
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: Text(strings.continueReading),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          if (selection.active && _downloadIssue != null)
            Semantics(
              liveRegion: true,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: Space.lg,
                  vertical: Space.sm,
                ),
                child: Text(
                  strings.queueIssue(_downloadIssue!),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ),
          if (selection.active)
            ShelfActionBar(
              canDownload: downloads != null,
              canOrganize: widget.library is BookOrganizer,
              archived: _archived,
              onAction: busy || _pages == null ? null : _edit,
            ),
        ],
      ),
    );
  }

  Widget _content() {
    final strings = context.l10n;
    final pages = _pages;
    final page = _failed
        ? EmptyPanel(
            title: strings.shelfUnavailable,
            message: strings.shelfLoadFailed,
            action: TextButton(
              onPressed: () => setState(_reload),
              child: Text(strings.retry),
            ),
          )
        : pages == null
        ? const Center(child: LoadingSpinner())
        : _books(pages);
    if (_archiveOpen ||
        searching ||
        !_tabs.any((tab) => tab.id == view.category)) {
      return page;
    }
    return ShelfTabs(
      tabs: _tabs,
      view: view,
      selecting: selection.active,
      onChoose: _setCategory,
      onManage: () => _categories(),
      page: page,
    );
  }

  Widget _books(ShelfPages pages) {
    final list = _bookList(pages);
    final book = pages.snapshot.resume;
    if (book == null ||
        _archived ||
        searching ||
        !view.show(ShelfDisplay.resume) ||
        widget.settings.incognito ||
        selection.active) {
      return list;
    }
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
              subtitle: MetadataLabel(book.title),
              trailing: const Icon(Icons.play_arrow_rounded),
              onTap: () => widget.open(book, book.chapter),
            ),
            Expanded(child: list),
          ],
        );
      },
    );
  }

  Widget _bookList(ShelfPages pages) {
    final page = pages.snapshot.category;
    final strings = context.l10n;
    if (pages.snapshot.ids.isEmpty) {
      if (_archiveOpen && !searching) {
        return EmptyPanel(
          icon: Icons.archive_outlined,
          title: strings.organizeEmpty,
          message: strings.organizeHint,
          action: TextButton(
            onPressed: () => _archive(false),
            child: Text(strings.library),
          ),
        );
      }
      final filtered = view.filters.isNotEmpty || searching;
      return EmptyPanel(
        icon: filtered ? Icons.search_off_rounded : null,
        title: filtered
            ? strings.noMatchesFound
            : page == 0
            ? strings.shelfEmpty
            : strings.shelfCategoryEmpty,
        message: filtered ? strings.shelfFilterHint : strings.shelfBrowseHint,
        action: filtered
            ? FilledButton.icon(
                onPressed: searching ? _closeSearch : showFilters,
                icon: const Icon(Icons.filter_list_rounded),
                label: Text(
                  searching ? strings.shelfCloseSearch : strings.filter,
                ),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FilledButton.icon(
                    onPressed: widget.onSources,
                    icon: const Icon(Icons.explore_rounded, size: 20),
                    label: Text(strings.shelfBrowseSources),
                  ),
                  if (widget.library is BookOrganizer &&
                      pages.snapshot.libraryCount > 0)
                    TextButton.icon(
                      onPressed: () => _archive(true),
                      icon: const Icon(Icons.archive_outlined),
                      label: Text(strings.organizeArchive),
                    ),
                  const SizedBox(height: 4),
                  TextButton.icon(
                    onPressed: widget.onImport,
                    icon: const Icon(Icons.folder_open_rounded, size: 20),
                    label: Text(strings.importFile),
                  ),
                ],
              ),
      );
    }
    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      notificationPredicate: (n) => !selection.active && !busy && n.depth == 0,
      child: BookViewport(
        controller: searching ? _searchScroll : null,
        key: searching
            ? ValueKey(_query)
            : PageStorageKey((
                _archiveOpen ? 'archive' : 'library',
                page,
                widget.settings.layout,
              )),
        layout: widget.settings.layout,
        columns: widget.settings.columnsFor(MediaQuery.orientationOf(context)),
        itemCount: pages.snapshot.ids.length,
        canDeferBuild: (i) => pages.at(i)?.hasCover == false,
        itemBuilder: (context, i, layout) {
          Widget tile(Book b) => ShelfTile(
            key: ValueKey(b.id),
            book: b,
            library: widget.library,
            layout: layout,
            view: view,
            selecting: selection.active,
            selected: selection.contains(b.id),
            open: () {
              if (selection.active) {
                _toggle(b);
              } else if (!busy) {
                widget.open(b, null);
              }
            },
            resume: () => widget.open(b, b.chapter),
            onLongPress: () => _toggle(b),
          );
          if (i < pages.snapshot.items.length) {
            return tile(pages.snapshot.items[i]);
          }
          // Retain one row only for this builder's lifetime. Selection, view
          // or snapshot changes replace the builder and its callbacks.
          Widget? ready;
          return ValueListenableBuilder<int>(
            key: ValueKey(pages.snapshot.ids[i]),
            valueListenable: _pageArrived,
            builder: (_, _, _) {
              if (ready != null) return ready!;
              final book = pages.at(i);
              if (book != null) return ready = tile(book);
              return const SizedBox(
                height: 96,
                child: Center(
                  child: SizedBox.square(
                    dimension: 18,
                    child: LoadingSpinner(strokeWidth: 2),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
