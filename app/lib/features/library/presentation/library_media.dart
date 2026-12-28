import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../sources/domain/registry.dart';
import '../../sources/domain/saved_media.dart' show SavedMedia;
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
    this.debounceSearch = false,
    this.emptyBooks,
  });

  final LibraryMediaQueries queries;
  final SourceRegistry registry;
  final ReadingPreferences settings;
  final LibraryMode mode;
  final LibraryStyle style;
  final String? search;
  final bool debounceSearch;
  final bool showResume;
  final VoidCallback onSources;
  final Future<void> Function(BuildContext context, SavedMedia item) openItem;
  final Widget? emptyBooks;

  @override
  State<LibraryMediaView> createState() => _LibraryMediaViewState();
}

class _LibraryMediaViewState extends State<LibraryMediaView> {
  final _cursors = <int?>[null];
  Future<LibraryMediaPage>? _page;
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

  Future<LibraryMediaPage> _load() async {
    return widget.queries.queryLibraryMedia(
      mode: widget.mode.name,
      search: widget.search ?? '',
      before: _cursors.last,
      limit: _rail ? 8 : 24,
    );
  }

  void _refresh() {
    if (!mounted || widget.settings.incognito) return;
    _debounce?.cancel();
    final page = _load();
    setState(() {
      _page = page;
    });
  }

  Future<void> _open(LibraryMediaItem row) async {
    if (_opening || ModalRoute.isCurrentOf(context) != true) return;
    final page = _page;
    _opening = true;
    try {
      await widget.openItem(context, row.media);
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
        _refresh();
      }
    }
  }

  Widget _art(LibraryMediaItem row, ShelfLayout layout) {
    final item = row.media;
    final (icon, _) = savedMediaKind(context.l10n, item.kind);
    final bytes = row.artwork;
    return BookArtwork(
      identity: (item.id, bytes),
      seed: item.id,
      width: null,
      load: bytes == null ? null : () async => bytes,
      missingLabel: layout == ShelfLayout.cover
          ? BookCaption(title: item.title, author: '', overlay: true)
          : Center(
              child: Icon(icon, color: Theme.of(context).colorScheme.onSurface),
            ),
    );
  }

  Widget _tile(LibraryMediaItem row, ShelfLayout layout, double? ratio) {
    final item = row.media;
    final style = widget.style;
    final s = context.l10n;
    final (_, kind) = savedMediaKind(s, item.kind);
    final source = savedMediaSourceName(context, item);
    final noSource = source == null;
    final mark = style.progress && item.hasPosition && row.progress == null;
    final colors = Theme.of(context).colorScheme;
    final details = [
      if (source == null) s.savedMediaUnavailable,
      if (style.progress && row.positionTitle != null)
        row.positionTitle!
      else if (style.progress && item.hasPosition && row.progress == null)
        s.savedMediaPosition,
      if (style.metadata) kind,
      if (style.source && source != null) source,
    ];
    return BookTile(
      key: ValueKey(item.id),
      title: item.title,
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
      onTap: source == null ? null : () => unawaited(_open(row)),
    );
  }

  Widget? _resume(LibraryMediaItem? row) {
    if (row == null ||
        !widget.showResume ||
        !widget.style.resume ||
        widget.search != null ||
        _cursors.length > 1) {
      return null;
    }
    final source = savedMediaSourceName(context, row.media);
    if (source == null) return null;
    final style = widget.style;
    return LibraryResume(
      art: _art(row, ShelfLayout.list),
      ratio: _ratio(row) ?? Space.coverRatio,
      title: row.media.title,
      label: context.l10n.resume,
      details: [
        if (style.progress && row.positionTitle != null) row.positionTitle!,
        if (style.source) source,
      ].join(' · '),
      progress: style.progress ? row.progress : null,
      nextTitle: style.metadata ? row.nextTitle : null,
      nextLabel: switch (savedMediaLayout(row.media.kind)) {
        LibraryMode.series => context.l10n.libraryModesNextEpisode,
        LibraryMode.manga => context.l10n.nextChapter,
        _ => null,
      },
      onOpen: () => unawaited(_open(row)),
    );
  }

  double? _ratio(LibraryMediaItem row) => widget.style.ratioFor(
    _rail ? savedMediaLayout(row.media.kind) : widget.mode,
  );

  Widget? _pager(LibraryMediaPage page) {
    if (!page.hasMore && _cursors.length == 1) return null;
    final s = context.l10n;
    final request = _page;
    void turn(int? before) {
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
              : () => turn(page.items.last.media.id),
        ),
      ],
    );
  }

  Widget _horizontal(LibraryMediaPage page) {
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

  Widget _results(LibraryMediaPage page) {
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
    return FutureBuilder<LibraryMediaPage>(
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
