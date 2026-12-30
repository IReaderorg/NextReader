import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../sources/domain/registry.dart';
import '../../sources/domain/saved_media.dart'
    show MediaHistoryStore, MediaVisit, SavedMedia;
import '../../sources/presentation/saved_media_access.dart';
import '../domain/shelf/shelf_media.dart';
import 'book_cover.dart';
import 'book_tile.dart';
import 'book_viewport.dart';
import 'library_modes.dart';
import 'library_resume.dart';

/// One local installation snapshot for the rendered shelf. Label and source
/// changes can redraw visible tiles without re-querying book IDs or positions.
class LibrarySourceNames extends StatefulWidget {
  const LibrarySourceNames({
    super.key,
    required this.registry,
    required this.builder,
  });
  final SourceRegistry registry;
  final WidgetBuilder builder;

  @override
  State<LibrarySourceNames> createState() => _LibrarySourceNamesState();
}

class _LibrarySourceNamesState extends State<LibrarySourceNames> {
  late Stream<void> _changes = _watch(widget.registry);

  Stream<void> _watch(SourceRegistry registry) async* {
    try {
      await registry.load();
    } catch (_) {
      // Books stay usable if the local installation list cannot be read.
    }
    yield null;
    yield* registry.changes;
  }

  @override
  void didUpdateWidget(LibrarySourceNames oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.registry, oldWidget.registry)) {
      _changes = _watch(widget.registry);
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<void>(
    stream: _changes,
    builder: (context, _) => widget.builder(context),
  );
}

/// The repository owns filtering, cursor order, cached thumbnails and progress.
/// The universal shelf hosts a horizontal page in its existing scroll view.
/// Dedicated modes use the same lazy viewport and frames as the book shelf.
class LibraryMediaView extends StatefulWidget {
  const LibraryMediaView({
    super.key,
    required this.queries,
    required this.registry,
    required this.settings,
    required this.mode,
    required this.style,
    required this.search,
    required this.showResume,
    required this.onSources,
    required this.openItem,
    this.openVisit,
    this.debounceSearch = false,
    this.history = false,
    this.onPresence,
    this.emptyBooks,
  });

  final LibraryMediaQueries queries;
  final SourceRegistry registry;
  final ReadingPreferences settings;
  final LibraryMode mode;
  final LibraryStyle style;
  final String? search;
  final bool debounceSearch;
  final bool history;
  final ValueChanged<bool>? onPresence;
  final bool showResume;
  final VoidCallback onSources;
  final Future<void> Function(BuildContext context, SavedMedia item) openItem;
  final Future<void> Function(
    BuildContext context,
    MediaVisit visit,
    bool Function() current,
  )?
  openVisit;
  final Widget? emptyBooks;

  @override
  State<LibraryMediaView> createState() => _LibraryMediaViewState();
}

// Keep membership actions and local visit tokens in different namespaces.
// Both use the same columns, artwork and paging controls.
class _Row {
  const _Row.saved(LibraryMediaItem item) : saved = item, visit = null;
  const _Row.history(MediaVisit item) : visit = item, saved = null;

  final LibraryMediaItem? saved;
  final MediaVisit? visit;
  Object get id => visit?.token ?? saved!.media.id;
  String get title => visit?.title ?? saved!.media.title;
  String get kind => visit?.kind ?? saved!.media.kind;
  String? get positionTitle => visit?.positionTitle ?? saved?.positionTitle;
  double? get progress => visit?.progress ?? saved?.progress;
  Uint8List? get artwork => visit?.artwork ?? saved?.artwork;
  bool get hasPosition => saved?.media.hasPosition ?? (visit?.progress != null);
}

typedef _Page = ({List<_Row> items, bool hasMore, _Row? resume});

class _LibraryMediaViewState extends State<LibraryMediaView> {
  final _cursors = <Object?>[null];
  Future<_Page>? _page;
  Timer? _debounce;
  bool _readingFilter = false;
  bool _filterWaiting = false;
  bool _opening = false;

  bool get _rail =>
      widget.mode == LibraryMode.universal && widget.emptyBooks == null;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(LibraryMediaView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mode != widget.mode ||
        oldWidget.history != widget.history ||
        (oldWidget.emptyBooks == null) != (widget.emptyBooks == null) ||
        oldWidget.search != widget.search ||
        !identical(oldWidget.queries, widget.queries) ||
        !identical(oldWidget.registry, widget.registry)) {
      _cursors.length = 1;
      _start();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  void _start() {
    _debounce?.cancel();
    _filterWaiting = false;
    _page = null;
    // Global search and the universal shelf already wait for a settled query.
    if (widget.debounceSearch && widget.search?.isNotEmpty == true) {
      _debounce = Timer(const Duration(milliseconds: 180), _search);
    } else {
      _page = _load();
    }
  }

  // A slow page includes artwork. Keep only the latest settled filter behind
  // it, while clearing the search can still reopen the shelf immediately.
  void _search() {
    if (!mounted || savedMediaAccess(context) == null) return;
    if (_readingFilter) {
      _filterWaiting = true;
      return;
    }
    _readingFilter = true;
    final page = _load().whenComplete(() {
      _readingFilter = false;
      if (_filterWaiting) {
        _filterWaiting = false;
        _search();
      }
    });
    setState(() {
      _page = page;
    });
  }

  Future<_Page> _load() async {
    final owner = widget;
    final before = _cursors.last;
    final limit = _rail ? 8 : 24;
    final search = owner.search ?? '';
    final Object store = owner.registry.repository;
    final _Page page;
    if (owner.history &&
        owner.openVisit != null &&
        store is MediaHistoryStore) {
      final result = await store.mediaVisits(
        search: search,
        before: before as String?,
        limit: limit,
      );
      page = (
        items: result.items.map(_Row.history).toList(growable: false),
        hasMore: result.hasMore,
        resume: null,
      );
    } else {
      final result = await owner.queries.queryLibraryMedia(
        mode: owner.history ? 'history' : owner.mode.name,
        search: search,
        before: before as int?,
        limit: limit,
      );
      final resume = result.resume;
      page = (
        items: result.items.map(_Row.saved).toList(growable: false),
        hasMore: result.hasMore,
        resume: resume == null ? null : _Row.saved(resume),
      );
    }
    if (owner.onPresence != null &&
        mounted &&
        before == null &&
        _cursors.last == null &&
        owner.history == widget.history &&
        owner.search == widget.search &&
        identical(owner.queries, widget.queries) &&
        identical(owner.registry, widget.registry) &&
        !widget.settings.incognito) {
      widget.onPresence?.call(page.items.isNotEmpty);
    }
    return page;
  }

  void _refresh() {
    if (!mounted || widget.settings.incognito) return;
    _debounce?.cancel();
    final page = _load();
    setState(() {
      _page = page;
    });
  }

  VoidCallback _openAction(_Row row) {
    final request = _page;
    return () {
      // A page turn can retire this row before its tap callback is removed.
      if (!mounted || !identical(request, _page) || widget.settings.incognito) {
        return;
      }
      unawaited(_open(row));
    };
  }

  Future<void> _open(_Row row) async {
    if (_opening || ModalRoute.isCurrentOf(context) != true) return;
    final page = _page;
    _opening = true;
    try {
      if (row.visit case final visit?) {
        await widget.openVisit!(
          context,
          visit,
          () => mounted && identical(page, _page) && !widget.settings.incognito,
        );
      } else {
        await widget.openItem(context, row.saved!.media);
      }
    } catch (_) {
      if (mounted &&
          identical(page, _page) &&
          savedMediaAccess(context) != null) {
        notify(context, context.l10n.savedMediaFailed);
      }
    } finally {
      _opening = false;
      if (mounted &&
          identical(page, _page) &&
          savedMediaAccess(context) != null) {
        // A fresh visit can move the opened work ahead of the old cursor.
        if (widget.history) _cursors.length = 1;
        _refresh();
      }
    }
  }

  Widget _art(_Row row, ShelfLayout layout) {
    final (icon, _) = savedMediaKind(context.l10n, row.kind);
    final bytes = row.artwork;
    return BookArtwork(
      identity: (row.id, bytes),
      seed: row.saved?.media.id ?? row.id.hashCode,
      width: null,
      load: bytes == null ? null : () async => bytes,
      missingLabel: layout == ShelfLayout.cover
          ? BookCaption(title: row.title, author: '', overlay: true)
          : Center(
              child: Icon(icon, color: Theme.of(context).colorScheme.onSurface),
            ),
    );
  }

  Widget _tile(_Row row, ShelfLayout layout, double? ratio) {
    final style = widget.style;
    final s = context.l10n;
    final (_, kind) = savedMediaKind(s, row.kind);
    final visit = row.visit;
    final source = visit == null
        ? savedMediaSourceName(context, row.saved!.media)
        : savedMediaAccess(context)?.installationFor(visit.sourceId)?.name;
    final noSource = source == null;
    final mark = style.progress && row.hasPosition && row.progress == null;
    final colors = Theme.of(context).colorScheme;
    final details = [
      if (source == null) s.savedMediaUnavailable,
      if (style.progress && row.positionTitle != null)
        row.positionTitle!
      else if (style.progress && row.hasPosition && row.progress == null)
        s.savedMediaPosition,
      if (style.metadata) kind,
      if (style.source && source != null) source,
    ];
    return BookTile(
      key: visit == null
          ? ValueKey(row.saved!.media.id)
          : ValueKey(visit.token),
      title: row.title,
      author: details.join(' · '),
      layout: layout,
      coverRatio: ratio,
      progress: style.progress ? row.progress : null,
      badges: layout == ShelfLayout.cover && (noSource || mark)
          ? Tooltip(
              message: noSource
                  ? s.savedMediaUnavailable
                  : s.savedMediaPosition,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest,
                  borderRadius: Space.book,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(Space.xs),
                  child: Icon(
                    noSource ? Icons.block_rounded : Icons.bookmark_rounded,
                    size: 18,
                    color: colors.onSurface,
                  ),
                ),
              ),
            )
          : null,
      cover: _art(row, layout),
      // A disabled source can never open media, but its local visit can
      // still be removed without reinstalling the source.
      onTap: source == null && visit == null ? null : _openAction(row),
    );
  }

  Widget? _resume(_Row? row) {
    if (row == null ||
        !widget.showResume ||
        !widget.style.resume ||
        widget.search != null ||
        _cursors.length > 1) {
      return null;
    }
    final source = savedMediaSourceName(context, row.saved!.media);
    if (source == null) return null;
    final style = widget.style;
    return LibraryResume(
      art: _art(row, ShelfLayout.list),
      ratio: _ratio(row) ?? Space.coverRatio,
      title: row.title,
      label: context.l10n.resume,
      details: [
        if (style.progress && row.positionTitle != null) row.positionTitle!,
        if (style.source) source,
      ].join(' · '),
      progress: style.progress ? row.progress : null,
      nextTitle: style.metadata ? row.saved!.nextTitle : null,
      nextLabel: switch (savedMediaLayout(row.kind)) {
        LibraryMode.series => context.l10n.libraryModesNextEpisode,
        LibraryMode.manga => context.l10n.nextChapter,
        _ => null,
      },
      onOpen: _openAction(row),
    );
  }

  double? _ratio(_Row row) =>
      widget.style.ratioFor(_rail ? savedMediaLayout(row.kind) : widget.mode);

  Widget? _pager(_Page page) {
    if (!page.hasMore && _cursors.length == 1) return null;
    final s = context.l10n;
    final request = _page;
    void turn(Object? before) {
      // The old controls can still receive input until the next frame.
      if (!mounted || !identical(request, _page) || widget.settings.incognito) {
        return;
      }
      if (before == null) {
        _cursors.removeLast();
      } else {
        _cursors.add(before);
      }
      _refresh();
    }

    return Row(
      children: [
        IconButton(
          tooltip: s.imageReaderPrevious,
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: _cursors.length == 1 ? null : () => turn(null),
        ),
        Expanded(
          child: Text(
            s.savedMediaPage(_cursors.length),
            textAlign: TextAlign.center,
          ),
        ),
        IconButton(
          tooltip: s.nextPage,
          icon: const Icon(Icons.arrow_forward_rounded),
          onPressed: !page.hasMore || page.items.isEmpty
              ? null
              : () => turn(page.items.last.id),
        ),
      ],
    );
  }

  Widget _horizontal(_Page page) {
    final s = context.l10n;
    final scaler = MediaQuery.textScalerOf(context);
    // Keep the original artwork shape even with large captions. Leave a
    // glimpse of the next item on phones when an episode uses a wide frame.
    final height = scaler.scale(14) > 20 ? 184.0 : 148.0;
    final caption = 10 + scaler.scale(56);
    final resume = _resume(page.resume);
    final pager = _pager(page);
    final heading = SectionHeader(
      s.savedMediaTitle,
      icon: Icons.video_library_outlined,
    );
    return LayoutBuilder(
      builder: (context, box) {
        final inline =
            pager != null &&
            box.maxWidth >= Space.tablet &&
            scaler.scale(14) <= 20;
        final available = box.maxWidth - 2 * Space.shelfMargin - Space.lg;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ?resume,
            if (inline)
              Row(
                children: [
                  Expanded(child: heading),
                  SizedBox(width: 220, child: pager),
                ],
              )
            else
              heading,
            SizedBox(
              height: height + caption,
              child: ListView.separated(
                key: ValueKey(_cursors.last),
                primary: false,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(
                  horizontal: Space.shelfMargin,
                ),
                itemCount: page.items.length,
                separatorBuilder: (_, _) => const SizedBox(width: Space.sm),
                itemBuilder: (context, index) {
                  final row = page.items[index];
                  final ratio = _ratio(row) ?? Space.coverRatio;
                  return SizedBox(
                    width: available.clamp(1.0, height / ratio).toDouble(),
                    child: _tile(row, ShelfLayout.comfortable, ratio),
                  );
                },
              ),
            ),
            if (!inline && pager != null) pager,
          ],
        );
      },
    );
  }

  Widget _results(_Page page) {
    final s = context.l10n;
    if (page.items.isEmpty) {
      if (_cursors.length > 1) return _pager(page)!;
      if (widget.emptyBooks != null) return widget.emptyBooks!;
      if (_rail) return const SizedBox.shrink();
      final searching = widget.search?.isNotEmpty == true;
      return EmptyPanel(
        icon: widget.mode.icon,
        title: searching ? s.savedMediaNoResults : s.libraryModesNoMedia,
        message: searching ? s.savedMediaTrySearch : s.savedMediaHint,
        action: searching
            ? null
            : FilledButton.icon(
                onPressed: widget.onSources,
                icon: const Icon(Icons.explore_rounded),
                label: Text(s.shelfBrowseSources),
              ),
      );
    }
    if (_rail) return _horizontal(page);
    final settings = widget.settings;
    final style = widget.style;
    final ratio = style.ratioFor(widget.mode);
    return BookViewport(
      key: ValueKey((widget.mode, _cursors.last)),
      layout: style.layout ?? settings.layout,
      columns: style.columnsFor(settings, MediaQuery.orientationOf(context)),
      coverRatio: ratio,
      itemCount: page.items.length,
      header: _resume(page.resume),
      footer: _pager(page),
      itemBuilder: (_, index, layout) =>
          _tile(page.items[index], layout, ratio),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (savedMediaAccess(context) == null) return const SizedBox.shrink();
    return FutureBuilder<_Page>(
      future: _page,
      builder: (context, state) {
        if (state.connectionState != ConnectionState.done) {
          return _rail
              ? const LoadingBar()
              : const Center(child: LoadingSpinner.page());
        }
        if (state.hasError) {
          final s = context.l10n;
          if (!_rail) {
            return EmptyPanel(
              icon: widget.mode.icon,
              title: s.savedMediaFailed,
              message: s.savedMediaHint,
              action: TextButton(onPressed: _refresh, child: Text(s.retry)),
            );
          }
          return Center(
            child: TextButton.icon(
              onPressed: _refresh,
              icon: const Icon(Icons.refresh_rounded),
              label: Text(s.savedMediaFailed),
            ),
          );
        }
        final page = state.requireData;
        if (page.items.isEmpty) return _results(page);
        return LibrarySourceNames(
          registry: widget.registry,
          builder: (_) => _results(page),
        );
      },
    );
  }
}
