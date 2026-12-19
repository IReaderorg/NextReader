import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../settings.dart';
import '../../reader/presentation/reader_page.dart';
import '../../reader/presentation/notebook/notebook.dart';
import '../../tracking/tracking.dart';
import '../../translation/translation.dart';
import '../../downloads/domain/source_library.dart';
import '../../migration/domain/migration.dart';
import '../../migration/presentation/migration_dialog.dart';
import '../domain/library.dart';
import '../../downloads/download_services.dart';
import '../../downloads/domain/linked_library.dart';
import '../../downloads/presentation/downloads_page.dart';
import '../../platform/platform_services.dart';
import '../../sources/domain/source.dart';
import '../../sources/presentation/source_comparison_page.dart';
import 'book_header.dart';
import 'book_cover.dart';
import 'chapter_health_sheet.dart';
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
  Set<int> mapped,
  LinkedBook? link,
  MigrationOrigin? origin,
  List<String> categories,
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
    return (
      rows: rows,
      link: link,
      origin: origin,
      prepared: prepared,
      categories: categories,
      mapped:
          link?.byIndex.keys.where((i) => i >= 0 && i < rows.length).toSet() ??
          <int>{},
    );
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
    _search.dispose();
    _scroll.dispose();
    trackingChanges.removeListener(_checkTracking);
    unawaited(_subscription.cancel());
    super.dispose();
  }

  late ChapterView _view = ChapterView.restore(
    widget.settings.chapterView(book.id),
  );
  final _selection = ChapterSelection();
  final _search = TextEditingController();
  final _scroll = ScrollController();
  int? _anchor;
  bool _searching = false;
  String _query = '';
  bool busy = false;
  int _refreshRequest = 0;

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
    // Download completion can overlap a refresh from a user action.
    final request = ++_refreshRequest;
    try {
      final updated = (await widget.library.shelfPage([book.id])).single;
      if (!mounted || request != _refreshRequest) return;
      setState(() {
        book = updated;
        data = _load();
      });
    } catch (_) {
      if (mounted && request == _refreshRequest) {
        notify(context, context.l10n.shelfRefreshBookFailed);
      }
    }
  }

  Future<void> _setView(ChapterView view) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await widget.settings.saveChapterView(book.id, view.encode());
      if (mounted) {
        setState(() {
          _view = view;
          _anchor = null;
          _selection.indices.clear();
          data = _load();
        });
      }
    } catch (_) {
      if (mounted) notify(context, context.l10n.error);
    } finally {
      if (mounted) setState(() => busy = false);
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
    setState(() => busy = true);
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
          notify(context, 'Download chapters before translating them.');
          return;
        }
        final chapters = <({int index, String title, String text})>[];
        for (final i in indices) {
          final loaded = await widget.library.read(book.id, i);
          if (loaded.text.trim().isNotEmpty) {
            chapters.add((index: i, title: loaded.title, text: loaded.text));
          }
        }
        if (!mounted || chapters.isEmpty) return;
        final queued = await showBatchChapterTranslation(
          context,
          bookId: book.id,
          chapters: chapters,
        );
        if (!mounted || !queued) return;
        _selection.indices.clear();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              chapters.length == 1
                  ? 'Queued 1 chapter for translation'
                  : 'Queued ${chapters.length} chapters for translation',
            ),
            action: SnackBarAction(
              label: 'View queue',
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
            final strings = context.l10n;
            notify(
              context,
              strings.chaptersQueuedForDownload(
                strings.formatNumber(valid.length),
              ),
            );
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
      if (action != ChapterAction.download) await _refresh();
    } catch (error) {
      if (mounted) {
        notify(
          context,
          error is SourceFailure ? error.message : context.l10n.error,
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _chooseDownloads(_BookData current) async {
    final indices = await chapterDownloads(context, current.rows);
    if (mounted && indices != null) {
      await _change(current, ChapterAction.download, targets: indices);
    }
  }

  void _locate() {
    FocusScope.of(context).unfocus();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() => _anchor = book.chapter);
  }

  void _toggleSearch() {
    setState(() {
      _anchor = null;
      _searching = !_searching;
      if (!_searching) {
        _search.clear();
        _query = '';
      }
    });
  }

  Future<void> _organizeBook() async {
    await sheet<void>(
      context,
      CollectionsSheet(library: widget.library, bookId: book.id),
    );
    if (mounted) await _refresh();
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
                  : (indices) async {
                      await service.evictMany(book.id, indices.toSet());
                      await service.download(book, indices);
                      if (mounted) {
                        notify(
                          context,
                          context.l10n.healthQueued(indices.length),
                        );
                      }
                    },
            ),
          );
          if (!mounted) return;
          if (openIndex != null) {
            await _open(current.rows, openIndex!);
          } else {
            await _refresh();
          }
        case 'compare':
          final current = await data;
          await service.registry.load();
          if (!mounted) return;
          final enabledSources = [
            for (final entry in service.registry.entries)
              if (entry.enabled) entry.source,
          ];
          await Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => SourceComparisonPage(
                bookTitle: book.title,
                currentChapters: current.rows.length,
                currentSourceId: current.link?.sourceId,
                sources: enabledSources,
                catalog: service.catalog,
                onSave: service.save,
              ),
            ),
          );
          if (mounted) await _refresh();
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
        case 'queue':
          await showDownloads(context);
          if (mounted) await _refresh();
        case 'favorite':
          await widget.library.favorite(book.id, !book.favorite);
          await _refresh();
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
          final saved = await widget.library.export(book);
          if (mounted && saved) {
            notify(
              context,
              'EPUB exported (${book.count} ${book.count == 1 ? 'chapter' : 'chapters'}).',
            );
          }
        case 'new_window':
          final opened = await multiWindowOpener.openBookWindow(
            bookId: book.id,
          );
          if (mounted && !opened) {
            notify(context, 'Could not open a new window on this platform.');
          }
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
  Widget build(BuildContext context) => FutureBuilder<_BookData>(
    future: data,
    builder: (context, snapshot) {
      final current = snapshot.data;
      final visible = current == null
          ? const <int>[]
          : searchChapters(current.rows, current.prepared, _query);
      final selected = _selection.indices;
      final selecting = current != null && selected.isNotEmpty;
      void clear() => setState(selected.clear);
      final colors = Theme.of(context).colorScheme;
      final simple = MediaQuery.disableAnimationsOf(context);
      final resume = book.finished ? 0 : book.chapter;
      final startChapter = current == null
          ? -1
          : (resume >= 0 &&
                    resume < current.rows.length &&
                    (current.rows[resume].available ||
                        current.link?.byIndex.containsKey(resume) == true)
                ? resume
                : current.rows.indexed
                          .where(
                            (r) =>
                                r.$2.available ||
                                current.link?.byIndex.containsKey(r.$1) == true,
                          )
                          .firstOrNull
                          ?.$1 ??
                      -1);
      final pillBg = colors.surfaceContainerHighest.withValues(alpha: .86);
      return PopScope(
        canPop: !selecting,
        onPopInvokedWithResult: (popped, _) {
          if (!popped && selecting && !busy) clear();
        },
        child: Scaffold(
          extendBodyBehindAppBar: !selecting,
          appBar: selecting
              ? chapterSelectionBar(
                  context,
                  count: selected.length,
                  busy: busy,
                  close: clear,
                  selectAll: () => setState(() => _selection.all(visible)),
                  invert: () => setState(() => _selection.invert(visible)),
                  between: () => setState(() => _selection.between(visible)),
                )
              : AppBar(
                  backgroundColor: Colors.transparent,
                  surfaceTintColor: Colors.transparent,
                  elevation: 0,
                  leadingWidth: 60,
                  leading: Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: 10,
                      top: 6,
                      bottom: 6,
                    ),
                    child: Material(
                      color: pillBg,
                      borderRadius: BorderRadius.circular(12),
                      clipBehavior: Clip.antiAlias,
                      child: IconButton(
                        tooltip: MaterialLocalizations.of(context)
                            .backButtonTooltip,
                        icon: const Icon(Icons.arrow_back_rounded),
                        onPressed: () => Navigator.maybePop(context),
                      ),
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
                    Padding(
                      padding: const EdgeInsetsDirectional.only(
                        end: 10,
                        top: 6,
                        bottom: 6,
                      ),
                      child: Material(
                        color: pillBg,
                        borderRadius: BorderRadius.circular(12),
                        clipBehavior: Clip.antiAlias,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: context.l10n.categoryRuleOrganize,
                              icon: const Icon(Icons.category_outlined),
                              onPressed: _organizeBook,
                            ),
                            IconButton(
                              tooltip: book.favorite
                                  ? 'Remove favorite'
                                  : 'Add to favorites',
                              onPressed: busy
                                  ? null
                                  : () => _action('favorite'),
                              icon: Icon(
                                book.favorite
                                    ? Icons.favorite_rounded
                                    : Icons.favorite_border_rounded,
                              ),
                            ),
                            if (current?.link != null)
                              IconButton(
                                tooltip: context.l10n.update,
                                onPressed: busy
                                    ? null
                                    : () => _action('refresh'),
                                icon: const Icon(Icons.sync_rounded),
                              ),
                            PopupMenuButton<String>(
                              tooltip: 'Book actions',
                              enabled: !busy,
                              onSelected: _action,
                              itemBuilder: (_) => [
                                const PopupMenuItem(
                                  value: 'search',
                                  child: Text('Search in book'),
                                ),
                                const PopupMenuItem(
                                  value: 'notes',
                                  child: Text('Notes'),
                                ),
                                PopupMenuItem(
                                  value: 'health',
                                  child: Text(context.l10n.healthCheck),
                                ),
                                const PopupMenuItem(
                                  value: 'compare',
                                  child: Text('Compare sources'),
                                ),
                                const PopupMenuItem(
                                  value: 'export',
                                  child: Text('Export EPUB'),
                                ),
                                if (multiWindowOpener.supported)
                                  const PopupMenuItem(
                                    value: 'new_window',
                                    child: Text('Open in new window'),
                                  ),
                                const PopupMenuItem(
                                  value: 'remove',
                                  child: Text('Remove from library'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
          floatingActionButton:
              !selecting && current != null && startChapter >= 0
              ? FloatingActionButton.extended(
                  tooltip: book.started
                      ? context.l10n.resume
                      : context.l10n.read,
                  shape: const StadiumBorder(),
                  backgroundColor: colors.primary,
                  foregroundColor: colors.onPrimary,
                  onPressed: busy
                      ? null
                      : () => _open(current.rows, startChapter),
                  icon: const Icon(Icons.play_arrow_rounded, size: 22),
                  label: Text(
                    book.started ? context.l10n.resume : context.l10n.read,
                  ),
                )
              : null,
          bottomNavigationBar: selecting
              ? ChapterActionBar(
                  rows: current.rows,
                  selected: selected,
                  mapped: current.mapped,
                  onAction: busy ? null : (action) => _change(current, action),
                )
              : null,
          body: Stack(
            children: [
              if (!simple && book.hasCover)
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
                            title: 'Chapters unavailable',
                            message: 'Try reading the library again.',
                            action: FilledButton(
                              onPressed: _refresh,
                              child: Text(context.l10n.retry),
                            ),
                          )
                        : current == null
                        ? const Center(child: CircularProgressIndicator())
                        : _chapters(current, visible),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _chapters(_BookData current, List<int> visible) {
    final parts = current.rows;
    final selecting = _selection.indices.isNotEmpty;
    return ChapterList(
      controller: _scroll,
      header: _header(current, visible),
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

  Widget _header(_BookData current, List<int> visible) {
    final type = Theme.of(context).textTheme;
    final link = current.link;
    final parts = current.rows;
    final canDownload = current.mapped.any((i) => !parts[i].available);
    final selecting = _selection.indices.isNotEmpty;
    final available = parts.where((p) => p.available).length;
    final resume = book.finished ? 0 : book.chapter;
    final start =
        resume >= 0 &&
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

    return Column(
      children: [
        IgnorePointer(
          ignoring: selecting,
          child: Column(
            children: [
              FutureBuilder<bool>(
                future: tracked,
                builder: (_, status) {
                  final (statusLabel, statusIcon) = book.finished
                      ? ('Completed', Icons.check_circle_outline_rounded)
                      : book.started
                      ? ('Reading', Icons.auto_stories_rounded)
                      : link != null
                      ? ('Ongoing', Icons.schedule_rounded)
                      : ('Local', Icons.menu_book_rounded);
                  return BookHeader(
                    title: book.title,
                    status: statusLabel,
                    statusIcon: statusIcon,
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
                    read: parts.where((c) => c.wasRead).length,
                    cover: (width) => BookCover(
                      book: book,
                      library: widget.library,
                      width: width,
                    ),
                  );
                },
              ),
              if (link != null) BookSynopsis(text: link.details.summary),
              BookTagChips(
                title: context.l10n.categories,
                tags: current.categories,
                onManage: busy ? null : _organizeBook,
              ),
              if (link != null || current.origin != null)
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (current.origin != null)
                      TextButton.icon(
                        onPressed: busy ? null : () => _action('migrate'),
                        icon: const Icon(Icons.swap_horiz_rounded),
                        label: Text(context.l10n.migrate),
                      ),
                    if (link != null) ...[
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
                  onPressed: start < 0 ? null : () => _open(parts, start),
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
              const SizedBox(height: Space.md),
              BookReviewStrip(bookId: book.id, bookTitle: book.title),
            ],
          ),
        ),
        const SizedBox(height: Space.md),
        ChapterTools(
          view: _view,
          search: _searching ? _search : null,
          active: !busy && !selecting,
          onSearch: _toggleSearch,
          onQuery: (value) => setState(() {
            _anchor = null;
            _query = value;
          }),
          onView: _setView,
          onDownload: canDownload ? () => _chooseDownloads(current) : null,
          onLocate: book.started && visible.contains(book.chapter)
              ? _locate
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
