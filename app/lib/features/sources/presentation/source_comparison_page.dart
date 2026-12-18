import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../downloads/download_services.dart';
import '../domain/source.dart';
import '../domain/source_comparison.dart';
import 'catalog_cover.dart';
import 'details_page.dart';

/// Side-by-side comparison of a novel across installed enabled WASM sources,
/// matching IReader's Source Comparison screen.
class SourceComparisonPage extends StatefulWidget {
  const SourceComparisonPage({
    super.key,
    required this.bookTitle,
    required this.currentChapters,
    required this.sources,
    required this.catalog,
    required this.onSave,
    this.currentSourceId,
  });

  final String bookTitle;
  final int currentChapters;
  final List<Source> sources;
  final Catalog catalog;
  final SaveSelection onSave;
  final String? currentSourceId;

  @override
  State<SourceComparisonPage> createState() => _SourceComparisonPageState();
}

class _SourceComparisonPageState extends State<SourceComparisonPage> {
  late final _query = TextEditingController(text: widget.bookTitle);
  bool _loading = false;
  bool _disposed = false;
  int _generation = 0;
  int _done = 0;
  int _total = 0;
  SourceComparisonResult? _result;

  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _query.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    final search = _query.text.trim();
    if (search.isEmpty) return;
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _done = 0;
      _total = 0;
      _result = null;
    });
    final result = await compareBookAcrossSources(
      title: search,
      sources: widget.sources,
      catalog: widget.catalog,
      currentSourceId: widget.currentSourceId,
      cancelled: () => _disposed || generation != _generation,
      onProgress: (done, total) {
        if (mounted && generation == _generation) {
          setState(() {
            _done = done;
            _total = total;
          });
        }
      },
    );
    if (mounted && generation == _generation) {
      setState(() {
        _loading = false;
        _result = result;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final result = _result;

    return Scaffold(
      appBar: AppBar(title: const Text('Compare sources')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    Space.page,
                    Space.sm,
                    Space.page,
                    Space.sm,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _query,
                        textInputAction: TextInputAction.search,
                        onSubmitted: (_) => _run(),
                        decoration: InputDecoration(
                          labelText: 'Search title across installed sources',
                          prefixIcon: const Icon(Icons.search_rounded),
                          suffixIcon: IconButton(
                            tooltip: 'Compare',
                            icon: const Icon(Icons.refresh_rounded),
                            onPressed: _loading ? null : _run,
                          ),
                        ),
                      ),
                      const SizedBox(height: Space.xs),
                      Text(
                        'Current library copy: ${widget.currentChapters} chapters',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_loading) ...[
                  LinearProgressIndicator(
                    value: _total == 0 ? null : _done / _total,
                  ),
                  Padding(
                    padding: const EdgeInsets.all(Space.page),
                    child: Text(
                      _total == 0
                          ? 'Searching enabled WASM sources…'
                          : 'Checking chapter counts ($_done / $_total)…',
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                ] else if (widget.sources.isEmpty)
                  const Expanded(
                    child: EmptyPanel(
                      title: 'No sources installed',
                      message: 'Install one or more external .wasm sources in Sources to compare chapter counts across sites.',
                    ),
                  )
                else if (result != null && result.entries.isEmpty)
                  Expanded(
                    child: EmptyPanel(
                      title: 'No matching titles found',
                      message: result.errors.isEmpty
                          ? 'Try shortening or editing the title above to search again.'
                          : result.errors.join('\n'),
                      action: FilledButton(
                        onPressed: _run,
                        child: const Text('Search again'),
                      ),
                    ),
                  )
                else if (result != null)
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(
                        Space.page,
                        Space.sm,
                        Space.page,
                        Space.xl,
                      ),
                      children: [
                        for (final entry in result.entries)
                          _ComparisonCard(
                            entry: entry,
                            currentChapters: widget.currentChapters,
                            onOpen: () => Navigator.of(context).push<void>(
                              MaterialPageRoute(
                                builder: (_) => DetailsPage(
                                  match: (
                                    source: entry.source,
                                    book: entry.book,
                                  ),
                                  onSave: widget.onSave,
                                ),
                              ),
                            ),
                          ),
                        if (result.errors.isNotEmpty) ...[
                          const SizedBox(height: Space.md),
                          Text(
                            'Unavailable sources',
                            style: theme.textTheme.titleSmall,
                          ),
                          const SizedBox(height: Space.xs),
                          for (final err in result.errors)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 2),
                              child: Text(
                                err,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ComparisonCard extends StatelessWidget {
  const _ComparisonCard({
    required this.entry,
    required this.currentChapters,
    required this.onOpen,
  });

  final SourceComparisonEntry entry;
  final int currentChapters;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final count = entry.chapterCount;
    final delta = count == null ? null : count - currentChapters;

    final (badgeText, badgeBg, badgeFg) = switch (delta) {
      null => ('Error', colors.errorContainer, colors.onErrorContainer),
      > 0 => (
        '+$delta chapters',
        colors.primaryContainer,
        colors.onPrimaryContainer,
      ),
      0 => (
        'Same count',
        colors.surfaceContainerHighest,
        colors.onSurfaceVariant,
      ),
      _ => (
        '$delta chapters',
        colors.surfaceContainerHighest,
        colors.onSurfaceVariant,
      ),
    };

    return Card(
      margin: const EdgeInsets.only(bottom: Space.sm),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.all(Space.md),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 48,
                height: 72,
                child:
                    context
                            .dependOnInheritedWidgetOfExactType<
                              DownloadScope
                            >() !=
                        null
                    ? CatalogCover(source: entry.source, book: entry.book.url)
                    : DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerHighest,
                          borderRadius: Space.control,
                        ),
                        child: Icon(
                          Icons.menu_book_rounded,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
              ),
              const SizedBox(width: Space.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: Space.xs,
                      runSpacing: Space.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          entry.source.name,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: colors.primary,
                          ),
                        ),
                        if (entry.isCurrentSource)
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: colors.secondaryContainer,
                              borderRadius: Space.pill,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              child: Text(
                                'Current source',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colors.onSecondaryContainer,
                                ),
                              ),
                            ),
                          ),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: badgeBg,
                            borderRadius: Space.pill,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            child: Text(
                              badgeText,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: badgeFg,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      entry.book.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      entry.error != null
                          ? entry.error!
                          : [
                              '$count chapters',
                              if (entry.latestChapter != null)
                                'Latest: ${entry.latestChapter}',
                            ].join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded),
            ],
          ),
        ),
      ),
    );
  }
}
