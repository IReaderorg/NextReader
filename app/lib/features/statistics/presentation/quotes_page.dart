import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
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
  String _search = '';

  void _refresh() {
    if (mounted) {
      setState(() => _quotes = widget.repository.load());
    }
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
    await widget.repository.delete(quote.id);
    if (mounted) {
      notify(context, 'Quote removed.');
      _refresh();
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Saved quotes'),
      actions: [
        IconButton(
          tooltip: 'New quote',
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
              final list = snapshot.data;
              if (list == null) {
                return const Center(child: CircularProgressIndicator());
              }
              final query = _search.trim().toLowerCase();
              final filtered = query.isEmpty
                  ? list
                  : [
                      for (final q in list)
                        if (q.text.toLowerCase().contains(query) ||
                            q.bookTitle.toLowerCase().contains(query) ||
                            q.author.toLowerCase().contains(query))
                          q,
                    ];
              return ListView(
                padding: const EdgeInsets.all(Space.page),
                children: [
                  if (list.isNotEmpty) ...[
                    TextField(
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.search_rounded),
                        labelText: 'Search quotes',
                      ),
                      onChanged: (value) => setState(() => _search = value),
                    ),
                    const SizedBox(height: Space.md),
                  ],
                  if (list.isEmpty)
                    EmptyPanel(
                      title: 'No saved quotes yet',
                      message: 'Save memorable passages from your novels and customize literary quote cards.',
                      action: FilledButton.icon(
                        onPressed: () => _edit(),
                        icon: const Icon(Icons.format_quote_rounded),
                        label: const Text('Create quote'),
                      ),
                    )
                  else if (filtered.isEmpty)
                    const EmptyPanel(
                      title: 'No matching quotes',
                      message: 'Try a different keyword or book title.',
                    )
                  else
                    for (final quote in filtered) ...[
                      QuoteCard(
                        text: quote.text,
                        bookTitle: quote.bookTitle,
                        author: quote.author,
                        chapterTitle: quote.chapterTitle,
                        style: quote.style,
                        actions: [
                          IconButton(
                            tooltip: 'Export quote card',
                            icon: const Icon(Icons.ios_share_rounded, size: 20),
                            onPressed: () =>
                                showQuoteExportSheet(context, quote: quote),
                          ),
                          IconButton(
                            tooltip: 'Copy quote',
                            icon: const Icon(Icons.copy_rounded, size: 20),
                            onPressed: () => copyText(
                              context,
                              quote.formatCopy(),
                              success: 'Quote copied.',
                            ),
                          ),
                          IconButton(
                            tooltip: 'Edit quote',
                            icon: const Icon(Icons.edit_outlined, size: 20),
                            onPressed: () => _edit(quote),
                          ),
                          IconButton(
                            tooltip: 'Delete quote',
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              size: 20,
                            ),
                            onPressed: () => _delete(quote),
                          ),
                        ],
                      ),
                      const SizedBox(height: Space.md),
                    ],
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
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
  });

  final String text;
  final String bookTitle;
  final String author;
  final String chapterTitle;
  final QuoteStyle style;
  final List<Widget> actions;

  (Color bg, Color fg, Color accent) _palette() => switch (style) {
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

  @override
  Widget build(BuildContext context) {
    final (bg, fg, accent) = _palette();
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
            Row(
              children: [
                Icon(Icons.format_quote_rounded, color: accent, size: 28),
                const Spacer(),
                if (actions.isNotEmpty)
                  IconTheme(
                    data: IconThemeData(color: fg.withValues(alpha: 0.78)),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: actions,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: Space.sm),
            Text(
              text.trim().isEmpty ? 'Your quote preview appears here…' : text,
              style: type.titleMedium?.copyWith(
                fontFamily: 'Lora',
                color: fg,
                height: 1.55,
              ),
            ),
            if (attribution.isNotEmpty) ...[
              const SizedBox(height: Space.md),
              Text(
                '— $attribution',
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
  String? _error;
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
      _error = null;
    });
    try {
      final quote = SavedQuote(
        id:
            widget.initial?.id ??
            DateTime.now().microsecondsSinceEpoch.toString(),
        text: _text.text.trim(),
        bookTitle: _book.text.trim(),
        author: _author.text.trim(),
        chapterTitle: _chapter.text.trim(),
        style: _style,
        createdAtMs:
            widget.initial?.createdAtMs ??
            DateTime.now().millisecondsSinceEpoch,
      );
      await widget.repository.save(quote);
      if (mounted) Navigator.pop(context, true);
    } on FormatException catch (err) {
      if (mounted) setState(() => _error = err.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not save this quote.');
    } finally {
      if (mounted) setState(() => _saving = false);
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
            widget.initial == null ? 'Quote editor' : 'Edit quote',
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
                  label: Text(style.label),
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
            maxLength: SavedQuote.maxTextLength,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'Quote text',
              counterText: '',
            ),
          ),
          const SizedBox(height: Space.sm),
          TextField(
            key: const ValueKey('quote-book'),
            controller: _book,
            maxLength: SavedQuote.maxMetaLength,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'Book title',
              counterText: '',
            ),
          ),
          const SizedBox(height: Space.sm),
          TextField(
            key: const ValueKey('quote-author'),
            controller: _author,
            maxLength: SavedQuote.maxMetaLength,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'Author (optional)',
              counterText: '',
            ),
          ),
          const SizedBox(height: Space.sm),
          TextField(
            controller: _chapter,
            maxLength: SavedQuote.maxMetaLength,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'Chapter (optional)',
              counterText: '',
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: Space.sm),
            Text(
              _error!,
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
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: _saving ? null : _save,
                child: const Text('Save quote'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Export sheet for a styled quote card: plain text, Markdown blockquote, or
/// self-contained themed SVG card markup.
Future<void> showQuoteExportSheet(
  BuildContext context, {
  required SavedQuote quote,
}) => sheet<void>(
  context,
  SingleChildScrollView(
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
                'Export quote card',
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
              title: 'Copy plain quote',
              subtitle: 'Formatted text with book & author attribution',
              onTap: () => copyText(
                context,
                quote.formatCopy(),
                success: 'Quote copied.',
              ),
            ),
            ActionTile(
              icon: Icons.code_rounded,
              title: 'Copy Markdown blockquote',
              subtitle: 'Ready for notes, Obsidian, or Notion',
              onTap: () => copyText(
                context,
                quote.formatMarkdown(),
                success: 'Markdown quote copied.',
              ),
            ),
            ActionTile(
              icon: Icons.image_outlined,
              title: 'Copy styled SVG card',
              subtitle:
                  'Self-contained ${quote.style.label} vector card markup',
              onTap: () => copyText(
                context,
                quote.formatSvgCard(),
                success: 'SVG quote card copied.',
              ),
            ),
          ],
        ),
      ],
    ),
  ),
);
