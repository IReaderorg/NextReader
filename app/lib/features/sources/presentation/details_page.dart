import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart' show ActionTile, notify;
import '../../../design/motion.dart' show LoadingSpinner;
import '../../community/presentation/stories_gallery_page.dart';
import '../../translation/translation.dart'
    show catalogSession, CatalogTranslationStatus;

import 'package:omnira/design/theme.dart';
import 'package:omnira/design/chapter_body.dart';

import '../../../l10n/app_strings.dart';
import '../../downloads/domain/linked_library.dart';
import '../../downloads/domain/source_library.dart';
import '../../downloads/download_services.dart';
import '../../library/presentation/book_header.dart';
import '../../video/presentation/source_video_action.dart';
import '../../reader/presentation/source_illustrated_action.dart';
import '../../security/security_controller.dart';
import '../../library/presentation/similar_titles.dart';
import '../../library/presentation/open_library_book.dart';
import '../domain/source.dart';
import '../domain/use_cases.dart';
import 'browse_page.dart';
import 'catalog_cover.dart';
import 'saved_media.dart';
import 'shared.dart';
import 'source_attachments.dart';
import 'source_comparison_page.dart';
import 'source_discovery.dart';
import 'source_recovery.dart';
import 'source_report_sheet.dart';

class DetailsPage extends StatefulWidget {
  const DetailsPage({
    super.key,
    required this.match,
    required this.onSave,
    this.onMembership,
    this.fromSearch = false,
    this.chapterUrl,
    this.initialVisit,
  });
  final BookMatch match;
  final bool fromSearch;
  final Uri? chapterUrl;
  final CatalogVisit? initialVisit;
  final SaveSelection onSave;
  final ValueChanged<bool>? onMembership;
  @override
  State<DetailsPage> createState() => _DetailsPageState();
}

typedef _PreviewResult = ({CatalogLink? link, RemoteChapter? download});

typedef _Snapshot = ({
  CatalogVisit visit,
  CatalogLink? link,
  BookDetails? details,
  int? selectedChapter,
  Object? failure,
});

class _DetailsPageState extends State<DetailsPage> {
  Future<CatalogVisit>? _catalog;
  Future<_Snapshot>? _snapshot;
  Future<CatalogVisit>? _translatedVisit;
  String? _translatedSummary;

  @override
  void initState() {
    super.initState();
    if (widget.initialVisit case final visit?) _catalog = Future.value(visit);
    catalogSession.addListener(_permissionChanged);
  }

  @override
  void dispose() {
    catalogSession.removeListener(_permissionChanged);
    super.dispose();
  }

  void _permissionChanged() {
    if (mounted) {
      setState(() {
        _translatedVisit = null;
        _translatedSummary = null;
      });
    }
  }

  Future<void> _translate(
    Future<CatalogVisit> request,
    BookDetails detail,
  ) async {
    final session = catalogSession.value;
    if (session == null ||
        widget.match.source.adult ||
        identical(request, _translatedVisit)) {
      return;
    }
    final registry = DownloadScope.of(context).registry;
    final source = widget.match.source;
    bool current() {
      if (!mounted ||
          !identical(request, _catalog) ||
          !identical(session, catalogSession.value)) {
        return false;
      }
      final installed = registry.find(source.id);
      return installed != null &&
          installed.enabled &&
          identical(installed.source, source);
    }

    if (!current()) return;
    _translatedVisit = request;
    _translatedSummary = null;
    try {
      await session.loadTitles([detail.book.title], current);
      if (!current()) return;
      if (session.titles) setState(() {});
      final text = await session.loadDescription(detail.summary, current);
      if (current() && text != null) setState(() => _translatedSummary = text);
    } catch (_) {
      if (mounted &&
          identical(request, _catalog) &&
          ModalRoute.of(context)?.isCurrent == true) {
        notify(context, context.l10n.catalogTextFailed);
      }
    }
  }

  final _selected = <Uri>{};
  bool _selecting = false;
  bool _busy = false;

  Future<CatalogVisit> _fetch() =>
      DownloadScope.of(context).visitCatalog(widget.match);

  Future<_Snapshot> _load() async {
    final request = _catalog ??= _fetch();
    final selected = widget.chapterUrl;
    final selection = catalogSelection(
      context,
      widget.match.source,
      owns: () => identical(request, _catalog) && selected == widget.chapterUrl,
    );
    void requireCurrent() {
      if (!selection.current()) {
        throw const SourceFailure(SourceIssue.cancelled);
      }
    }

    final visit = await request;
    requireCurrent();
    BookDetails? details;
    Object? failure;
    try {
      details = await visit.loadDetails(selection: selection);
    } catch (error) {
      // A catalog failure must not block opening a previously saved book.
      failure = error;
    }
    requireCurrent();
    final link = await visit.lookup();
    requireCurrent();
    widget.onMembership?.call(link != null);
    if (details != null) unawaited(_translate(request, details));
    final chapter = selected == null
        ? null
        : details?.chapters.indexed
              .where((entry) => entry.$2.url == selected)
              .singleOrNull
              ?.$1;
    return (
      visit: visit,
      details: details,
      selectedChapter: chapter,
      failure: failure,
      link: link,
    );
  }

  @override
  void didUpdateWidget(DetailsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.match == oldWidget.match) {
      if (widget.chapterUrl != oldWidget.chapterUrl) {
        _catalog = null;
        _snapshot = null;
      }
      return;
    }
    _selected.clear();
    _translatedSummary = null;
    _translatedVisit = null;
    _selecting = _busy = false;
    _catalog = null;
    _snapshot = null;
  }

  void _toggle(Uri uri) => setState(() {
    if (!_selected.remove(uri)) _selected.add(uri);
  });

  Future<void> _browse(WidgetBuilder builder) => _afterBrowse(
    Navigator.of(context).push<void>(MaterialPageRoute(builder: builder)),
  );

  // A nested search or comparison may have saved this book. Only recheck the
  // local identity on return, keeping the reviewed remote chapter list.
  Future<void> _afterBrowse(Future<void> navigation) async {
    final snapshot = _snapshot;
    await navigation;
    if (mounted && identical(snapshot, _snapshot)) {
      setState(() => _snapshot = null);
    }
  }

  Future<void> _act(
    _Snapshot view, {
    int? chapter,
    bool resume = false,
    List<RemoteChapter>? save,
  }) async {
    if (_busy) return;
    final snapshot = _snapshot;
    final visit = view.visit;
    final active = catalogSelection(context, visit.source).current;
    if (!active()) return;
    setState(() => _busy = true);
    try {
      var current = await visit.confirm(
        view.link,
        chapterUrl: chapter == null
            ? null
            : view.details!.chapters[chapter].url,
      );
      if (!mounted || !identical(snapshot, _snapshot) || !active()) return;
      if (chapter != null && current?.ordinal == null) {
        final details = view.details!;
        final link = current;
        final selected = await Navigator.of(context).push<_PreviewResult>(
          MaterialPageRoute(
            builder: (_) => _LiveChapter(
              visit: visit,
              link: link,
              book: details.book,
              start: chapter,
              chapters: details.chapters,
            ),
          ),
        );
        if (!mounted ||
            !identical(snapshot, _snapshot) ||
            !active() ||
            selected == null) {
          return;
        }
        current = selected.link;
        if (selected.download case final requested?) save = [requested];
      }
      if (save == null) {
        if (current == null) return;
        final settings = ReadingScope.maybeOf(context);
        if (settings == null) {
          throw const SourceFailure(SourceIssue.catalogLibrary);
        }
        await openLibraryBook(
          context,
          book: current.book,
          library: DownloadScope.of(context).library,
          settings: settings,
          chapter: resume
              ? (current.book.finished ? 0 : current.book.chapter)
              : current.ordinal,
          stillCurrent: () => active() && identical(snapshot, _snapshot),
        );
        return;
      }
      if (current == null &&
          !widget.fromSearch &&
          ReadingScope.maybeOf(context)?.onlyUpdateOnFinding == true) {
        notify(context, context.l10n.readerOnlyUpdateHint);
        return;
      }
      await widget.onSave(
        visit.source,
        view.details!,
        save,
        existing: current == null
            ? null
            : (bookId: current.book.id, revision: current.revision),
      );
      if (!mounted || !identical(snapshot, _snapshot)) return;
      _selected.clear();
      _selecting = false;
      notify(
        context,
        save.isEmpty ? context.l10n.addedToLibrary : context.l10n.catalogSaved,
      );
    } catch (error) {
      if (mounted && identical(snapshot, _snapshot)) {
        notify(context, sourceMessage(context.l10n, error));
      }
    } finally {
      if (mounted && identical(snapshot, _snapshot)) {
        setState(() {
          _busy = false;
          _snapshot = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => sourceAccess(
    DownloadScope.of(context).registry,
    widget.match.source.adult,
    _content,
  );

  Future<void> _searchTitle(String title) => _afterBrowse(
    showSourceSearch(
      context,
      registry: DownloadScope.of(context).registry,
      onSave: widget.onSave,
      initialQuery: title,
    ),
  );

  Widget _saveMedia(_Snapshot view) => SavedMediaAction(
    match: widget.match,
    visit: view.visit,
    fromSearch: widget.fromSearch,
    busy: _busy,
    onSearch: () => _searchTitle(widget.match.book.title),
    onMembership: widget.onMembership,
  );

  Widget _content(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.match.source.name)),
    body: SourceBody(
      child: FutureBuilder<_Snapshot>(
        // Subscribe in the same frame as the first lookup. A disabled source
        // can reject before the next frame after a tap or a nested route.
        future: _snapshot ??= _load(),
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: LoadingSpinner.page());
          }
          final view = snapshot.data;
          final error = snapshot.error ?? view?.failure;
          if (error != null) {
            return ListView(
              padding: Space.sheet,
              children: [
                Text(
                  widget.match.book.title,
                  style: Theme.of(context).textTheme.titleLarge,
                  textDirection: context.labelDirection(
                    widget.match.book.title,
                  ),
                ),
                SourceVideoAction.forSource(match: widget.match),
                SourceIllustratedAction.forSource(match: widget.match),
                SourceAttachmentAction.forSource(match: widget.match),
                if (view != null && view.link == null) _saveMedia(view),
                SourceDiscoveryEntry(
                  source: widget.match.source,
                  book: widget.match.book,
                  open: _browse,
                  onSave: widget.onSave,
                ),
                SourceRecovery(
                  issue: SourceFailure.reason(error),
                  source: widget.match.source,
                  registry: DownloadScope.of(context).registry,
                  retry: _busy
                      ? null
                      : () => setState(() {
                          if (SourceFailure.reason(error) !=
                              SourceIssue.catalogLibrary) {
                            _catalog = null;
                            _selected.clear();
                            _selecting = false;
                          }
                          _snapshot = null;
                        }),
                ),
                if (view != null && view.link != null)
                  Center(
                    child: FilledButton.icon(
                      icon: const Icon(Icons.library_books_rounded),
                      label: Text(context.l10n.catalogOpenLibrary),
                      onPressed: _busy ? null : () => _act(view),
                    ),
                  ),
              ],
            );
          }
          return _body(snapshot.requireData);
        },
      ),
    ),
  );

  Widget _body(_Snapshot view) {
    final detail = view.details!;
    final link = view.link;
    final s = context.l10n;
    final preferences = ReadingScope.maybeOf(context);
    final requireSearch =
        link == null &&
        !widget.fromSearch &&
        preferences?.onlyUpdateOnFinding == true;
    final book = detail.book;
    final theme = Theme.of(context);
    final chapters = detail.chapters;
    final batch = _selecting
        ? chapters.where((c) => _selected.contains(c.url)).toList()
        : chapters;
    return Column(
      children: [
        Expanded(
          child: ListView.builder(
            key: PageStorageKey(view.visit),
            padding: Space.sheet,
            itemCount: chapters.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!widget.match.source.adult)
                      const CatalogTranslationStatus(),
                    BookHeader(
                      title: widget.match.source.adult
                          ? book.title
                          : catalogSession.value?.title(book.title) ??
                                book.title,
                      onSearch: _busy || _selecting
                          ? null
                          : () => _searchTitle(book.title),
                      author: book.author,
                      source: widget.match.source.name,
                      publicationStatus: detail.publicationStatus,
                      savedPublicationStatus: link?.book.publicationStatus,
                      chapters: link?.book.count ?? chapters.length,
                      chapterLabel: link == null ? null : s.inLibrary,
                      read: link?.read ?? 0,
                      cover: (width) => SizedBox(
                        width: width,
                        height: width * 1.5,
                        child: CatalogCover(
                          source: widget.match.source,
                          book: book.url,
                        ),
                      ),
                    ),
                    if (!_selecting)
                      SourceVideoAction.forSource(match: widget.match),
                    if (!_selecting)
                      SourceIllustratedAction.forSource(
                        match: (source: view.visit.source, book: book),
                        onOpenChapter: chapters.isEmpty
                            ? null
                            : () => unawaited(
                                _act(
                                  view,
                                  chapter: link == null ? 0 : null,
                                  resume: link != null,
                                ),
                              ),
                      ),
                    if (!_selecting)
                      SourceAttachmentAction.forSource(match: widget.match),
                    if (!_selecting && widget.chapterUrl != null)
                      if (view.selectedChapter case final selected?)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.menu_book_rounded),
                          title: Text(s.sourceDiscoverSelected),
                          subtitle: Text(chapters[selected].title),
                          onTap: _busy
                              ? null
                              : () => _act(view, chapter: selected),
                        )
                      else
                        Text(s.sourceDiscoverMapping),
                    if (!_selecting)
                      SourceDiscoveryEntry(
                        source: widget.match.source,
                        book: book,
                        open: _browse,
                        onSave: widget.onSave,
                      ),
                    Row(
                      children: [
                        Expanded(
                          child: chapters.isEmpty && link == null
                              ? _saveMedia(view)
                              : FilledButton.tonalIcon(
                                  icon: Icon(
                                    requireSearch
                                        ? Icons.search_rounded
                                        : link == null
                                        ? Icons.favorite_border_rounded
                                        : Icons.library_books_rounded,
                                  ),
                                  label: Text(
                                    requireSearch
                                        ? s.readerSearchToAdd
                                        : link == null
                                        ? s.addToLibrary
                                        : s.catalogOpenLibrary,
                                  ),
                                  onPressed: _busy
                                      ? null
                                      : requireSearch
                                      ? () => _searchTitle(book.title)
                                      : () => _act(
                                          view,
                                          save: link == null ? const [] : null,
                                        ),
                                ),
                        ),
                        const SizedBox(width: Space.sm),
                        IconButton.filledTonal(
                          tooltip: context.l10n.comparisonTitle,
                          icon: const Icon(Icons.compare_arrows_rounded),
                          onPressed: _busy
                              ? null
                              : () => _browse(
                                  (_) => SourceComparisonPage(
                                    bookTitle: book.title,
                                    currentChapters: chapters.length,
                                    adult: widget.match.source.adult,
                                    currentSourceId: widget.match.source.id,
                                    onSave: widget.onSave,
                                  ),
                                ),
                        ),
                        const SizedBox(width: Space.xs),
                        IconButton.filledTonal(
                          tooltip: context.l10n.sourceReportTitle,
                          icon: const Icon(Icons.public_rounded),
                          onPressed: () {
                            final registry = DownloadScope.of(context).registry;
                            final installed = registry.find(
                              widget.match.source.id,
                            );
                            if (installed != null) {
                              showSourceReportSheet(
                                context,
                                installed,
                                registry: registry,
                              );
                            } else {
                              notify(context, context.l10n.sourceReportFailed);
                            }
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: Space.sm),
                    BookSynopsis(text: _translatedSummary ?? detail.summary),
                    if (detail.genres case final genres?)
                      BookTagChips(title: s.genres, tags: genres),
                    if (preferences?.showCharacterArtInDetails == true)
                      ActionTile(
                        icon: Icons.palette_outlined,
                        title: s.characterArtGallery,
                        onTap: _busy || _selecting
                            ? null
                            : () => showCharacterArtGalleryPage(context),
                      ),
                    if (preferences case final settings?)
                      SimilarTitles(
                        service: DownloadScope.of(context),
                        settings: settings,
                        bookId: link?.book.id,
                        title: book.title,
                        sourceId: widget.match.source.id,
                        originalUrl: book.url.toString(),
                        onSave: widget.onSave,
                        genres: detail.genres,
                        explore: true,
                        enabled: !_busy && !_selecting,
                        onReturn: () => setState(() => _snapshot = null),
                      ),
                    if (widget.match.source.canSearch)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton.icon(
                          onPressed: _busy
                              ? null
                              : () => _browse(
                                  (_) => BrowsePage(
                                    sources: [widget.match.source],
                                    onSave: widget.onSave,
                                  ),
                                ),
                          icon: const Icon(
                            Icons.auto_awesome_outlined,
                            size: 18,
                          ),
                          label: Text(s.catalogRelated),
                        ),
                      ),
                    if (chapters.isNotEmpty)
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            link == null
                                ? s.bookCount(chapters.length)
                                : s.catalogSourceChapters(chapters.length),
                            style: theme.textTheme.titleMedium,
                          ),
                          TextButton(
                            onPressed: _busy
                                ? null
                                : () => setState(() {
                                    _selecting = !_selecting;
                                    _selected.clear();
                                  }),
                            child: Text(
                              _selecting
                                  ? s.catalogCancelSelection
                                  : s.selectChapters,
                            ),
                          ),
                        ],
                      ),
                    if (chapters.isNotEmpty) const Divider(),
                  ],
                );
              }
              final chapter = chapters[index - 1];
              if (_selecting) {
                return CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(chapter.title),
                  value: _selected.contains(chapter.url),
                  onChanged: _busy ? null : (_) => _toggle(chapter.url),
                );
              }
              return ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(chapter.title),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: _busy ? null : () => _act(view, chapter: index - 1),
              );
            },
          ),
        ),
        if (chapters.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.page,
              Space.xs,
              Space.page,
              Space.md,
            ),
            child: _busy
                ? const LinearProgressIndicator()
                : SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      icon: const Icon(Icons.download_outlined),
                      onPressed: batch.isEmpty
                          ? null
                          : () => _act(view, save: batch),
                      label: Text(
                        _selecting
                            ? s.catalogDownload(batch.length)
                            : s.downloadAll,
                      ),
                    ),
                  ),
          ),
      ],
    );
  }
}

// A catalog confirmation can finish after Back, a profile lock or a switch
// of library. The catalog visit itself revalidates the exact installation.
CatalogSelection catalogSelection(
  BuildContext context,
  Source source, {
  bool Function()? owns,
}) {
  final route = ModalRoute.of(context);
  final downloads = DownloadScope.of(context);
  final gate = SecurityScope.maybeOf(context);
  final session = gate?.coverSession;
  final settings = ReadingScope.maybeOf(context);
  final private = settings?.incognito;
  bool active() =>
      context.mounted &&
      route?.isActive == true &&
      owns?.call() != false &&
      identical(downloads, DownloadScope.of(context)) &&
      identical(gate, SecurityScope.maybeOf(context)) &&
      gate?.sealed != true &&
      gate?.coverSession == session &&
      identical(settings, ReadingScope.maybeOf(context)) &&
      settings?.incognito == private &&
      downloads.registry.allows(source.adult);
  return (
    current: () => route?.isCurrent == true && active(),
    whilePresented: active,
  );
}

class _LiveChapter extends StatefulWidget {
  const _LiveChapter({
    required this.visit,
    required this.link,
    required this.book,
    required this.start,
    required this.chapters,
  });
  final CatalogVisit visit;
  final CatalogLink? link;
  final RemoteBook book;
  final List<RemoteChapter> chapters;
  final int start;
  @override
  State<_LiveChapter> createState() => _LiveChapterState();
}

class _LiveChapterState extends State<_LiveChapter> {
  late int _index = widget.start;
  final _visit = IllustratedVisit();
  Future<String>? _text;
  Widget? _viewer;
  int _turn = 0;
  bool _textOnly = false;
  bool _checking = false;

  Widget? _illustrated(BuildContext context) {
    final turn = _turn;
    final index = _index;
    final active = catalogSelection(context, widget.visit.source).current;
    void select(int target, {bool download = false, bool textOnly = false}) {
      if (!mounted || turn != _turn || !active()) return;
      unawaited(_jump(target, download: download, textOnly: textOnly));
    }

    return previewIllustratedChapter(
      visit: _visit,
      registry: DownloadScope.of(context).registry,
      source: widget.visit.source,
      book: widget.book,
      chapters: widget.chapters,
      index: index,
      onSelected: select,
      onDownload: () => select(index, download: true),
      onText: () => select(index, textOnly: true),
    );
  }

  Future<void> _jump(
    int index, {
    bool download = false,
    bool textOnly = false,
  }) async {
    if (!mounted || _checking || index < 0 || index >= widget.chapters.length) {
      return;
    }
    final active = catalogSelection(context, widget.visit.source).current;
    if (!active()) return;
    setState(() => _checking = true);
    try {
      final current = await widget.visit.confirm(
        widget.link,
        chapterUrl: widget.chapters[index].url,
      );
      if (!mounted || !active()) return;
      if (download || current?.ordinal != null) {
        Navigator.of(context).pop<_PreviewResult>((
          link: current,
          download: download ? widget.chapters[index] : null,
        ));
        return;
      }
      setState(() {
        _index = index;
        _turn++;
        _viewer = null;
        _text = null;
        _textOnly = textOnly;
      });
    } catch (error) {
      if (mounted && active()) {
        notify(context, sourceMessage(context.l10n, error));
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) => sourceAccess(
    DownloadScope.of(context).registry,
    widget.visit.source.adult,
    _content,
  );

  Future<String> _preview(BuildContext context) {
    final turn = _turn;
    final chapter = widget.chapters[_index];
    return widget.visit.preview(
      chapter,
      selection: catalogSelection(
        context,
        widget.visit.source,
        owns: () =>
            mounted && turn == _turn && chapter == widget.chapters[_index],
      ),
    );
  }

  Widget _content(BuildContext context) {
    final pagesFirst = widget.visit.source.illustratedOnly && !_textOnly;
    return FutureBuilder<String>(
      key: ValueKey(_turn),
      // A declared comic goes directly to selected-page review. Only an
      // explicit text fallback can start a prose request for that chapter.
      future: pagesFirst ? null : (_text ??= _preview(context)),
      builder: (context, snapshot) {
        final ready = snapshot.connectionState == ConnectionState.done;
        final illustrated =
            pagesFirst ||
            ready &&
                SourceFailure.reason(snapshot.error) ==
                    SourceIssue.illustratedChapter;
        if (illustrated && !_textOnly) {
          // Keep the same reader and its consent owner while a turn is being
          // confirmed. A successful jump gives the entire subtree a new key.
          final viewer = _viewer ??= _illustrated(context);
          if (viewer != null) return viewer;
        }
        return Scaffold(
          appBar: AppBar(title: Text(widget.chapters[_index].title)),
          body: SafeArea(
            child: !ready && !illustrated
                ? const Center(child: LoadingSpinner.page())
                : _body(context, snapshot, illustrated),
          ),
        );
      },
    );
  }

  Widget _body(
    BuildContext context,
    AsyncSnapshot<String> snapshot,
    bool illustrated,
  ) => ListView(
    key: ValueKey(_index),
    padding: const EdgeInsets.fromLTRB(
      Space.page,
      Space.md,
      Space.page,
      Space.target,
    ),
    children: [
      if (illustrated) ...[
        SourceMessage(
          SourceIssue.illustratedChapter.label(context.l10n),
          icon: Icons.image_outlined,
        ),
        Center(
          child: FilledButton.icon(
            onPressed: _checking ? null : () => _jump(_index, download: true),
            icon: const Icon(Icons.download_outlined),
            label: Text(context.l10n.catalogDownload(1)),
          ),
        ),
      ] else if (snapshot.hasError)
        SourceRecovery(
          issue: SourceFailure.reason(snapshot.error),
          source: widget.visit.source,
          registry: DownloadScope.of(context).registry,
          retry: _checking ? null : () => _jump(_index, textOnly: _textOnly),
        )
      else
        ChapterBody(text: snapshot.requireData),
      const SizedBox(height: Space.xl),
      Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          IconButton(
            onPressed: _checking || _index == 0
                ? null
                : () => _jump(_index - 1),
            tooltip: context.l10n.previousChapter,
            icon: const Icon(Icons.chevron_left_rounded),
          ),
          Text(
            context.l10n.chapterRatio(_index + 1, widget.chapters.length),
            semanticsLabel: context.l10n.chapterPosition(
              _index + 1,
              widget.chapters.length,
            ),
          ),
          IconButton(
            onPressed: _checking || _index == widget.chapters.length - 1
                ? null
                : () => _jump(_index + 1),
            tooltip: context.l10n.nextChapter,
            icon: const Icon(Icons.chevron_right_rounded),
          ),
        ],
      ),
    ],
  );
}
