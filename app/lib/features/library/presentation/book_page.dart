import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../../app_services.dart';
import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/theme.dart';
import '../../../platform/text_share.dart';
import '../../../settings.dart';
import '../domain/shelf/shelf_mutations.dart';
import 'book_organization_menu.dart';
import '../../community/presentation/stories_gallery_page.dart';
import '../../reader/presentation/reader_page.dart';
import '../../reader/presentation/notebook/notebook.dart';
import '../../tracking/tracking.dart';
import '../../security/security_controller.dart';
import '../../translation/translation.dart';
import '../../downloads/domain/source_library.dart';
import '../../migration/domain/migration.dart';
import '../../migration/presentation/migration_dialog.dart';
import '../domain/library.dart';
import '../../downloads/download_services.dart';
import '../../downloads/domain/linked_library.dart';
import '../../downloads/download_actions.dart';
import '../../sources/book_actions.dart';
import '../../sources/domain/source.dart';
import 'book_header.dart';
import 'book_lookup.dart';
import 'book_cover.dart';
import 'chapter_health_sheet.dart';
import 'similar_titles.dart';
import 'collections_sheet.dart';
import 'epub_transfer_sheet.dart';
import 'reviews_sheet.dart';
import 'chapter_actions/chapter_view.dart';
import 'chapter_actions/chapter_options.dart';
import 'chapter_actions/chapter_bar.dart';

import 'package:nextreader/design/chapter_list.dart';

import 'chapter_actions/chapter_transfers.dart';

typedef _BookData = ({
  List<ChapterInfo> rows,
  List<int> prepared,
  int readCount,
  int availableCount,
  bool canDownload,
  Set<int> mapped,
  LinkedBook? link,
  MigrationOrigin? origin,
  List<String> categories,
});

int _startChapter(Book book, _BookData data) {
  final resume = book.finished ? 0 : book.chapter;
  bool readable(int index) =>
      data.rows[index].available || data.mapped.contains(index);
  if (resume >= 0 && resume < data.rows.length && readable(resume)) {
    return resume;
  }
  for (var index = 0; index < data.rows.length; index++) {
    if (readable(index)) return index;
  }
  return -1;
}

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

  Future<_BookData> _load({Future<_BookData>? previous}) async {
    // A replacement request supersedes the earlier contents immediately,
    // even while its own book summary is still in flight.
    final request = ++_refreshRequest;
    _loading = true;
    try {
      Book? updated;
      if (previous != null) {
        try {
          updated = (await widget.library.shelfPage([book.id])).single;
        } catch (_) {
          if (mounted && request == _refreshRequest) {
            notify(context, context.l10n.shelfRefreshBookFailed);
          }
        }
        if (!mounted || request != _refreshRequest) return await previous;
      }
      final current = await (previous != null && updated == null
          ? previous
          : _readChapters());
      if (!mounted || request != _refreshRequest) return current;
      if (updated != null) book = updated;
      if (_selection.active) {
        _selection.restrict(_query.results(current.rows, current.prepared));
      }
      return current;
    } finally {
      if (request == _refreshRequest) _loading = false;
    }
  }

  Future<_BookData> _readChapters() async {
    final (rows, link, origin, allCollections, memberIds) = await (
      widget.library.contents(book.id),
      widget.library.linkedBook(book.id),
      service.migrationOrigin(book.id),
      widget.library.collections(),
      widget.library.bookCollections(book.id),
    ).wait;
    final prepared = rows.length < 500
        ? _view.prepare(rows)
        : await compute(_view.prepare, rows, debugLabel: 'Filter chapters');
    final categories = [
      for (final collection in allCollections)
        if (memberIds.contains(collection.id)) collection.name,
    ];
    final mapped =
        link?.byIndex.keys.where((i) => i >= 0 && i < rows.length).toSet() ??
        <int>{};
    return (
      readCount: rows.where((chapter) => chapter.wasRead).length,
      availableCount: rows.where((chapter) => chapter.available).length,
      canDownload: mapped.any((i) => !rows[i].available),
      rows: rows,
      link: link,
      origin: origin,
      prepared: prepared,
      categories: categories,
      mapped: mapped,
    );
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_sizeResumeButton);
    tracked = isTracked(book.id);
    trackingChanges.addListener(_checkTracking);
    downloading = service.queue.jobs.any((j) => j.bookId == book.id);
    _subscription = service.queue.changes.listen((_) {
      if (!mounted) return;
      final active = service.queue.jobs.any((j) => j.bookId == book.id);
      if (downloading != active) {
        setState(() => downloading = active);
        if (!active) _refresh();
      }
    });
    unawaited(
      service.queue.load().catchError((Object _) {
        if (mounted) notify(context, context.l10n.bookOpenDownloads);
      }),
    );
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    _compactResume.dispose();
    trackingChanges.removeListener(_checkTracking);
    unawaited(_subscription.cancel());
    super.dispose();
  }

  late ChapterView _view = ChapterView.restore(
    widget.settings.chapterView(book.id),
  );
  final _selection = ChapterSelection();
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _scroll = ScrollController();
  final _compactResume = ValueNotifier(false);

  void _sizeResumeButton() {
    if (_scroll.hasClients && _scroll.positions.length == 1) {
      _compactResume.value = _scroll.position.extentBefore > 220;
    }
  }

  int? _anchor;
  bool _searching = false;
  ChapterSearch _query = ChapterSearch('');
  // FutureBuilder keeps the previous rows while loading. They must not be
  // actionable until both the summary and the filtered chapter list agree.
  bool _applying = false;
  bool _loading = false;
  bool get busy => _applying || _loading;
  int _refreshRequest = 0;

  Future<void> _resume(_BookData shown) async {
    if (busy) return;
    final request = _refreshRequest;
    final route = ModalRoute.of(context);
    setState(() => _applying = true);
    try {
      await openBookById(
        context,
        library: widget.library,
        id: book.id,
        current: () => request == _refreshRequest && route?.isCurrent == true,
        open: (latest, current) async {
          final changed =
              latest.count != shown.rows.length ||
              latest.chapter != book.chapter ||
              latest.lastRead != book.lastRead ||
              latest.downloaded != book.downloaded;
          late final _BookData fresh;
          try {
            fresh = changed ? await _readChapters() : shown;
          } catch (_) {
            if (mounted && current()) {
              notify(context, context.l10n.shelfLoadFailed);
            }
            return;
          }
          if (!mounted || !current()) return;
          await openChapter(
            context,
            book: latest,
            library: widget.library,
            settings: widget.settings,
            index: _startChapter(latest, fresh),
            chapters: fresh.rows,
            stillCurrent: current,
          );
          _refresh();
        },
      );
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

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
    _refresh();
  }

  void _refresh() {
    if (!mounted) return;
    setState(() {
      // FutureBuilder owns the retry UI. A newer refresh can replace this
      // future before the next build subscribes to it.
      data = _load(previous: data)..ignore();
    });
  }

  Future<void> _setView(ChapterView view) async {
    if (busy) return;
    setState(() => _applying = true);
    try {
      await widget.settings.saveChapterView(book.id, view.encode());
      if (mounted) {
        setState(() {
          _view = view;
          _anchor = null;
          _selection.indices.clear();
          data = _load()..ignore();
        });
      }
    } catch (_) {
      if (mounted) notify(context, context.l10n.error);
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  Future<void> _change(
    _BookData current,
    ChapterAction action, {
    Iterable<int>? targets,
  }) async {
    if (busy) return;
    final selected = targets ?? _selection.indices;
    if (selected.isEmpty) return;
    setState(() => _applying = true);
    try {
      if (action == ChapterAction.translate) {
        final indices =
            selected
                .where(
                  (i) =>
                      i >= 0 &&
                      i < current.rows.length &&
                      current.rows[i].available,
                )
                .toList()
              ..sort();
        if (indices.isEmpty) {
          notify(context, context.l10n.translationDownloadFirst);
          return;
        }
        final queued = await showBatchChapterTranslation(
          context,
          bookId: book.id,
          chapterIndices: indices,
        );
        if (!mounted || queued == 0) return;
        _selection.indices.clear();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.l10n.readingRuleQueued(queued)),
            action: SnackBarAction(
              label: context.l10n.translationViewQueue,
              onPressed: () {
                if (mounted) {
                  unawaited(showSavedTranslations(context, bookId: book.id));
                }
              },
            ),
          ),
        );
        return;
      } else if (action == ChapterAction.download ||
          action == ChapterAction.remove) {
        final remove = action == ChapterAction.remove;
        final valid = transferTargets(
          current.rows,
          selected,
          current.mapped,
          remove: remove,
        );
        if (valid.isEmpty) {
          notify(context, context.l10n.noMatchesFound);
          return;
        }
        if (remove) {
          if (await confirmRemoval(context, valid.length) != true || !mounted) {
            return;
          }
          await service.evictMany(book.id, valid);
        } else {
          await service.download(book, valid);
          if (mounted) {
            notify(context, context.l10n.downloadQueuedChapters(valid.length));
          }
        }
      } else {
        final indices = action == ChapterAction.previous
            ? _selection.throughLast
            : (selected.toList()..sort());
        await widget.library.changeChapters(
          book.id,
          indices,
          read: switch (action) {
            ChapterAction.read || ChapterAction.previous => true,
            ChapterAction.unread => false,
            _ => null,
          },
          bookmarked: switch (action) {
            ChapterAction.bookmark => true,
            ChapterAction.unbookmark => false,
            _ => null,
          },
        );
      }
      if (!mounted) return;
      _selection.indices.clear();
      if (action != ChapterAction.download) _refresh();
    } catch (error) {
      if (mounted) {
        notify(
          context,
          error is SourceFailure
              ? error.issue.label(context.l10n)
              : context.l10n.error,
        );
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  Future<void> _chooseDownloads(_BookData current) async {
    final start = _startChapter(book, current);
    final indices = await chapterDownloads(
      context,
      current.rows,
      startIndex: start >= 0 ? start : 0,
    );
    if (mounted && indices != null) {
      await _change(current, ChapterAction.download, targets: indices);
    }
  }

  void _jumpToFirstUnread(List<ChapterInfo> rows, List<int> visible) {
    FocusScope.of(context).unfocus();
    final target = visible.firstWhere(
      (i) => i >= 0 && i < rows.length && !rows[i].wasRead,
      orElse: () => -1,
    );
    if (target < 0) {
      notify(context, context.l10n.noMatchesFound);
      return;
    }
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() => _anchor = target);
  }

  void _locate(List<int> visible) {
    FocusScope.of(context).unfocus();
    if (!visible.contains(book.chapter)) {
      notify(context, context.l10n.bookCurrentChapterHidden);
      return;
    }
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() => _anchor = book.chapter);
  }

  void _toggleSearch() {
    setState(() {
      _anchor = null;
      _searching = !_searching;
      if (!_searching) {
        _search.clear();
        _query = ChapterSearch('');
      }
    });
  }

  Future<void> _organizeBook() async {
    await sheet<void>(
      context,
      CollectionsSheet(library: widget.library, bookId: book.id),
    );
    _refresh();
  }

  Future<void> _website(LinkedBook link) async {
    if (busy || _selection.active) return;
    final id = book.id;
    final owner = service;
    final route = ModalRoute.of(context);
    setState(() => _applying = true);
    try {
      final saved = await showBookWebPage(
        context,
        title: book.title,
        target: (
          bookId: id,
          revision: link.revision,
          sourceId: link.sourceId,
          bookUrl: link.details.book.url,
        ),
        onCommitted: () => owner.forget(id),
      );
      if (!mounted ||
          !saved ||
          route?.isCurrent != true ||
          book.id != id ||
          !identical(DownloadScope.of(context), owner)) {
        return;
      }
      _refresh();
      notify(context, context.l10n.bookWebUpdated);
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  Future<void> _action(String action) async {
    if (busy) return;
    setState(() => _applying = true);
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
        case 'health':
          final current = await data;
          if (!mounted) return;
          int? openIndex;
          await sheet<void>(
            context,
            ChapterHealthSheet(
              library: widget.library,
              bookId: book.id,
              bookTitle: book.title,
              onOpenChapter: (index) => openIndex = index,
              onRepair: current.mapped.isEmpty
                  ? null
                  : (repairs) async {
                      await service.queue.repair(book.id, repairs);
                      if (mounted) {
                        notify(
                          context,
                          context.l10n.healthQueued(repairs.length),
                        );
                      }
                    },
            ),
          );
          if (!mounted) return;
          if (openIndex != null) {
            await _open(current.rows, openIndex!);
          } else {
            _refresh();
          }
        case 'titleSearch':
          await showSourceSearch(
            context,
            registry: service.registry,
            onSave: service.save,
            initialQuery: book.title,
          );
          _refresh();
        case 'compare':
          final current = await data;
          if (!mounted) return;
          await Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => SourceComparisonPage(
                bookTitle: book.title,
                currentChapters: current.rows.length,
                currentSourceId: current.link?.sourceId,
                onSave: service.save,
              ),
            ),
          );
          _refresh();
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
            _refresh();
            if (mounted) notify(context, context.l10n.bookLinksUpdated);
          }
        case 'refresh':
          final added = await service.refresh(book.id);
          _refresh();
          if (mounted) {
            notify(
              context,
              added == 0
                  ? context.l10n.noNewChapters
                  : context.l10n.shelfNewChapters(added),
            );
          }
        case 'queue':
          await showDownloads(context);
          _refresh();
        case 'archive':
        case 'unarchive':
        case 'pin':
        case 'unpin':
          final organizer = widget.library;
          if (organizer is! BookOrganizer ||
              SecurityScope.maybeOf(context)?.sealed == true ||
              ModalRoute.isCurrentOf(context) != true) {
            return;
          }
          final archiving = action == 'archive' || action == 'unarchive';
          await (organizer as BookOrganizer).organizeBooks(
            [book.id],
            archived: archiving ? action == 'archive' : null,
            pinned: archiving ? null : action == 'pin',
          );
          if (mounted &&
              ModalRoute.isCurrentOf(context) == true &&
              SecurityScope.maybeOf(context)?.sealed != true) {
            final labels = context.l10n;
            notify(context, switch (action) {
              'archive' => labels.organizeArchivedDone,
              'unarchive' => labels.organizeRestored,
              'pin' => labels.organizePinnedDone,
              _ => labels.organizeUnpinned,
            });
          }
        case 'favorite':
          await widget.library.favorite(book.id, !book.favorite);
          _refresh();
        case 'export':
          final current = await data;
          final availableCount = current.rows.where((r) => r.available).length;
          if (!mounted) return;
          final options = await showEpubExportSheet(
            context,
            book: book,
            availableChapters: availableCount,
          );
          if (!mounted || options == null) return;
          final saved = await widget.library.export(book, options: options);
          if (mounted && saved) {
            notify(context, context.l10n.bookExported(book.count));
          }
        case 'share':
          // Only visible bibliographic data. No provider URLs, file paths,
          // reading activity or chapter text are included in this preview.
          final summary = [
            book.title,
            if (book.author.trim().isNotEmpty) book.author.trim(),
            context.l10n.bookCount(book.count),
          ].join('\n');
          await showDialog<void>(
            context: context,
            builder: (dialog) {
              final strings = dialog.l10n;
              return AlertDialog(
                title: Text(strings.share),
                content: SingleChildScrollView(child: SelectableText(summary)),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialog),
                    child: Text(strings.cancel),
                  ),
                  TextButton.icon(
                    onPressed: () {
                      Navigator.pop(dialog);
                      unawaited(copyText(context, summary));
                    },
                    icon: const Icon(Icons.copy_rounded),
                    label: Text(strings.copy),
                  ),
                  if (canShareText)
                    FilledButton.icon(
                      icon: const Icon(Icons.share_outlined),
                      label: Text(strings.share),
                      onPressed: () async {
                        final outcome = await shareText(summary);
                        if (!dialog.mounted) return;
                        if (outcome == TextShareResult.unavailable) {
                          notify(dialog, strings.statsShareUnavailable);
                        } else if (outcome == TextShareResult.handedOff &&
                            ModalRoute.of(dialog)?.isCurrent == true) {
                          Navigator.pop(dialog);
                        }
                      },
                    ),
                ],
              );
            },
          );
        case 'info':
          final current = await data;
          if (!mounted) return;
          final s = context.l10n;
          final link = current.link;
          final sourceLabel = link == null
              ? s.bookLocal
              : service.registry.find(link.sourceId)?.source.name ??
                    link.details.book.url.host;
          final status = switch (link?.details.publicationStatus) {
            null || 0 => book.publicationStatus,
            final code => code,
          };
          final statusLabel =
              s.bookPublication(status) ??
              (link == null ? s.bookLocal : s.unknown);
          final readCount = current.rows.where((r) => r.wasRead).length;
          final downloadedCount = current.rows.where((r) => r.available).length;
          final summaryLines = <String>[
            book.title,
            if (book.author.trim().isNotEmpty)
              '${s.author}: ${book.author.trim()}',
            '${s.source}: $sourceLabel',
            if (link != null) link.details.book.url.toString(),
            '${s.status}: $statusLabel',
            ?_updatedLabel(),
            '${s.chapters}: ${current.rows.length} · ${s.read}: $readCount · ${s.downloaded}: $downloadedCount',
            if (current.categories.isNotEmpty)
              '${s.categories}: ${current.categories.join(', ')}',
          ];
          await showDialog<void>(
            context: context,
            builder: (context) => AlertDialog(
              insetPadding: MediaQuery.sizeOf(context).width < 360
                  ? const EdgeInsets.all(Space.lg)
                  : null,
              scrollable: true,
              title: Text(s.bookInfo),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(
                    book.title,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: Space.sm),
                  for (final line in summaryLines.skip(1)) ...[
                    SelectableText(line),
                    const SizedBox(height: Space.xs),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => copyText(context, summaryLines.join('\n')),
                  child: Text(s.copy),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(s.close),
                ),
              ],
            ),
          );
        case 'new_window':
          final opened = await AppServicesScope.bookWindowsOf(context)
              .openBookWindow(bookId: book.id);
          if (mounted && !opened) {
            notify(context, context.l10n.bookNewWindowError);
          }
        case 'remove':
          final confirm = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text(context.l10n.bookRemoveTitle),
              content: Text(context.l10n.bookRemoveBody(book.title)),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(context.l10n.cancel),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(context.l10n.remove),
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
    } catch (_) {
      if (mounted) {
        notify(
          context,
          action == 'refresh'
              ? context.l10n.shelfRefreshBookFailed
              : context.l10n.error,
        );
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) => _BookAccent(
    library: widget.library,
    book: book,
    settings: widget.settings,
    child: Builder(builder: _buildBook),
  );

  Widget _buildBook(BuildContext context) => FutureBuilder<_BookData>(
    future: data,
    builder: (context, snapshot) {
      final current = snapshot.data;
      final visible = current == null
          ? const <int>[]
          : _query.results(current.rows, current.prepared);
      final selected = _selection.indices;
      final selecting = current != null && selected.isNotEmpty;
      void clear() => setState(selected.clear);
      final colors = Theme.of(context).colorScheme;
      final simple = MediaQuery.disableAnimationsOf(context);
      final startChapter = current == null ? -1 : _startChapter(book, current);
      return ListenableBuilder(
        listenable: widget.settings,
        builder: (context, _) {
          final showBackdrop =
              !simple &&
              !widget.settings.hideNovelBackdrop &&
              book.hasCover &&
              SecurityScope.maybeOf(context)?.hideArtwork != true;
          final useFab = widget.settings.novelInfoFab;
          Widget barButton({
            required String tooltip,
            required Widget icon,
            required VoidCallback? onPressed,
          }) => showBackdrop
              ? IconButton.filledTonal(
                  tooltip: tooltip,
                  icon: icon,
                  onPressed: onPressed,
                )
              : IconButton(tooltip: tooltip, icon: icon, onPressed: onPressed);
          return PopScope(
            canPop: !selecting,
            onPopInvokedWithResult: (popped, _) {
              if (!popped && selecting && !_applying) clear();
            },
            child: Scaffold(
              extendBodyBehindAppBar: !selecting && showBackdrop,
              appBar: selecting
                  ? chapterSelectionBar(
                      context,
                      count: selected.length,
                      busy: _applying,
                      loading: _loading,
                      close: clear,
                      selectAll: () => setState(() => _selection.all(visible)),
                      invert: () => setState(() => _selection.invert(visible)),
                      between: () =>
                          setState(() => _selection.between(visible)),
                    )
                  : AppBar(
                      backgroundColor: showBackdrop ? Colors.transparent : null,
                      surfaceTintColor: showBackdrop
                          ? Colors.transparent
                          : null,
                      elevation: 0,
                      leading: Padding(
                        padding: const EdgeInsetsDirectional.only(start: 4),
                        child: barButton(
                          tooltip: MaterialLocalizations.of(context)
                              .backButtonTooltip,
                          icon: const Icon(Icons.arrow_back_rounded),
                          onPressed: () => Navigator.maybePop(context),
                        ),
                      ),
                      title: Text(
                        book.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      actions: [
                        barButton(
                          tooltip: book.favorite
                              ? context.l10n.bookUnfavorite
                              : context.l10n.bookFavorite,
                          onPressed: busy ? null : () => _action('favorite'),
                          icon: Icon(
                            book.favorite
                                ? Icons.favorite_rounded
                                : Icons.favorite_border_rounded,
                          ),
                        ),
                        if (current?.link != null)
                          barButton(
                            tooltip: context.l10n.update,
                            onPressed: busy ? null : () => _action('refresh'),
                            icon: const Icon(Icons.sync_rounded),
                          ),
                        PopupMenuButton<String>(
                          tooltip: context.l10n.bookActions,
                          enabled: !busy,
                          style: showBackdrop
                              ? IconButton.styleFrom(
                                  backgroundColor: colors.secondaryContainer,
                                  foregroundColor: colors.onSecondaryContainer,
                                )
                              : null,
                          onSelected: _action,
                          itemBuilder: (_) => [
                            PopupMenuItem(
                              value: 'share',
                              child: Row(
                                children: [
                                  const Icon(Icons.share_outlined, size: 18),
                                  const SizedBox(width: Space.sm),
                                  Expanded(child: Text(context.l10n.share)),
                                ],
                              ),
                            ),
                            PopupMenuItem(
                              value: 'info',
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.info_outline_rounded,
                                    size: 18,
                                  ),
                                  const SizedBox(width: Space.sm),
                                  Expanded(child: Text(context.l10n.bookInfo)),
                                ],
                              ),
                            ),
                            const PopupMenuDivider(),
                            PopupMenuItem(
                              value: 'search',
                              child: Text(context.l10n.bookSearch),
                            ),
                            PopupMenuItem(
                              value: 'notes',
                              child: Text(context.l10n.bookNotes),
                            ),
                            PopupMenuItem(
                              value: 'health',
                              child: Text(context.l10n.healthCheck),
                            ),
                            PopupMenuItem(
                              value: 'compare',
                              child: Text(context.l10n.comparisonTitle),
                            ),
                            PopupMenuItem(
                              value: 'export',
                              child: Text(context.l10n.exportEpub),
                            ),
                            if (AppServicesScope.bookWindowsOf(context)
                                .supported)
                              PopupMenuItem(
                                value: 'new_window',
                                child: Text(context.l10n.bookNewWindow),
                              ),
                            if (widget.library
                                case final BookOrganizer organizer)
                              BookOrganizationMenu(
                                organizer: organizer,
                                bookId: book.id,
                              ),
                            PopupMenuItem(
                              value: 'remove',
                              child: Text(context.l10n.bookRemove),
                            ),
                          ],
                        ),
                        const SizedBox(width: 4),
                      ],
                    ),
              floatingActionButton:
                  useFab && !selecting && current != null && startChapter >= 0
                  ? ValueListenableBuilder<bool>(
                      valueListenable: _compactResume,
                      builder: (context, compact, _) =>
                          FloatingActionButton.extended(
                            isExtended: !compact && _anchor == null,
                            tooltip: book.started
                                ? context.l10n.resume
                                : context.l10n.read,
                            shape: const StadiumBorder(),
                            backgroundColor: colors.primary,
                            foregroundColor: colors.onPrimary,
                            onPressed: busy ? null : () => _resume(current),
                            icon: const Icon(
                              Icons.play_arrow_rounded,
                              size: 22,
                            ),
                            label: Text(
                              book.started
                                  ? context.l10n.resume
                                  : context.l10n.read,
                            ),
                          ),
                    )
                  : null,
              bottomNavigationBar: selecting
                  ? ChapterActionBar(
                      rows: current.rows,
                      selected: selected,
                      mapped: current.mapped,
                      onAction: busy
                          ? null
                          : (action) => _change(current, action),
                    )
                  : null,
              body: Stack(
                children: [
                  if (showBackdrop)
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      height: 340,
                      child: IgnorePointer(
                        child: ClipRect(
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              Opacity(
                                opacity: .24,
                                child: ImageFiltered(
                                  imageFilter: ImageFilter.blur(
                                    sigmaX: 16,
                                    sigmaY: 16,
                                  ),
                                  child: FittedBox(
                                    fit: BoxFit.cover,
                                    child: BookCover(
                                      book: book,
                                      library: widget.library,
                                      width: 240,
                                    ),
                                  ),
                                ),
                              ),
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [
                                      colors.surface.withValues(alpha: .18),
                                      colors.surface.withValues(alpha: .78),
                                      colors.surface,
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  SafeArea(
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 720),
                        child: snapshot.hasError
                            ? EmptyPanel(
                                title: context.l10n.bookUnavailable,
                                message: context.l10n.bookRetry,
                                action: FilledButton(
                                  onPressed: _refresh,
                                  child: Text(context.l10n.retry),
                                ),
                              )
                            : current == null
                            ? const Center(child: LoadingSpinner())
                            : _chapters(current, visible, startChapter),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );

  Widget _chapters(_BookData current, List<int> visible, int start) {
    final parts = current.rows;
    final selecting = _selection.indices.isNotEmpty;
    return ChapterList(
      controller: _scroll,
      header: _header(current, visible, start),
      // Let the final row scroll above the floating Read or Resume action.
      endPadding: widget.settings.novelInfoFab && !selecting && start >= 0
          ? Space.target + 2 * Space.lg
          : 0,
      count: visible.length,
      anchor: _anchor == null ? null : visible.indexOf(_anchor!),
      row: (context, i) {
        final index = visible[i];
        final info = parts[index];
        final mapped = current.mapped.contains(index);
        return ChapterRow(
          key: ValueKey(index),
          index: index,
          info: info,
          mapped: mapped,
          current: index == book.chapter && book.started,
          selecting: selecting,
          selected: _selection.indices.contains(index),
          numbersOnly: _view.numbersOnly,
          highlight: _query.pattern,
          matchNumber: _query.number == index + 1,
          showUpload: _view.order == ChapterOrder.uploaded,
          extend: busy || !selecting
              ? null
              : () => setState(() => _selection.extend(visible, index)),
          open: busy || !info.available && !mapped
              ? null
              : () => _open(parts, index),
          select: busy
              ? null
              : () {
                  FocusScope.of(context).unfocus();
                  setState(() => _selection.toggle(index));
                },
          transfer: busy
              ? null
              : () => _change(
                  current,
                  info.available
                      ? ChapterAction.remove
                      : ChapterAction.download,
                  targets: [index],
                ),
        );
      },
    );
  }

  String? _updatedLabel() {
    final seconds = book.lastUpdated;
    if (!widget.settings.showLastUpdateTime ||
        !seconds.isFinite ||
        seconds <= 0 ||
        seconds > 253402300799) {
      return null;
    }
    final date = DateTime.fromMillisecondsSinceEpoch((seconds * 1000).round());
    final local = MaterialLocalizations.of(context);
    return context.l10n.optionsUpdatedAt(
      local.formatMediumDate(date),
      local.formatTimeOfDay(
        TimeOfDay.fromDateTime(date),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      ),
    );
  }

  Widget _header(_BookData current, List<int> visible, int start) {
    final type = Theme.of(context).textTheme;
    final link = current.link;
    final parts = current.rows;
    final canDownload = current.canDownload;
    final selecting = _selection.indices.isNotEmpty;
    final available = current.availableCount;
    return Column(
      children: [
        IgnorePointer(
          ignoring: selecting,
          child: Column(
            children: [
              FutureBuilder<bool>(
                future: tracked,
                builder: (_, status) {
                  return BookHeader(
                    title: book.title,
                    onSearch: busy ? null : () => _action('titleSearch'),
                    publicationStatus: link?.details.publicationStatus,
                    savedPublicationStatus: book.publicationStatus,
                    tracked: status.data ?? false,
                    onTrack: trackingSupported
                        ? () => showBookTracking(
                            context,
                            bookId: book.id,
                            title: book.title,
                            chapter:
                                parts.lastIndexWhere((row) => row.wasRead) + 1,
                            chapterCount: parts.length,
                          )
                        : null,
                    author: book.author,
                    source: link == null
                        ? null
                        : service.registry.find(link.sourceId)?.source.name ??
                              link.details.book.url.host,
                    chapters: parts.length,
                    read: current.readCount,
                    inLibrary: true,
                    cover: (width) => BookCover(
                      book: book,
                      library: widget.library,
                      width: width,
                    ),
                  );
                },
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: Space.sm),
                child: Row(
                  children: [
                    Expanded(
                      child: Tooltip(
                        message: context.l10n.categoryRuleOrganize,
                        child: FilledButton.icon(
                          onPressed: busy || selecting ? null : _organizeBook,
                          icon: const Icon(Icons.favorite_rounded),
                          label: Text(context.l10n.inLibrary),
                        ),
                      ),
                    ),
                    if (link != null) ...[
                      const SizedBox(width: Space.sm),
                      IconButton.filledTonal(
                        onPressed: busy || selecting
                            ? null
                            : () => _website(link),
                        tooltip: context.l10n.bookWebsite,
                        icon: const Icon(Icons.public_rounded),
                      ),
                    ],
                    if (current.origin != null) ...[
                      const SizedBox(width: Space.sm),
                      IconButton.filledTonal(
                        onPressed: busy || selecting
                            ? null
                            : () => _action('migrate'),
                        tooltip: context.l10n.migrate,
                        icon: const Icon(Icons.swap_horiz_rounded),
                      ),
                    ],
                  ],
                ),
              ),
              if (_updatedLabel() case final updated?)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: Space.xs),
                  child: Text(updated, style: type.bodySmall),
                ),
              if (!widget.settings.novelInfoFab && !selecting && start >= 0)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: Space.sm),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: busy ? null : () => _resume(current),
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: Text(
                        book.started ? context.l10n.resume : context.l10n.read,
                      ),
                    ),
                  ),
                ),
              if (link != null) BookSynopsis(text: link.details.summary),
              if (link?.details.genres case final genres?)
                BookTagChips(title: context.l10n.genres, tags: genres),
              BookTagChips(
                title: context.l10n.categories,
                tags: current.categories,
                onManage: busy ? null : _organizeBook,
              ),
              if (link != null)
                Wrap(
                  alignment: WrapAlignment.center,
                  children: [
                    TextButton.icon(
                      onPressed: busy ? null : () => _action('refresh'),
                      icon: const Icon(Icons.refresh_rounded),
                      label: Text(context.l10n.update),
                    ),
                    TextButton.icon(
                      onPressed: busy || (!canDownload && !downloading)
                          ? null
                          : downloading
                          ? () => _action('queue')
                          : () => _change(
                              current,
                              ChapterAction.download,
                              targets: current.mapped,
                            ),
                      icon: const Icon(Icons.download_outlined),
                      label: Text(
                        downloading
                            ? context.l10n.downloads
                            : context.l10n.downloadAll,
                      ),
                    ),
                  ],
                ),
              Text(
                available == 0
                    ? context.l10n.bookCount(book.count)
                    : context.l10n.bookOfflineStatus(available, book.count),
                style: type.bodyMedium,
              ),
              const SizedBox(height: Space.md),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  icon: const Icon(Icons.menu_book_rounded),
                  onPressed: busy || start < 0 ? null : () => _resume(current),
                  label: Text(
                    start < 0
                        ? context.l10n.bookNoOffline
                        : book.finished
                        ? context.l10n.bookAgain
                        : book.started
                        ? context.l10n.continueReading
                        : context.l10n.bookStart,
                  ),
                ),
              ),
              const SizedBox(height: Space.md),
              BookReviewStrip(bookId: book.id, bookTitle: book.title),
              if (widget.settings.showCharacterArtInDetails)
                ActionTile(
                  icon: Icons.palette_outlined,
                  title: context.l10n.characterArtGallery,
                  onTap: busy || selecting
                      ? null
                      : () => showCharacterArtGalleryPage(
                          context,
                          bookTitle: book.title,
                          bookAuthor: book.author,
                        ),
                ),
              SimilarTitles(
                service: service,
                settings: widget.settings,
                bookId: book.id,
                title: book.title,
                sourceId: link?.sourceId ?? book.sourceId,
                originalUrl: link?.details.book.url.toString(),
                onSave: service.save,
                genres: link?.details.genres,
                explore: false,
                enabled: !busy && !selecting,
                onReturn: _refresh,
              ),
            ],
          ),
        ),
        const SizedBox(height: Space.md),
        ChapterTools(
          view: _view,
          search: _searching ? _search : null,
          searchFocus: _searchFocus,
          active: !busy && !selecting,
          onSearch: _toggleSearch,
          visibleCount: visible.length,
          totalCount: parts.length,
          onSubmit: (value) {
            if (busy || selecting || value.trim().isEmpty) return;
            final query = ChapterSearch(value);
            final matches = query.results(parts, current.prepared);
            if (matches.isEmpty) return;
            _searchFocus.unfocus();
            final index = matches.first;
            if (matches.length == 1 &&
                (parts[index].available || current.mapped.contains(index))) {
              unawaited(_open(parts, index));
              return;
            }
            if (_scroll.hasClients) _scroll.jumpTo(0);
            setState(() => _anchor = index);
          },
          onQuery: (value) => setState(() {
            _anchor = null;
            _query = ChapterSearch(value);
          }),
          onView: _setView,
          onDownload: canDownload ? () => _chooseDownloads(current) : null,
          onLocate:
              book.started && book.chapter >= 0 && book.chapter < parts.length
              ? () => _locate(visible)
              : null,
          onFirstUnread: visible.any((i) => !parts[i].wasRead)
              ? () => _jumpToFirstUnread(parts, visible)
              : null,
        ),
        if (visible.isEmpty)
          Padding(
            padding: Space.sheet,
            child: Text(context.l10n.noMatchesFound),
          ),
      ],
    );
  }
}

/// Keep the same page subtree while its optional local cover color loads.
class _BookAccent extends StatefulWidget {
  const _BookAccent({
    required this.library,
    required this.book,
    required this.settings,
    required this.child,
  });

  final LibraryRepository library;
  final Book book;
  final ReadingPreferences settings;
  final Widget child;

  @override
  State<_BookAccent> createState() => _BookAccentState();
}

class _BookAccentState extends State<_BookAccent> {
  int _revision = 0;
  Color? _seed;
  (LibraryRepository, int, double, double)? _source;

  @override
  void initState() {
    super.initState();
    widget.settings.addListener(_changed);
  }

  bool _private = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _private = SecurityScope.maybeOf(context)?.hideArtwork == true;
    _load();
  }

  @override
  void didUpdateWidget(_BookAccent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.settings != oldWidget.settings) {
      oldWidget.settings.removeListener(_changed);
      widget.settings.addListener(_changed);
    }
    _load();
  }

  void _changed() {
    if (_load()) setState(() {});
  }

  bool _load() {
    final library = widget.library;
    final book = widget.book;
    final enabled =
        !_private &&
        widget.settings.coverTheme &&
        widget.settings.palette != Palette.ink &&
        book.hasCover &&
        library is CoverAccentReader;
    final source = enabled
        ? (library, book.id, book.fetchedAt, book.lastUpdated)
        : null;
    if (source == _source) return false;
    _source = source;
    _seed = null;
    final request = ++_revision;
    if (source != null) {
      final accents = library as CoverAccentReader;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted || request != _revision) return;
        try {
          final accent = await accents.coverAccent(book.id);
          if (accent != null && mounted && request == _revision) {
            setState(() => _seed = Color(accent));
          }
        } catch (_) {
          // A missing or unreadable cover never blocks opening the book.
        }
      });
    }
    return true;
  }

  @override
  void dispose() {
    widget.settings.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final seed = _seed;
    if (seed == null) return Theme(data: theme, child: widget.child);
    final accents = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: theme.brightness,
    );
    final colors = theme.colorScheme.copyWith(
      primary: accents.primary,
      onPrimary: accents.onPrimary,
      primaryContainer: accents.primaryContainer,
      onPrimaryContainer: accents.onPrimaryContainer,
      secondary: accents.secondary,
      onSecondary: accents.onSecondary,
      secondaryContainer: accents.secondaryContainer,
      onSecondaryContainer: accents.onSecondaryContainer,
    );
    return Theme(
      data: theme.copyWith(colorScheme: colors),
      child: widget.child,
    );
  }
}
