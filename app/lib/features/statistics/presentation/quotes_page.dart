import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/navigation.dart' show HomeToolbar;
import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../platform/text_share.dart';
import '../../community/art_generation.dart' show saveGeneratedArtwork;
import '../../community/presentation/discord_share.dart';
import '../../security/security_controller.dart' show SecurityScope;
import '../domain/quotes.dart';
import 'draft_guard.dart';

part 'quote_story.dart';

Future<void> showQuotesPage(
  BuildContext context, {
  required QuoteRepository repository,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(builder: (_) => QuotesPage(repository: repository)),
);

Future<bool> showQuoteEditor(
  BuildContext context, {
  required QuoteRepository repository,
  SavedQuote? initial,
  String? prefillText,
  String? prefillBookTitle,
  String? prefillAuthor,
  String? prefillChapter,
}) async =>
    await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        fullscreenDialog: true,
        builder: (_) => QuoteEditorSheet(
          repository: repository,
          initial: initial,
          prefillText: prefillText,
          prefillBookTitle: prefillBookTitle,
          prefillAuthor: prefillAuthor,
          prefillChapter: prefillChapter,
        ),
      ),
    ) ??
    false;

/// Local quote gallery with styled literary quote cards and live quote editor,
/// matching IReader's Quotes & Quote Editor workflow.
class QuotesPage extends StatefulWidget {
  const QuotesPage({super.key, required this.repository});
  final QuoteRepository repository;

  @override
  State<QuotesPage> createState() => _QuotesPageState();
}

class _QuotesPageState extends State<QuotesPage> {
  late Future<List<SavedQuote>> _quotes = widget.repository.load();
  late Future<int?> _total = _count();
  final _awayFromTop = ValueNotifier(false);
  double _unfilteredOffset = 0;
  bool _compact = false;
  final _search = TextEditingController();
  Timer? _debounce;
  final _scroll = ScrollController(keepScrollOffset: false);
  bool _showSearch = false;
  String _query = '';
  List<SavedQuote>? _readyRows;
  List<SavedQuote>? _layoutRows;
  double? _layoutScale;
  Widget? _layout;

  Future<int?> _count() async {
    try {
      return await widget.repository.count();
    } catch (_) {
      // The collection remains usable even when its separate count fails.
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.hasClients && _scroll.position.hasViewportDimension) {
        _awayFromTop.value =
            _scroll.offset > _scroll.position.viewportDimension;
      }
    });
  }

  @override
  void didUpdateWidget(QuotesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.repository, widget.repository)) return;
    _debounce?.cancel();
    _search.clear();
    _query = '';
    _showSearch = false;
    _readyRows = null;
    _layoutRows = null;
    _layout = null;
    _unfilteredOffset = 0;
    _awayFromTop.value = false;
    _total = _count();
    _quotes = widget.repository.load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    _scroll.dispose();
    _awayFromTop.dispose();
    super.dispose();
  }

  void _refresh({bool top = false}) {
    _debounce?.cancel();
    if (!mounted) return;
    final query = _search.text;
    if (_query.isEmpty && query.isNotEmpty && _scroll.hasClients) {
      _unfilteredOffset = _scroll.offset;
    }
    final restoring = query.isEmpty && _query.isNotEmpty && !top;
    if (top || query != _query) {
      if (_scroll.hasClients) _scroll.jumpTo(0);
      _awayFromTop.value = false;
    }
    if (query != _query) {
      _layoutRows = null;
      _layout = null;
    }
    final request = widget.repository.load(query: query);
    if (restoring && _unfilteredOffset > 0) {
      unawaited(
        request.then<void>((_) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted ||
                !identical(request, _quotes) ||
                !_scroll.hasClients) {
              return;
            }
            _scroll.jumpTo(
              _unfilteredOffset
                  .clamp(0.0, _scroll.position.maxScrollExtent)
                  .toDouble(),
            );
          });
        }, onError: (Object _) {}),
      );
    }
    setState(() {
      if (query == _query || query.isEmpty) _total = _count();
      _readyRows = null;
      _query = query;
      _quotes = request;
    });
  }

  Future<void> _pullRefresh() async {
    _refresh();
    try {
      await _quotes;
    } catch (_) {
      // The gallery's FutureBuilder presents the retry action.
    }
  }

  void _openSearch() {
    if (!_showSearch) setState(() => _showSearch = true);
  }

  void _clearSearch() {
    _debounce?.cancel();
    _search.clear();
    if (_query.isNotEmpty) _refresh();
  }

  void _closeSearch() {
    _clearSearch();
    setState(() => _showSearch = false);
  }

  void _searchChanged(String value, {bool Function()? current}) {
    _debounce?.cancel();
    if (value == _query) return;
    if (value.isEmpty) {
      _refresh();
    } else {
      _debounce = Timer(const Duration(milliseconds: 200), () {
        if (!mounted || _search.text != value) return;
        if (current != null && !current()) {
          _search.text = _query;
          return;
        }
        _refresh();
      });
    }
  }

  // A same-query refresh can keep the outgoing cards mounted.
  bool _sameRow(List<SavedQuote> rows, int index, SavedQuote quote) =>
      mounted &&
      identical(rows, _readyRows) &&
      index < rows.length &&
      identical(rows[index], quote);

  VoidCallback? _relatedSearch(
    List<SavedQuote> rows,
    int index,
    SavedQuote quote,
  ) {
    final title = quote.bookTitle.trim();
    final author = quote.author.trim();
    final chapter = quote.chapterTitle.trim();
    if (title.isEmpty && author.isEmpty && chapter.isEmpty) return null;
    final request = _quotes;
    final repository = widget.repository;
    final page = ModalRoute.of(context);
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final reading = ReadingScope.maybeOf(context);
    var revoked = false;
    bool accessible(BuildContext owner) {
      if (!identical(security, SecurityScope.maybeOf(owner)) ||
          !identical(reading, ReadingScope.maybeOf(owner)) ||
          security?.coverSession != session ||
          security?.sealed == true ||
          reading?.incognito == true) {
        revoked = true;
      }
      return !revoked;
    }

    bool sameRows() =>
        mounted &&
        page?.isActive == true &&
        identical(repository, widget.repository) &&
        identical(request, _quotes) &&
        _sameRow(rows, index, quote);
    bool current() =>
        sameRows() && page?.isCurrent == true && accessible(context);
    bool ready() =>
        current() && _debounce?.isActive != true && _search.text == _query;
    if (!ready()) return null;
    return () async {
      if (!ready()) return;
      final text = await sheet<String>(
        context,
        Builder(
          builder: (picker) {
            if (!sameRows() || !accessible(picker)) {
              return const CloseButton();
            }
            final s = picker.l10n;
            Widget choice(IconData icon, String label, String value) =>
                ActionTile(
                  icon: icon,
                  title: label,
                  subtitle: value,
                  onTap: () {
                    if (ModalRoute.isCurrentOf(picker) != true) return;
                    Navigator.pop(
                      picker,
                      sameRows() && accessible(picker) ? value : null,
                    );
                  },
                );
            return ListView(
              shrinkWrap: true,
              padding: Space.sheet,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    s.bookFlowQuoteSearchText,
                    style: Theme.of(picker).textTheme.titleMedium,
                  ),
                ),
                if (title.isNotEmpty)
                  choice(Icons.menu_book_outlined, s.bookTitle, title),
                if (chapter.isNotEmpty)
                  choice(Icons.bookmark_border_rounded, s.chapter, chapter),
                if (author.isNotEmpty)
                  choice(Icons.person_outline_rounded, s.author, author),
              ],
            );
          },
        ),
      );
      if (text == null || !ready()) return;
      _openSearch();
      _search.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      _searchChanged(text, current: current);
    };
  }

  Future<void> _edit([SavedQuote? quote]) async {
    if (!mounted ||
        ModalRoute.isCurrentOf(context) != true ||
        SecurityScope.maybeOf(context)?.sealed == true) {
      return;
    }
    final repository = widget.repository;
    final saved = await showQuoteEditor(
      context,
      repository: repository,
      initial: quote,
    );
    if (!mounted || !saved || !identical(repository, widget.repository)) return;
    // Keep an active search and its reading position, even if a new quote
    // does not match it. Clearing search returns to the full gallery.
    if (_search.text != _query && _search.text.isNotEmpty) _total = _count();
    _refresh(top: quote == null && _search.text.isEmpty);
  }

  Future<void> _delete(SavedQuote quote, bool Function() current) async {
    final repository = widget.repository;
    final labels = context.l10n;
    final accepted = await confirmReaderAction(
      context,
      labels.quoteDelete,
      [labels.statsRemove, quote.bookTitle, quote.text].join('\n\n'),
      action: labels.quoteDelete,
    );
    if (!mounted || !accepted || !current()) {
      return;
    }
    var removed = true;
    try {
      await repository.delete(quote);
    } catch (_) {
      removed = false;
    }
    if (!mounted || !identical(repository, widget.repository)) return;
    if (current()) {
      final s = context.l10n;
      notify(context, removed ? s.quoteRemoved : s.quoteDeleteFailed);
    }
    if (SecurityScope.maybeOf(context)?.sealed == true) return;
    _refresh();
  }

  Widget _card(List<SavedQuote> rows, int index, {bool compact = false}) {
    final quote = rows[index];
    bool current() => _sameRow(rows, index, quote) && _search.text == _query;
    return _SavedQuoteCard(
      key: ValueKey((widget.repository, quote.id, quote.updatedAtMs)),
      repository: widget.repository,
      quote: quote,
      compact: compact,
      current: current,
      relatedSearch: () => _relatedSearch(rows, index, quote),
      onEdit: () {
        if (current()) unawaited(_edit(quote));
      },
      onDelete: (reviewed) => _delete(quote, reviewed),
    );
  }

  Widget _gallery(List<SavedQuote> list) {
    if (_compact) {
      return SliverList.builder(
        itemCount: list.length,
        itemBuilder: (_, index) => _card(list, index, compact: true),
      );
    }
    // The delegate may run on every scroll. Retain the column plan until
    // either the viewport or the result set changes. No offscreen text is
    // laid out, no card is rendered for export and no book lookup is needed.
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    if (identical(_layoutRows, list) && _layoutScale == scale) return _layout!;
    _layoutRows = list;
    _layoutScale = scale;
    double? width;
    late Widget columns;
    const gap = Space.md;
    return _layout = SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: Space.lg - gap / 2),
      sliver: SliverLayoutBuilder(
        builder: (_, constraints) {
          final available = constraints.crossAxisExtent;
          if (width == available) return columns;
          width = available;
          // Use the reference 160 dp cards, with a compact pair on small
          // phones at normal type size. Larger text gets the available width.
          final minimum = available < 2 * (160 + gap) ? 138.0 : 160.0;
          final count = (available / (minimum * scale + gap)).floor().clamp(
            1,
            6,
          );
          final cards = List.generate(count, (_) => <int>[]);
          final heights = List.filled(count, 0);
          final line = ((available / count - gap - 2 * Space.md) / (7 * scale))
              .floor()
              .clamp(1, 1000);
          for (var index = 0; index < list.length; index++) {
            var next = 0;
            for (var i = 1; i < count; i++) {
              if (heights[i] < heights[next]) next = i;
            }
            final quote = list[index];
            cards[next].add(index);
            // Estimate only the lane. Each lazy sliver measures its actual
            // children so multi-line text is never clipped by a guessed box.
            heights[next] +=
                6 +
                ((quote.text.length + line - 1) ~/ line).clamp(1, 6) +
                (quote.author.isEmpty ? 0 : 1) +
                (quote.chapterTitle.isEmpty ? 0 : 1);
          }
          return columns = SliverCrossAxisGroup(
            slivers: [
              for (final lane in cards)
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: gap / 2),
                  sliver: SliverList.builder(
                    itemCount: lane.length,
                    addSemanticIndexes: false,
                    itemBuilder: (_, position) {
                      final index = lane[position];
                      return IndexedSemantics(
                        index: index,
                        child: _card(list, index),
                      );
                    },
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return PopScope<void>(
      canPop: !_showSearch,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _showSearch) _closeSearch();
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyF, control: true):
              _openSearch,
          const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
              _openSearch,
          if (_showSearch)
            const SingleActivator(LogicalKeyboardKey.escape): _closeSearch,
        },
        child: Focus(
          autofocus: true,
          skipTraversal: true,
          child: Scaffold(
            floatingActionButton: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ValueListenableBuilder<bool>(
                  valueListenable: _awayFromTop,
                  builder: (context, visible, _) => !visible
                      ? const SizedBox.shrink()
                      : Padding(
                          padding: const EdgeInsetsDirectional.only(
                            end: Space.sm,
                          ),
                          child: IconButton.filledTonal(
                            tooltip: s.activityBackToTop,
                            onPressed: () {
                              if (_scroll.hasClients) _scroll.jumpTo(0);
                            },
                            icon: const Icon(Icons.vertical_align_top_rounded),
                          ),
                        ),
                ),
                FloatingActionButton(
                  tooltip: s.quoteNew,
                  onPressed: () => _edit(),
                  child: const Icon(Icons.add_rounded),
                ),
              ],
            ),
            body: SafeArea(
              child: Column(
                children: [
                  HomeToolbar(
                    s.statsMyQuotes,
                    leading: Navigator.canPop(context)
                        ? const BackButton()
                        : null,
                    controller: _search,
                    hint: s.quoteSearch,
                    onSearch: _searchChanged,
                    onClear: _clearSearch,
                    onClose: _showSearch ? _closeSearch : null,
                    actions: [
                      IconButton(
                        tooltip: s.quoteSearch,
                        icon: const Icon(Icons.search_rounded),
                        onPressed: _openSearch,
                      ),
                    ],
                  ),
                  Expanded(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: Space.maxWidth,
                        ),
                        child: FutureBuilder<List<SavedQuote>>(
                          // Keep the gallery mounted on a same-query refresh.
                          // Never carry another search or library's rows over.
                          key: ValueKey((widget.repository, _query)),
                          future: _quotes,
                          builder: _results,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _results(
    BuildContext context,
    AsyncSnapshot<List<SavedQuote>> snapshot,
  ) {
    final strings = context.l10n;
    final waiting = snapshot.connectionState != ConnectionState.done;
    _readyRows = waiting ? null : snapshot.data;
    if (!waiting && snapshot.hasError) {
      return EmptyPanel(
        title: strings.quoteLoadFailed,
        message: strings.quoteRetryHint,
        action: TextButton(onPressed: _refresh, child: Text(strings.retry)),
      );
    }
    final list = snapshot.data;
    if (list == null) {
      return const Align(alignment: Alignment.topCenter, child: LoadingBar());
    }
    if (list.isEmpty) {
      final filtered = _query.isNotEmpty;
      return EmptyPanel(
        title: filtered ? strings.quoteNoMatch : strings.quoteEmpty,
        message: filtered ? strings.quoteSearchHint : strings.quoteEmptyHint,
        action: filtered
            ? TextButton(
                onPressed: _clearSearch,
                child: Text(strings.clearSearch),
              )
            : FilledButton.icon(
                onPressed: () => _edit(),
                icon: const Icon(Icons.format_quote_rounded),
                label: Text(strings.quoteCreate),
              ),
      );
    }
    final theme = Theme.of(context);
    return RefreshIndicator(
      onRefresh: _pullRefresh,
      child: CustomScrollView(
        controller: _scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        physics: const AlwaysScrollableScrollPhysics(),
        semanticChildCount: list.length,
        slivers: [
          if (waiting) const SliverToBoxAdapter(child: LoadingBar()),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: Space.lg,
                vertical: Space.md,
              ),
              child: Wrap(
                spacing: Space.sm,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FutureBuilder<int?>(
                    future: _total,
                    builder: (context, count) {
                      final total =
                          count.connectionState == ConnectionState.done
                          ? count.data
                          : null;
                      return Semantics(
                        liveRegion: _showSearch,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (_query.isNotEmpty || total != list.length)
                              Text(strings.quoteResultsShown(list.length)),
                            if (total != null)
                              Text(
                                strings.quoteCount(total),
                                style: theme.textTheme.labelLarge,
                              )
                            else if (count.connectionState ==
                                ConnectionState.done)
                              TextButton.icon(
                                onPressed: () =>
                                    setState(() => _total = _count()),
                                icon: const Icon(Icons.refresh),
                                label: Text(strings.quoteCountFailed),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                  IconButton(
                    tooltip: _compact
                        ? strings.quoteCardGallery
                        : strings.quoteCompactList,
                    onPressed: () => setState(() => _compact = !_compact),
                    icon: Icon(
                      _compact
                          ? Icons.grid_view_rounded
                          : Icons.view_list_rounded,
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverIgnorePointer(ignoring: waiting, sliver: _gallery(list)),
          const SliverToBoxAdapter(child: SizedBox(height: 96)),
        ],
      ),
    );
  }
}

Future<void> _copyQuote(BuildContext context, String text, String success) =>
    copyText(
      context,
      text,
      success: success,
      onFailure: () => notify(context, context.l10n.quoteCopyFailed),
    );

/// Render only on explicit request. The final clipboard operation remains
/// inside the user's action on the export sheet, including on the web.
Future<void> _exportCard(
  BuildContext context,
  QuoteRepository repository,
  SavedQuote quote, {
  bool copyOnly = false,
  required bool Function() current,
}) async {
  final (background, foreground, accent) = quote.style.palette;
  final route = ModalRoute.of(context);
  final security = SecurityScope.maybeOf(context);
  final reading = ReadingScope.maybeOf(context);
  final session = security?.coverSession;
  bool canOpen() =>
      context.mounted &&
      route?.isCurrent == true &&
      current() &&
      identical(security, SecurityScope.maybeOf(context)) &&
      identical(reading, ReadingScope.maybeOf(context)) &&
      reading?.incognito != true &&
      security?.coverSession == session &&
      security?.sealed != true;
  if (!canOpen()) return;
  try {
    final values = await repository.exports(
      quote,
      background: background.toARGB32(),
      foreground: foreground.toARGB32(),
      accent: accent.toARGB32(),
    );
    if (!context.mounted || !canOpen()) return;
    if (copyOnly) {
      await copyText(
        context,
        values.plain,
        success: context.l10n.quoteCopied,
        onFailure: () {
          if (!canOpen()) return;
          unawaited(
            showQuoteExportSheet(
              context,
              quote: quote,
              exports: values,
              current: current,
            ),
          );
        },
      );
    } else {
      await showQuoteExportSheet(
        context,
        quote: quote,
        exports: values,
        current: current,
      );
    }
  } catch (_) {
    if (context.mounted && canOpen()) {
      notify(context, context.l10n.quoteExportFailed);
    }
  }
}

class _SavedQuoteCard extends StatefulWidget {
  const _SavedQuoteCard({
    super.key,
    this.compact = false,
    required this.repository,
    required this.quote,
    required this.current,
    required this.relatedSearch,
    required this.onEdit,
    required this.onDelete,
  });

  final QuoteRepository repository;
  final SavedQuote quote;
  final bool compact;
  final bool Function() current;
  final VoidCallback? Function() relatedSearch;
  final VoidCallback onEdit;
  final Future<void> Function(bool Function()) onDelete;

  @override
  State<_SavedQuoteCard> createState() => _SavedQuoteCardState();
}

class _SavedQuoteCardState extends State<_SavedQuoteCard> {
  bool _busy = false;

  Future<void> _delete(bool Function() current) async {
    if (_busy || !current()) return;
    setState(() => _busy = true);
    try {
      await widget.onDelete(current);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _export({bool copyOnly = false}) async {
    if (_busy || !widget.current()) return;
    final quote = widget.quote;
    final repository = widget.repository;
    final current = widget.current;
    setState(() => _busy = true);
    try {
      await _exportCard(
        context,
        repository,
        quote,
        copyOnly: copyOnly,
        current: () =>
            mounted &&
            current() &&
            identical(repository, widget.repository) &&
            identical(quote, widget.quote),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final quote = widget.quote;
    final actions = <Widget>[
      // Keep the action locked until dismissal, without animating a card
      // behind the non-opaque export sheet.
      if (_busy && ModalRoute.isCurrentOf(context) != false)
        const SizedBox.square(
          dimension: Space.target,
          child: Center(
            child: SizedBox.square(dimension: 20, child: LoadingSpinner()),
          ),
        )
      else
        PopupMenuButton<VoidCallback>(
          enabled: !_busy,
          onSelected: (action) => action(),
          key: ValueKey(('quote-menu', quote.id)),
          tooltip: strings.moreOptions,
          iconColor: widget.compact ? null : _galleryInk(quote.id),
          itemBuilder: (_) {
            final security = SecurityScope.maybeOf(context);
            final session = security?.coverSession;
            final reading = ReadingScope.maybeOf(context);
            final private = reading?.incognito == true;
            final sameRow = widget.current;
            final page = ModalRoute.of(context);
            bool current() =>
                mounted &&
                page?.isCurrent == true &&
                sameRow() &&
                identical(quote, widget.quote) &&
                identical(security, SecurityScope.maybeOf(context)) &&
                security?.coverSession == session &&
                security?.sealed != true &&
                identical(reading, ReadingScope.maybeOf(context)) &&
                (reading?.incognito == true) == private;
            VoidCallback guarded(VoidCallback action) => () {
              if (!_busy && current()) action();
            };
            return [
              PopupMenuItem(
                value: guarded(widget.onEdit),
                child: Text(strings.quoteEdit),
              ),
              PopupMenuItem(
                enabled: !private,
                value: guarded(() => _export(copyOnly: true)),
                child: Text(strings.quoteCopy),
              ),
              PopupMenuItem(
                enabled: !private,
                value: guarded(() => _export()),
                child: Text(strings.quoteExport),
              ),
              if (widget.relatedSearch() case final search?)
                PopupMenuItem(
                  value: search,
                  child: Text(strings.bookFlowSearchSavedQuotes),
                ),
              PopupMenuItem(
                value: () => _delete(current),
                child: Text(strings.quoteDelete),
              ),
            ];
          },
        ),
    ];
    if (widget.compact) {
      return ListTile(
        title: Text(quote.text, maxLines: 3, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          [
            quote.bookTitle,
            quote.author,
            quote.chapterTitle,
          ].where((value) => value.isNotEmpty).join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        onTap: _busy ? null : widget.onEdit,
        trailing: actions.single,
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.md),
      child: QuoteCard(
        galleryId: quote.id,
        text: quote.text,
        bookTitle: quote.bookTitle,
        author: quote.author,
        chapterTitle: quote.chapterTitle,
        style: quote.style,
        onEdit: _busy ? null : widget.onEdit,
        actions: actions,
      ),
    );
  }
}

extension _QuoteAppearance on QuoteStyle {
  bool get story => switch (this) {
    QuoteStyle.paper ||
    QuoteStyle.midnight ||
    QuoteStyle.sepia ||
    QuoteStyle.ocean ||
    QuoteStyle.forest => false,
    _ => true,
  };

  String label(AppStrings strings) => switch (this) {
    QuoteStyle.gradientSunset => strings.quoteSunset,
    QuoteStyle.gradientOcean => strings.quoteOcean,
    QuoteStyle.gradientForest => strings.quoteForest,
    QuoteStyle.gradientLavender => strings.quoteLavender,
    QuoteStyle.gradientMidnight => strings.quoteMidnight,
    QuoteStyle.minimalLight => strings.quoteMinimalLight,
    QuoteStyle.minimalDark => strings.quoteMinimalDark,
    QuoteStyle.paperTexture => strings.quotePaper,
    QuoteStyle.bookCover => strings.quoteBookCover,
    QuoteStyle.auroraBorealis => strings.quoteAurora,
    QuoteStyle.cyberpunk => strings.quoteCyberpunk,
    QuoteStyle.roseGold => strings.quoteRoseGold,
    QuoteStyle.cosmicPurple => strings.quoteCosmicPurple,
    QuoteStyle.paper => strings.quotePaper,
    QuoteStyle.midnight => strings.quoteMidnight,
    QuoteStyle.sepia => strings.quoteSepia,
    QuoteStyle.ocean => strings.quoteOcean,
    QuoteStyle.forest => strings.quoteForest,
  };

  (Color bg, Color fg, Color accent) get palette => switch (this) {
    QuoteStyle.gradientSunset => (
      const Color(0xFFFF6B6B),
      Colors.white,
      const Color(0xFFFFE66D),
    ),
    QuoteStyle.gradientOcean => (
      const Color(0xFF4ECDC4),
      Colors.white,
      const Color(0xFF556270),
    ),
    QuoteStyle.gradientForest => (
      const Color(0xFF134E5E),
      Colors.white,
      const Color(0xFF71B280),
    ),
    QuoteStyle.gradientLavender => (
      const Color(0xFFDA22FF),
      Colors.white,
      const Color(0xFF9733EE),
    ),
    QuoteStyle.gradientMidnight => (
      const Color(0xFF232526),
      Colors.white,
      const Color(0xFF414345),
    ),
    QuoteStyle.minimalLight => (
      const Color(0xFFF5F5F5),
      Colors.black,
      const Color(0xFFFFFFFF),
    ),
    QuoteStyle.minimalDark => (
      const Color(0xFF1A1A1A),
      Colors.white,
      const Color(0xFF2D2D2D),
    ),
    QuoteStyle.paperTexture => (
      const Color(0xFFFFF8DC),
      Colors.black,
      const Color(0xFFFAF0E6),
    ),
    QuoteStyle.bookCover => (
      const Color(0xFF8B4513),
      Colors.white,
      const Color(0xFFD2691E),
    ),
    QuoteStyle.auroraBorealis => (
      const Color(0xFF00C9FF),
      Colors.black,
      const Color(0xFF92FE9D),
    ),
    QuoteStyle.cyberpunk => (
      const Color(0xFFFF007F),
      Colors.white,
      const Color(0xFF00F0FF),
    ),
    QuoteStyle.roseGold => (
      const Color(0xFFF4C4F3),
      Colors.black,
      const Color(0xFFFC67FA),
    ),
    QuoteStyle.cosmicPurple => (
      const Color(0xFF4A00E0),
      Colors.white,
      const Color(0xFF8E2DE2),
    ),
    QuoteStyle.paper => (
      const Color(0xFFFDFBFF),
      const Color(0xFF1B1B1E),
      const Color(0xFF0057CE),
    ),
    QuoteStyle.midnight => (
      const Color(0xFF141824),
      const Color(0xFFF0F3FA),
      const Color(0xFFAEC6FF),
    ),
    QuoteStyle.sepia => (
      const Color(0xFFF5ECD7),
      const Color(0xFF3E2F1C),
      const Color(0xFF8C5A2B),
    ),
    QuoteStyle.ocean => (
      const Color(0xFF0D2538),
      const Color(0xFFE6F4FA),
      const Color(0xFF64B5F6),
    ),
    QuoteStyle.forest => (
      const Color(0xFF14281D),
      const Color(0xFFE9F5EC),
      const Color(0xFF81C784),
    ),
  };
}

class QuoteCard extends StatelessWidget {
  const QuoteCard({
    super.key,
    required this.text,
    required this.bookTitle,
    required this.style,
    this.author = '',
    this.chapterTitle = '',
    this.actions = const [],
    this.onEdit,
    this.galleryId,
  });

  final String text;
  final String bookTitle;
  final String author;
  final String chapterTitle;
  final QuoteStyle style;
  final List<Widget> actions;
  final VoidCallback? onEdit;
  final String? galleryId;

  @override
  Widget build(BuildContext context) {
    final (bg, fg, accent) = style.palette;
    if (galleryId != null || style.story) return _StoryCard(card: this);
    final type = Theme.of(context).textTheme;
    final attribution = [
      if (bookTitle.trim().isNotEmpty) bookTitle.trim(),
      if (author.trim().isNotEmpty) author.trim(),
      if (chapterTitle.trim().isNotEmpty) chapterTitle.trim(),
    ].join(' · ');

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [bg, Color.alphaBlend(accent.withValues(alpha: .13), bg)],
          ),
          border: Border.all(color: fg.withValues(alpha: 0.12)),
          borderRadius: BorderRadius.circular(20),
        ),
        padding: const EdgeInsets.all(Space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Icon(Icons.format_quote_rounded, color: accent, size: 28),
                if (actions.isNotEmpty)
                  IconTheme(
                    data: IconThemeData(color: fg.withValues(alpha: 0.78)),
                    child: Wrap(children: actions),
                  ),
              ],
            ),
            const SizedBox(height: Space.sm),
            InkWell(
              onTap: onEdit,
              child: Text(
                text.trim().isEmpty ? context.l10n.quotePreview : text,
                maxLines: onEdit == null ? null : 8,
                overflow: onEdit == null ? null : TextOverflow.ellipsis,
                style: type.titleMedium?.copyWith(
                  fontFamily: 'Lora',
                  color: fg,
                  fontStyle: FontStyle.italic,
                  height: 1.55,
                ),
              ),
            ),
            if (attribution.isNotEmpty) ...[
              const SizedBox(height: Space.md),
              Text(
                context.l10n.quoteAttribution(attribution),
                maxLines: onEdit == null ? null : 3,
                overflow: onEdit == null ? null : TextOverflow.ellipsis,
                style: type.labelLarge?.copyWith(color: accent),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class QuoteEditorSheet extends StatefulWidget {
  const QuoteEditorSheet({
    super.key,
    required this.repository,
    this.initial,
    this.prefillText,
    this.prefillBookTitle,
    this.prefillAuthor,
    this.prefillChapter,
  });

  final QuoteRepository repository;
  final SavedQuote? initial;
  final String? prefillText;
  final String? prefillBookTitle;
  final String? prefillAuthor;
  final String? prefillChapter;

  @override
  State<QuoteEditorSheet> createState() => _QuoteEditorSheetState();
}

class _QuoteEditorSheetState extends State<QuoteEditorSheet> {
  static const _maxTextLength = 1000;
  static const _maxMetaLength = 200;
  late final _text = TextEditingController(
    text: widget.initial?.text ?? widget.prefillText ?? '',
  );
  late final _book = TextEditingController(
    text: widget.initial?.bookTitle ?? widget.prefillBookTitle ?? '',
  );
  late final _author = TextEditingController(
    text: widget.initial?.author ?? widget.prefillAuthor ?? '',
  );
  late final _chapter = TextEditingController(
    text: widget.initial?.chapterTitle ?? widget.prefillChapter ?? '',
  );
  late QuoteStyle _style;
  late final QuoteStyle _initialStyle;
  late final PageController _pages;
  final _previewKey = GlobalKey();
  Future<void> _preference = Future.value();
  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    final preferred = ReadingScope.maybeOf(context)?.preferredQuoteStyle;
    _style =
        widget.initial?.style ??
        QuoteStyle.values.asNameMap()[preferred] ??
        QuoteStyle.gradientSunset;
    _initialStyle = _style;
    _pages = PageController(initialPage: _storyStyles.indexOf(_style));
  }

  bool _failed = false;
  bool _retryExport = false;
  bool _saving = false;
  bool _saved = false;

  bool get _dirty =>
      _text.text != (widget.initial?.text ?? widget.prefillText ?? '') ||
      _book.text !=
          (widget.initial?.bookTitle ?? widget.prefillBookTitle ?? '') ||
      _author.text != (widget.initial?.author ?? widget.prefillAuthor ?? '') ||
      _chapter.text !=
          (widget.initial?.chapterTitle ?? widget.prefillChapter ?? '') ||
      (_style != _initialStyle && _text.text.trim().isNotEmpty);

  int _limit(TextEditingController field) =>
      field == _text ? _maxTextLength : _maxMetaLength;

  @override
  void dispose() {
    _text.dispose();
    _book.dispose();
    _author.dispose();
    _chapter.dispose();
    _pages.dispose();
    super.dispose();
  }

  void _moveTo(int page) {
    if (!mounted ||
        _saving ||
        !_pages.hasClients ||
        page < 0 ||
        page >= _storyStyles.length ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final distance = (page - _storyStyles.indexOf(_style)).abs();
    if (distance != 1 || !activeMotion(context)) {
      _pages.jumpToPage(page);
    } else {
      unawaited(
        _pages.animateToPage(
          page,
          duration: kThemeAnimationDuration,
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  void _selected(int page) {
    final style = _storyStyles[page];
    if (!mounted || _saving || style == _style) return;
    setState(() => _style = style);
    final settings = ReadingScope.maybeOf(context);
    if (settings == null) return;
    // Remember the chosen style independently of saving or sharing a quote.
    // Coalesce intermediate choices and never let a slow earlier write win.
    _preference = _preference.then((_) async {
      if (!mounted ||
          _style != style ||
          !identical(settings, ReadingScope.maybeOf(context))) {
        return;
      }
      try {
        await settings.savePreferredQuoteStyle(style.name);
      } catch (_) {
        if (mounted &&
            _style == style &&
            ModalRoute.isCurrentOf(context) == true) {
          notify(context, context.l10n.readerOptionFailed);
        }
      }
    });
  }

  SavedQuote _submission(AppStrings s) {
    final previous = widget.initial;
    final book = _book.text.trim();
    return SavedQuote(
      id: previous?.id ?? '',
      text: _text.text.trim(),
      bookTitle: book.isEmpty ? s.general : book,
      author: _author.text.trim(),
      chapterTitle: _chapter.text,
      style: _style,
      createdAtMs: previous?.createdAtMs ?? 0,
      updatedAtMs: previous?.updatedAtMs ?? 0,
    );
  }

  bool Function() _currentDraft() {
    final repository = widget.repository;
    final initial = widget.initial;
    final style = _style;
    final text = _text.text;
    final book = _book.text;
    final author = _author.text;
    final chapter = _chapter.text;
    return () =>
        mounted &&
        identical(repository, widget.repository) &&
        identical(initial, widget.initial) &&
        style == _style &&
        text == _text.text &&
        book == _book.text &&
        author == _author.text &&
        chapter == _chapter.text;
  }

  Future<void> _save({bool export = false}) async {
    if (!mounted ||
        _saving ||
        _saved ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final reading = ReadingScope.maybeOf(context);
    if (security?.sealed == true || (export && reading?.incognito == true)) {
      return;
    }
    // Stop a settling swipe at the style captured by this save. During the
    // write page changes are ignored, including if the save later fails.
    if (_pages.hasClients && _pages.position.isScrollingNotifier.value) {
      _pages.jumpToPage(_storyStyles.indexOf(_style));
    }
    setState(() {
      _saving = true;
      _retryExport = export;
      _failed = false;
    });
    try {
      final current = _currentDraft();
      final saved = await widget.repository.save(_submission(context.l10n));
      if (mounted &&
          export &&
          current() &&
          identical(security, SecurityScope.maybeOf(context)) &&
          security?.coverSession == session &&
          identical(reading, ReadingScope.maybeOf(context)) &&
          ModalRoute.isCurrentOf(context) == true) {
        await _exportCard(context, widget.repository, saved, current: current);
      }
      if (mounted) setState(() => _saved = true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _failed = true;
          _saving = false;
        });
      }
    }
  }

  Future<void> _editField(
    TextEditingController field,
    String label,
    String key,
  ) async {
    if (!mounted || _saving || ModalRoute.isCurrentOf(context) != true) return;
    final initial = field.text;
    final limit = _limit(field);
    final multiline = field == _text;
    var value = initial;
    final result = await showDialog<String>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, update) {
          final s = context.l10n;
          // Rust stores UTF-16 limits. Keep the entire paste available for
          // editing, including when a single glyph spans several units.
          final tooLong = value.length > limit;
          void done(String text) {
            if (text.length <= limit &&
                ModalRoute.isCurrentOf(dialog) == true) {
              Navigator.pop(dialog, text);
            }
          }

          return StatisticsDraftGuard<String>(
            dirty: value != initial,
            child: AlertDialog(
              title: Text(label),
              insetPadding: const EdgeInsets.all(Space.md),
              scrollable: true,
              content: TextFormField(
                key: ValueKey(key),
                initialValue: initial,
                autofocus: true,
                minLines: multiline ? 3 : 1,
                maxLines: multiline ? 10 : 1,
                textInputAction: multiline
                    ? TextInputAction.newline
                    : TextInputAction.done,
                decoration: InputDecoration(
                  labelText: label,
                  counterText: s.statsProgress(value.length, limit),
                  errorText: tooLong ? s.statsQuoteTooLong(limit) : null,
                  errorMaxLines: 5,
                ),
                onChanged: (next) => update(() => value = next),
                onFieldSubmitted: multiline ? null : done,
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.maybePop(dialog),
                  child: Text(s.cancel),
                ),
                FilledButton(
                  onPressed: tooLong ? null : () => done(value),
                  child: Text(s.done),
                ),
              ],
            ),
          );
        },
      ),
    );
    if (!mounted || result == null || _saving || field.text != initial) return;
    setState(() {
      field.text = result;
      _failed = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final draft = SavedQuote(
      text: _text.text,
      bookTitle: _book.text,
      author: _author.text,
      chapterTitle: _chapter.text,
      style: _style,
    );
    final tooLong = [
      (_text, s.quoteText, 'quote-text'),
      (_book, s.bookTitle, 'quote-book'),
      (_author, s.quoteAuthor, 'quote-author'),
      (_chapter, s.quoteChapter, 'quote-chapter'),
    ].where((item) => item.$1.text.length > _limit(item.$1)).firstOrNull;
    final ready = !_saving && tooLong == null && draft.text.trim().isNotEmpty;
    final exportable =
        ready && ReadingScope.maybeOf(context)?.incognito != true;
    return _QuoteStoryEditor(
      pages: _pages,
      previewKey: _previewKey,
      onSelected: _selected,
      draft: draft,
      busy: _saving,
      failed: _failed,
      onRetry: (_retryExport ? exportable : ready)
          ? () => _save(export: _retryExport)
          : null,
      saved: _saved,
      dirty: _dirty,
      warning: tooLong == null
          ? null
          : Card(
              child: ListTile(
                title: Text(tooLong.$2),
                subtitle: Text(s.statsQuoteTooLong(_limit(tooLong.$1))),
                trailing: const Icon(Icons.edit_outlined),
                onTap: () => _editField(tooLong.$1, tooLong.$2, tooLong.$3),
              ),
            ),
      onMove: _moveTo,
      onEditQuote: () => _editField(_text, s.quoteText, 'quote-text'),
      onEditBook: () => _editField(_book, s.bookTitle, 'quote-book'),
      onEditAuthor: () => _editField(_author, s.quoteAuthor, 'quote-author'),
      onEditChapter: () =>
          _editField(_chapter, s.quoteChapter, 'quote-chapter'),
      onSave: ready ? () => _save() : null,
      onSaveExport: exportable ? () => _save(export: true) : null,
      onShare: exportable
          ? () => showQuoteExportSheet(
              context,
              quote: _submission(s),
              current: _currentDraft(),
            )
          : null,
    );
  }
}

Future<Uint8List?> _captureQuoteCard(
  GlobalKey card,
  bool Function() current,
) async {
  await WidgetsBinding.instance.endOfFrame;
  if (!current()) return null;
  final boundary = card.currentContext?.findRenderObject();
  if (boundary is! RenderRepaintBoundary || boundary.size.isEmpty) return null;
  // Capture the displayed card with its attribution, never the sheet.
  final image = await boundary.toImage(
    pixelRatio: 899.99 / boundary.size.longestSide,
  );
  try {
    if (!current()) return null;
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null || bytes.lengthInBytes == 0) return null;
    return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
  } finally {
    image.dispose();
  }
}

/// Exports are tied to the displayed quote revision and its card palette.
Future<void> showQuoteExportSheet(
  BuildContext context, {
  required SavedQuote quote,
  QuoteExports? exports,
  bool Function()? current,
}) {
  final card = GlobalKey();
  final page = ModalRoute.of(context);
  final security = SecurityScope.maybeOf(context);
  final reading = ReadingScope.maybeOf(context);
  if (page?.isCurrent != true ||
      security?.sealed == true ||
      reading?.incognito == true ||
      current?.call() == false) {
    return Future<void>.value();
  }
  var session = security?.coverSession;
  var busy = false;
  var generation = 0;
  var privacyRevision = 0;
  Object? layout;
  Uint8List? prepared;

  void invalidate() {
    generation++;
    prepared = null;
  }

  void observe() {
    // A native picker may background the app without actually locking it.
    if (security?.session.locked == true || reading?.incognito == true) {
      privacyRevision++;
    }
    if (security?.coverSession != session ||
        security?.sealed == true ||
        reading?.incognito == true) {
      session = security?.coverSession;
      invalidate();
    }
  }

  security?.addListener(observe);
  reading?.addListener(observe);
  return sheet<void>(
    context,
    StatefulBuilder(
      builder: (sheetContext, update) {
        final strings = sheetContext.l10n;
        final route = ModalRoute.of(sheetContext);
        final nextLayout = (
          MediaQuery.sizeOf(sheetContext).width,
          MediaQuery.textScalerOf(sheetContext),
          Localizations.localeOf(sheetContext),
          Directionality.of(sheetContext),
        );
        final unlocked =
            identical(security, SecurityScope.maybeOf(sheetContext)) &&
            identical(reading, ReadingScope.maybeOf(sheetContext)) &&
            security?.sealed != true &&
            reading?.incognito != true;
        if (!unlocked || route?.isCurrent != true || layout != nextLayout) {
          invalidate();
          layout = nextLayout;
        }
        bool active() =>
            context.mounted &&
            sheetContext.mounted &&
            page?.isActive == true &&
            route?.isCurrent == true &&
            (current?.call() ?? true) &&
            security?.sealed != true &&
            reading?.incognito != true &&
            identical(security, SecurityScope.maybeOf(sheetContext)) &&
            identical(reading, ReadingScope.maybeOf(sheetContext));

        Future<void> imageAction({required bool local}) async {
          if (busy || route?.isCurrent != true) return;
          if (!active()) {
            invalidate();
            notify(sheetContext, strings.quoteExportFailed);
            return;
          }
          final attempt = generation;
          final privacy = privacyRevision;
          bool valid() => attempt == generation && active();
          final ready = local ? prepared : null;
          update(() {
            busy = true;
            prepared = null;
          });
          var saving = false;
          try {
            // The browser must enter the file saver directly from the second
            // tap, with no frame wait or PNG encoding between tap and handoff.
            final bytes = ready ?? await _captureQuoteCard(card, valid);
            if (!sheetContext.mounted || !valid()) return;
            if (bytes == null) {
              notify(sheetContext, strings.quoteExportFailed);
            } else if (!local) {
              await shareToDiscord(
                sheetContext,
                kind: 'quote',
                image: bytes,
                title: quote.bookTitle,
                text: quote.text,
                author: quote.author,
              );
            } else if (kIsWeb && ready == null) {
              prepared = bytes;
            } else {
              saving = true;
              final saved = await saveGeneratedArtwork(bytes);
              if (!saved ||
                  !sheetContext.mounted ||
                  privacy != privacyRevision ||
                  !active()) {
                return;
              }
              Navigator.pop(sheetContext);
              if (context.mounted) {
                notify(
                  context,
                  kIsWeb
                      ? strings.libraryCareQuoteDownloadStarted
                      : strings.artSaved,
                );
              }
            }
          } catch (_) {
            if (sheetContext.mounted &&
                (saving ? privacy == privacyRevision && active() : valid())) {
              notify(
                sheetContext,
                saving ? strings.artSaveFailed : strings.quoteExportFailed,
              );
            }
          } finally {
            if (sheetContext.mounted) update(() => busy = false);
          }
        }

        final plain =
            exports?.plain ??
            strings.statsDraftQuote(
              quote.text,
              [
                quote.bookTitle,
                quote.author,
                quote.chapterTitle,
              ].where((part) => part.trim().isNotEmpty).join(' · '),
            );
        void copy(String text, String success) {
          if (busy || !active()) return;
          // Keep the browser gesture and show feedback on the gallery.
          Navigator.pop(sheetContext);
          unawaited(_copyQuote(context, text, success));
        }

        Future<void> share() async {
          if (busy || !active()) return;
          final privacy = privacyRevision;
          update(() => busy = true);
          try {
            final result = await shareText(plain);
            if (!sheetContext.mounted ||
                privacy != privacyRevision ||
                !active()) {
              return;
            }
            if (result == TextShareResult.unavailable) {
              notify(sheetContext, strings.statsShareUnavailable);
            } else if (result == TextShareResult.handedOff) {
              Navigator.pop(sheetContext);
            }
          } finally {
            if (sheetContext.mounted) update(() => busy = false);
          }
        }

        return SingleChildScrollView(
          padding: Space.sheet,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.ios_share_rounded),
                  const SizedBox(width: Space.sm),
                  Expanded(
                    child: Text(
                      strings.quoteExport,
                      style: Theme.of(sheetContext).textTheme.titleLarge,
                    ),
                  ),
                  const CloseButton(),
                ],
              ),
              const SizedBox(height: Space.md),
              RepaintBoundary(
                key: card,
                child: QuoteCard(
                  text: quote.text,
                  bookTitle: quote.bookTitle,
                  author: quote.author,
                  chapterTitle: quote.chapterTitle,
                  style: quote.style,
                ),
              ),
              const SizedBox(height: Space.md),
              if (busy && route?.isCurrent == true) const LoadingBar(),
              SettingsGroup(
                children: [
                  Semantics(
                    liveRegion: true,
                    child: ActionTile(
                      icon: Icons.save_alt_outlined,
                      title: prepared == null
                          ? strings.libraryCareQuoteSaveImage
                          : strings.artDetailSave,
                      subtitle: prepared == null
                          ? strings.libraryCareQuotePngHint
                          : strings.libraryCareQuotePngReady,
                      onTap: busy || !unlocked
                          ? null
                          : () => imageAction(local: true),
                    ),
                  ),
                  ActionTile(
                    icon: Icons.send_outlined,
                    title: strings.statsShareDiscord,
                    subtitle: strings.statsDiscordCardHint,
                    onTap: busy || !unlocked
                        ? null
                        : () => imageAction(local: false),
                  ),
                  if (canShareText)
                    ActionTile(
                      icon: Icons.share_outlined,
                      title: strings.share,
                      subtitle: strings.quotePlainHint,
                      onTap: busy || !unlocked ? null : share,
                    ),
                  ActionTile(
                    icon: Icons.copy_rounded,
                    title: strings.quoteCopyPlain,
                    subtitle: strings.quotePlainHint,
                    onTap: busy || !unlocked
                        ? null
                        : () => copy(plain, strings.quoteCopied),
                  ),
                  if (exports != null)
                    ActionTile(
                      icon: Icons.code_rounded,
                      title: strings.quoteCopyMarkdown,
                      subtitle: strings.quoteMarkdownHint,
                      onTap: busy || !unlocked
                          ? null
                          : () => copy(
                              exports.markdown,
                              strings.quoteMarkdownCopied,
                            ),
                    ),
                  if (exports != null)
                    ActionTile(
                      icon: Icons.image_outlined,
                      title: strings.quoteCopySvg,
                      subtitle: strings.quoteSvgHint(
                        quote.style.label(strings),
                      ),
                      onTap: busy || !unlocked
                          ? null
                          : () => copy(exports.svg, strings.quoteSvgCopied),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    ),
  ).whenComplete(() {
    invalidate();
    reading?.removeListener(observe);
    security?.removeListener(observe);
  });
}
