import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/quotes.dart';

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
    await sheet<bool>(
      context,
      QuoteEditorSheet(
        repository: repository,
        initial: initial,
        prefillText: prefillText,
        prefillBookTitle: prefillBookTitle,
        prefillAuthor: prefillAuthor,
        prefillChapter: prefillChapter,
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

  @override
  void didUpdateWidget(QuotesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repository != widget.repository) _refresh();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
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
      title: Text(context.l10n.quoteSaved),
      actions: [
        IconButton(
          tooltip: context.l10n.quoteNew,
          icon: const Icon(Icons.add_rounded),
          onPressed: () => _edit(),
        ),
      ],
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
                slivers: [
                  if (list.isNotEmpty || searching)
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
                          decoration: InputDecoration(
                            prefixIcon: const Icon(Icons.search_rounded),
                            labelText: strings.quoteSearch,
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
                      sliver: SliverList.builder(
                        itemCount: list.length,
                        itemBuilder: (_, index) {
                          final quote = list[index];
                          return _SavedQuoteCard(
                            key: ValueKey((
                              widget.repository,
                              quote.id,
                              quote.updatedAtMs,
                            )),
                            repository: widget.repository,
                            quote: quote,
                            onEdit: () => _edit(quote),
                            onDelete: () => _delete(quote),
                          );
                        },
                      ),
                    ),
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

/// Prepare only visible cards so a browser clipboard write can start directly
/// from its button gesture without waiting for an HTTP round trip.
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
  late Future<QuoteExports> _exports = _prepare();

  Future<QuoteExports> _prepare() {
    final (background, foreground, accent) = widget.quote.style.palette;
    return widget.repository.exports(
      widget.quote,
      background: background.toARGB32(),
      foreground: foreground.toARGB32(),
      accent: accent.toARGB32(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final quote = widget.quote;
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.md),
      child: FutureBuilder<QuoteExports>(
        future: _exports,
        builder: (context, snapshot) {
          final exports = snapshot.data;
          return QuoteCard(
            text: quote.text,
            bookTitle: quote.bookTitle,
            author: quote.author,
            chapterTitle: quote.chapterTitle,
            style: quote.style,
            actions: [
              if (snapshot.hasError)
                IconButton(
                  tooltip: strings.retry,
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                  onPressed: () {
                    final request = _prepare();
                    setState(() {
                      _exports = request;
                    });
                  },
                )
              else ...[
                IconButton(
                  tooltip: strings.quoteExport,
                  icon: const Icon(Icons.ios_share_rounded, size: 20),
                  onPressed: exports == null
                      ? null
                      : () => showQuoteExportSheet(
                          context,
                          quote: quote,
                          exports: exports,
                        ),
                ),
                IconButton(
                  tooltip: strings.quoteCopy,
                  icon: const Icon(Icons.copy_rounded, size: 20),
                  onPressed: exports == null
                      ? null
                      : () => _copyQuote(
                          context,
                          exports.plain,
                          strings.quoteCopied,
                        ),
                ),
              ],
              IconButton(
                tooltip: strings.quoteEdit,
                icon: const Icon(Icons.edit_outlined, size: 20),
                onPressed: widget.onEdit,
              ),
              IconButton(
                tooltip: strings.quoteDelete,
                icon: const Icon(Icons.delete_outline_rounded, size: 20),
                onPressed: widget.onDelete,
              ),
            ],
            exportError: snapshot.hasError ? strings.quoteExportFailed : null,
          );
        },
      ),
    );
  }
}

extension _QuoteAppearance on QuoteStyle {
  String label(AppStrings strings) => switch (this) {
    QuoteStyle.paper => strings.quotePaper,
    QuoteStyle.midnight => strings.quoteMidnight,
    QuoteStyle.sepia => strings.quoteSepia,
    QuoteStyle.ocean => strings.quoteOcean,
    QuoteStyle.forest => strings.quoteForest,
  };

  (Color bg, Color fg, Color accent) get palette => switch (this) {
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
    this.exportError,
  });

  final String text;
  final String bookTitle;
  final String author;
  final String chapterTitle;
  final QuoteStyle style;
  final List<Widget> actions;
  final String? exportError;

  @override
  Widget build(BuildContext context) {
    final (bg, fg, accent) = style.palette;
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
            if (exportError case final issue?)
              Semantics(
                liveRegion: true,
                child: Text(issue, style: type.bodySmall?.copyWith(color: fg)),
              ),
            const SizedBox(height: Space.sm),
            Text(
              text.trim().isEmpty ? context.l10n.quotePreview : text,
              style: type.titleMedium?.copyWith(
                fontFamily: 'Lora',
                color: fg,
                height: 1.55,
              ),
            ),
            if (attribution.isNotEmpty) ...[
              const SizedBox(height: Space.md),
              Text(
                context.l10n.quoteAttribution(attribution),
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
  late QuoteStyle _style = widget.initial?.style ?? QuoteStyle.midnight;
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

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _failed = false;
    });
    try {
      final previous = widget.initial;
      await widget.repository.save(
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
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _failed = true;
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.initial == null
                ? context.l10n.quoteEditor
                : context.l10n.quoteEdit,
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: Space.md),
          QuoteCard(
            text: _text.text,
            bookTitle: _book.text,
            author: _author.text,
            chapterTitle: _chapter.text,
            style: _style,
          ),
          const SizedBox(height: Space.md),
          Wrap(
            spacing: Space.xs,
            runSpacing: Space.xs,
            children: [
              for (final style in QuoteStyle.values)
                ChoiceChip(
                  label: Text(style.label(context.l10n)),
                  selected: _style == style,
                  onSelected: (_) => setState(() => _style = style),
                ),
            ],
          ),
          const SizedBox(height: Space.md),
          TextField(
            key: const ValueKey('quote-text'),
            controller: _text,
            maxLines: 3,
            maxLength: _maxTextLength,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: context.l10n.quoteText,
              counterText: '',
            ),
          ),
          const SizedBox(height: Space.sm),
          TextField(
            key: const ValueKey('quote-book'),
            controller: _book,
            maxLength: _maxMetaLength,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: context.l10n.bookTitle,
              counterText: '',
            ),
          ),
          const SizedBox(height: Space.sm),
          TextField(
            key: const ValueKey('quote-author'),
            controller: _author,
            maxLength: _maxMetaLength,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: context.l10n.quoteAuthor,
              counterText: '',
            ),
          ),
          const SizedBox(height: Space.sm),
          TextField(
            controller: _chapter,
            maxLength: _maxMetaLength,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: context.l10n.quoteChapter,
              counterText: '',
            ),
          ),
          if (_failed) ...[
            const SizedBox(height: Space.sm),
            Text(
              context.l10n.quoteSaveFailed,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ],
          const SizedBox(height: Space.lg),
          OverflowBar(
            alignment: MainAxisAlignment.end,
            spacing: Space.sm,
            children: [
              TextButton(
                onPressed: _saving ? null : () => Navigator.pop(context, false),
                child: Text(context.l10n.cancel),
              ),
              FilledButton(
                onPressed: _saving ? null : _save,
                child: Text(context.l10n.quoteSave),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Exports are tied to the displayed quote revision and its card palette.
Future<void> showQuoteExportSheet(
  BuildContext context, {
  required SavedQuote quote,
  required QuoteExports exports,
}) => sheet<void>(
  context,
  Builder(
    builder: (sheetContext) {
      final strings = sheetContext.l10n;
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
            QuoteCard(
              text: quote.text,
              bookTitle: quote.bookTitle,
              author: quote.author,
              chapterTitle: quote.chapterTitle,
              style: quote.style,
            ),
            const SizedBox(height: Space.md),
            SettingsGroup(
              children: [
                ActionTile(
                  icon: Icons.copy_rounded,
                  title: strings.quoteCopyPlain,
                  subtitle: strings.quotePlainHint,
                  onTap: () => copy(exports.plain, strings.quoteCopied),
                ),
                ActionTile(
                  icon: Icons.code_rounded,
                  title: strings.quoteCopyMarkdown,
                  subtitle: strings.quoteMarkdownHint,
                  onTap: () =>
                      copy(exports.markdown, strings.quoteMarkdownCopied),
                ),
                ActionTile(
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
