import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../platform/text_share.dart';
import '../../community/presentation/discord_share.dart';
import '../domain/quotes.dart';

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
  final _search = TextEditingController();
  Timer? _debounce;
  final _scroll = ScrollController();
  final _focus = FocusNode();
  bool _showSearch = false;

  @override
  void didUpdateWidget(QuotesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repository != widget.repository) _refresh();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _refresh() {
    _debounce?.cancel();
    if (!mounted) return;
    final request = widget.repository.load(query: _search.text);
    setState(() {
      _quotes = request;
    });
  }

  Future<void> _edit([SavedQuote? quote]) async {
    final saved = await showQuoteEditor(
      context,
      repository: widget.repository,
      initial: quote,
    );
    if (saved) _refresh();
  }

  Future<void> _delete(SavedQuote quote) async {
    final repository = widget.repository;
    final labels = context.l10n;
    final accepted = await confirmReaderAction(
      context,
      labels.quoteDelete,
      labels.statsRemove,
      action: labels.quoteDelete,
    );
    if (!mounted || !accepted || repository != widget.repository) return;
    try {
      await widget.repository.delete(quote);
      if (mounted) notify(context, context.l10n.quoteRemoved);
    } catch (_) {
      if (mounted) notify(context, context.l10n.quoteDeleteFailed);
    }
    _refresh();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(context.l10n.statsMyQuotes),
      actions: [
        IconButton(
          tooltip: context.l10n.quoteSearch,
          icon: const Icon(Icons.search_rounded),
          onPressed: () {
            if (_scroll.hasClients) _scroll.jumpTo(0);
            setState(() => _showSearch = true);
            _focus.requestFocus();
          },
        ),
      ],
    ),
    floatingActionButton: FloatingActionButton(
      shape: const CircleBorder(),
      backgroundColor: Theme.of(context).colorScheme.primary,
      foregroundColor: Theme.of(context).colorScheme.onPrimary,
      tooltip: context.l10n.quoteNew,
      onPressed: () => _edit(),
      child: const Icon(Icons.add_rounded),
    ),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: FutureBuilder<List<SavedQuote>>(
            future: _quotes,
            builder: (context, snapshot) {
              final strings = context.l10n;
              final list = snapshot.data ?? const <SavedQuote>[];
              final searching = _search.text.isNotEmpty;
              if (snapshot.hasError) {
                return EmptyPanel(
                  title: strings.quoteLoadFailed,
                  message: strings.quoteRetryHint,
                  action: TextButton(
                    onPressed: _refresh,
                    child: Text(strings.retry),
                  ),
                );
              }
              if (snapshot.connectionState == ConnectionState.done &&
                  !_showSearch &&
                  !searching &&
                  list.isEmpty) {
                return EmptyPanel(
                  title: strings.quoteEmpty,
                  message: strings.quoteEmptyHint,
                  action: FilledButton.icon(
                    onPressed: () => _edit(),
                    icon: const Icon(Icons.format_quote_rounded),
                    label: Text(strings.quoteCreate),
                  ),
                );
              }
              return CustomScrollView(
                controller: _scroll,
                slivers: [
                  if (_showSearch)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(
                          Space.page,
                          Space.page,
                          Space.page,
                          Space.md,
                        ),
                        child: TextField(
                          controller: _search,
                          focusNode: _focus,
                          autofocus: true,
                          decoration: InputDecoration(
                            prefixIcon: const Icon(Icons.search_rounded),
                            labelText: strings.quoteSearch,
                            suffixIcon: IconButton(
                              tooltip: strings.closeSearch,
                              icon: const Icon(Icons.close),
                              onPressed: () {
                                _search.clear();
                                _showSearch = false;
                                _refresh();
                              },
                            ),
                          ),
                          onChanged: (_) {
                            _debounce?.cancel();
                            _debounce = Timer(
                              const Duration(milliseconds: 200),
                              _refresh,
                            );
                          },
                          onSubmitted: (_) => _refresh(),
                        ),
                      ),
                    ),
                  if (snapshot.connectionState == ConnectionState.done)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: Space.page,
                          vertical: Space.md,
                        ),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Material(
                            color: Theme.of(context).colorScheme.primary,
                            borderRadius: Space.pill,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.xs),
                              child: Text(strings.quoteCount(list.length), style: TextStyle(
                                color: Theme.of(context).colorScheme.onPrimary,
                              )),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (snapshot.connectionState != ConnectionState.done)
                    const SliverToBoxAdapter(child: LinearProgressIndicator())
                  else if (list.isEmpty)
                    SliverToBoxAdapter(
                      child: EmptyPanel(
                        title: strings.quoteNoMatch,
                        message: strings.quoteSearchHint,
                      ),
                    )
                  else
                    SliverPadding(
                      padding: Space.gutter,
                      sliver: SliverLayoutBuilder(
                        builder: (context, constraints) {
                          final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
                          final columns = constraints.crossAxisExtent >= 320 * scale ? 2 : 1;
                          Widget card(SavedQuote quote) => _SavedQuoteCard(
                            key: ValueKey((widget.repository, quote.id, quote.updatedAtMs)),
                            repository: widget.repository,
                            quote: quote,
                            onEdit: () => _edit(quote),
                            onDelete: () => _delete(quote),
                          );
                          return SliverList.builder(
                            itemCount: (list.length + columns - 1) ~/ columns,
                            itemBuilder: (_, row) {
                              final index = row * columns;
                              if (columns == 1) return card(list[index]);
                              return Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(child: card(list[index])),
                                  const SizedBox(width: Space.sm),
                                  Expanded(
                                    child: index + 1 < list.length
                                        ? card(list[index + 1])
                                        : const SizedBox.shrink(),
                                  ),
                                ],
                              );
                            },
                          );
                        },
                      ),
                    ),
                  const SliverToBoxAdapter(child: SizedBox(height: 96)),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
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
}) async {
  final (background, foreground, accent) = quote.style.palette;
  final route = ModalRoute.of(context);
  try {
    final values = await repository.exports(
      quote,
      background: background.toARGB32(),
      foreground: foreground.toARGB32(),
      accent: accent.toARGB32(),
    );
    if (!context.mounted || route?.isCurrent == false) return;
    if (copyOnly) {
      await copyText(
        context,
        values.plain,
        success: context.l10n.quoteCopied,
        onFailure: () => unawaited(
          showQuoteExportSheet(context, quote: quote, exports: values),
        ),
      );
    } else {
      await showQuoteExportSheet(context, quote: quote, exports: values);
    }
  } catch (_) {
    if (context.mounted && route?.isCurrent != false) {
      notify(context, context.l10n.quoteExportFailed);
    }
  }
}

class _SavedQuoteCard extends StatefulWidget {
  const _SavedQuoteCard({
    super.key,
    required this.repository,
    required this.quote,
    required this.onEdit,
    required this.onDelete,
  });

  final QuoteRepository repository;
  final SavedQuote quote;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  State<_SavedQuoteCard> createState() => _SavedQuoteCardState();
}

class _SavedQuoteCardState extends State<_SavedQuoteCard> {
  bool _exporting = false;

  Future<void> _export({bool copyOnly = false}) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      await _exportCard(context, widget.repository, widget.quote, copyOnly: copyOnly);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final quote = widget.quote;
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.md),
      child: QuoteCard(
        text: quote.text,
        bookTitle: quote.bookTitle,
        author: quote.author,
        chapterTitle: quote.chapterTitle,
        style: quote.style,
        onEdit: widget.onEdit,
        actions: [
          if (_exporting)
            const SizedBox.square(dimension: 24, child: CircularProgressIndicator())
          else
            PopupMenuButton<VoidCallback>(
              onSelected: (action) => action(),
              iconColor: quote.style.palette.$2,
              itemBuilder: (_) => [
                PopupMenuItem(value: widget.onEdit, child: Text(strings.quoteEdit)),
                PopupMenuItem(value: () => _export(copyOnly: true), child: Text(strings.quoteCopy)),
                PopupMenuItem(value: () => _export(), child: Text(strings.quoteExport)),
                PopupMenuItem(value: widget.onDelete, child: Text(strings.quoteDelete)),
              ],
            ),
        ],
      ),
    );
  }
}

extension _QuoteAppearance on QuoteStyle {
  bool get story => switch (this) {
    QuoteStyle.paper || QuoteStyle.midnight || QuoteStyle.sepia ||
    QuoteStyle.ocean || QuoteStyle.forest => false,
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
    QuoteStyle.gradientSunset => (const Color(0xFFFF6B6B), Colors.white, const Color(0xFFFFE66D)),
    QuoteStyle.gradientOcean => (const Color(0xFF4ECDC4), Colors.white, const Color(0xFF556270)),
    QuoteStyle.gradientForest => (const Color(0xFF134E5E), Colors.white, const Color(0xFF71B280)),
    QuoteStyle.gradientLavender => (const Color(0xFFDA22FF), Colors.white, const Color(0xFF9733EE)),
    QuoteStyle.gradientMidnight => (const Color(0xFF232526), Colors.white, const Color(0xFF414345)),
    QuoteStyle.minimalLight => (const Color(0xFFF5F5F5), Colors.black, const Color(0xFFFFFFFF)),
    QuoteStyle.minimalDark => (const Color(0xFF1A1A1A), Colors.white, const Color(0xFF2D2D2D)),
    QuoteStyle.paperTexture => (const Color(0xFFFFF8DC), Colors.black, const Color(0xFFFAF0E6)),
    QuoteStyle.bookCover => (const Color(0xFF8B4513), Colors.white, const Color(0xFFD2691E)),
    QuoteStyle.auroraBorealis => (const Color(0xFF00C9FF), Colors.black, const Color(0xFF92FE9D)),
    QuoteStyle.cyberpunk => (const Color(0xFFFF007F), Colors.white, const Color(0xFF00F0FF)),
    QuoteStyle.roseGold => (const Color(0xFFF4C4F3), Colors.black, const Color(0xFFFC67FA)),
    QuoteStyle.cosmicPurple => (const Color(0xFF4A00E0), Colors.white, const Color(0xFF8E2DE2)),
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
  });

  final String text;
  final String bookTitle;
  final String author;
  final String chapterTitle;
  final QuoteStyle style;
  final List<Widget> actions;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final (bg, fg, accent) = style.palette;
    if (style.story) return _StoryCard(card: this);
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
  bool _initialized = false;
  bool _choseStyle = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    final preferred = ReadingScope.maybeOf(context)?.preferredQuoteStyle;
    _style = widget.initial?.style ??
        QuoteStyle.values.asNameMap()[preferred] ?? QuoteStyle.gradientSunset;
  }
  bool _failed = false;
  bool _saving = false;

  @override
  void dispose() {
    _text.dispose();
    _book.dispose();
    _author.dispose();
    _chapter.dispose();
    super.dispose();
  }

  void _rotate(int step) {
    if (_saving) return;
    setState(() {
      final values = _storyStyles;
      _style = values[(values.indexOf(_style) + step) % values.length];
      _choseStyle = true;
    });
  }

  Future<void> _save({bool export = false}) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _failed = false;
    });
    try {
      final previous = widget.initial;
      final saved = await widget.repository.save(
        SavedQuote(
          id: previous?.id ?? '',
          text: _text.text,
          bookTitle: _book.text,
          author: _author.text,
          chapterTitle: _chapter.text,
          style: _style,
          createdAtMs: previous?.createdAtMs ?? 0,
          updatedAtMs: previous?.updatedAtMs ?? 0,
        ),
      );
      if (mounted && _choseStyle) {
        try {
          await ReadingScope.maybeOf(context)?.savePreferredQuoteStyle(_style.name);
        } catch (_) {
          if (mounted) notify(context, context.l10n.readerOptionFailed);
        }
      }
      if (mounted && export) {
        await _exportCard(context, widget.repository, saved);
      }
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, true);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _failed = true;
          _saving = false;
        });
      }
    }
  }

  Future<void> _editField(TextEditingController field, String label, String key) async {
    if (_saving) return;
    var value = field.text;
    final result = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(label),
        scrollable: true,
        content: TextFormField(
          key: ValueKey(key),
          initialValue: value,
          autofocus: true,
          minLines: field == _text ? 3 : 1,
          maxLines: field == _text ? 10 : 1,
          maxLength: field == _text ? _maxTextLength : _maxMetaLength,
          onChanged: (next) => value = next,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(dialog.l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, value),
            child: Text(dialog.l10n.done),
          ),
        ],
      ),
    );
    if (!mounted || result == null) return;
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
    final ready = !_saving && draft.text.trim().isNotEmpty && draft.bookTitle.trim().isNotEmpty;
    return _QuoteStoryEditor(
      draft: draft,
      busy: _saving,
      failed: _failed,
      onMove: _rotate,
      onEditQuote: () => _editField(_text, s.quoteText, 'quote-text'),
      onEditBook: () => _editField(_book, s.bookTitle, 'quote-book'),
      onEditAuthor: () => _editField(_author, s.quoteAuthor, 'quote-author'),
      onEditChapter: () => _editField(_chapter, s.quoteChapter, 'quote-chapter'),
      onSave: ready ? () => _save() : null,
      onSaveExport: ready ? () => _save(export: true) : null,
      onShare: ready ? () => showQuoteExportSheet(context, quote: draft) : null,
    );
  }
}

Future<void> _shareDiscordCard(
  BuildContext context,
  GlobalKey card,
  SavedQuote quote,
) async {
  bool active() => context.mounted && ModalRoute.of(context)?.isCurrent == true;
  final ByteData? bytes;
  try {
    await WidgetsBinding.instance.endOfFrame;
    if (!context.mounted || !active()) return;
    final boundary = card.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary || boundary.size.isEmpty) {
      notify(context, context.l10n.quoteExportFailed);
      return;
    }
    // Capture only the displayed card, including its attribution, never the sheet.
    final image = await boundary.toImage(
      pixelRatio: 899.99 / boundary.size.longestSide,
    );
    try {
      bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    } finally {
      image.dispose();
    }
  } catch (_) {
    if (context.mounted && active()) notify(context, context.l10n.quoteExportFailed);
    return;
  }
  if (!context.mounted || !active()) return;
  if (bytes == null) {
    notify(context, context.l10n.quoteExportFailed);
    return;
  }
  await shareToDiscord(
    context,
    kind: 'quote',
    image: bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    title: quote.bookTitle,
    text: quote.text,
    author: quote.author,
  );
}

/// Exports are tied to the displayed quote revision and its card palette.
Future<void> showQuoteExportSheet(
  BuildContext context, {
  required SavedQuote quote,
  QuoteExports? exports,
}) {
  final card = GlobalKey();
  var sharing = false;
  return sheet<void>(
  context,
  Builder(
    builder: (sheetContext) {
      final strings = sheetContext.l10n;
      final plain = exports?.plain ?? strings.statsDraftQuote(
        quote.text,
        [quote.bookTitle, quote.author, quote.chapterTitle].where((part) => part.trim().isNotEmpty).join(' · '),
      );
      void copy(String text, String success) {
        // Keep the browser gesture and show feedback on the gallery.
        Navigator.pop(sheetContext);
        unawaited(_copyQuote(context, text, success));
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
                    style: Theme.of(context).textTheme.titleLarge,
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
            SettingsGroup(
              children: [
                StatefulBuilder(
                  builder: (actionContext, setState) => ActionTile(
                    icon: Icons.send_outlined,
                    title: strings.statsShareDiscord,
                    subtitle: strings.statsDiscordCardHint,
                    onTap: sharing ? null : () async {
                      if (sharing) return;
                      setState(() => sharing = true);
                      try {
                        await _shareDiscordCard(actionContext, card, quote);
                      } finally {
                        if (actionContext.mounted) setState(() => sharing = false);
                      }
                    },
                  ),
                ),
                if (canShareText)
                  ActionTile(
                    icon: Icons.share_outlined,
                    title: strings.share,
                    subtitle: strings.quotePlainHint,
                    onTap: () async {
                      final result = await shareText(plain);
                      if (!sheetContext.mounted) return;
                      if (result == TextShareResult.unavailable) {
                        notify(sheetContext, strings.statsShareUnavailable);
                      } else if (result == TextShareResult.handedOff &&
                          ModalRoute.of(sheetContext)?.isCurrent == true) {
                        Navigator.pop(sheetContext);
                      }
                    },
                  ),
                ActionTile(
                  icon: Icons.copy_rounded,
                  title: strings.quoteCopyPlain,
                  subtitle: strings.quotePlainHint,
                  onTap: () => copy(plain, strings.quoteCopied),
                ),
                if (exports != null) ActionTile(
                  icon: Icons.code_rounded,
                  title: strings.quoteCopyMarkdown,
                  subtitle: strings.quoteMarkdownHint,
                  onTap: () =>
                      copy(exports.markdown, strings.quoteMarkdownCopied),
                ),
                if (exports != null) ActionTile(
                  icon: Icons.image_outlined,
                  title: strings.quoteCopySvg,
                  subtitle: strings.quoteSvgHint(quote.style.label(strings)),
                  onTap: () => copy(exports.svg, strings.quoteSvgCopied),
                ),
              ],
            ),
          ],
        ),
      );
    },
  ),
);
}
