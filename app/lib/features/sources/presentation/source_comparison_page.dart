import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../downloads/download_services.dart';
import '../domain/source.dart';
import '../domain/source_comparison.dart';
import 'catalog_cover.dart';
import 'details_page.dart';
import 'shared.dart' show sourceAccess;

class SourceComparisonPage extends StatefulWidget {
  const SourceComparisonPage({
    super.key,
    required this.bookTitle,
    required this.currentChapters,
    required this.onSave,
    this.currentSourceId,
    this.adult = false,
  });

  final String bookTitle;
  final int currentChapters;
  final SaveSelection onSave;
  final String? currentSourceId;
  final bool adult;

  @override
  State<SourceComparisonPage> createState() => _SourceComparisonPageState();
}

enum _Phase { searching, empty, results, failed, cancelled }

class _SourceComparisonPageState extends State<SourceComparisonPage> {
  late final _query = TextEditingController(text: widget.bookTitle);
  late final _downloads = DownloadScope.of(context);
  late final StreamSubscription<void> _changes;
  var _phase = _Phase.searching;
  var _issue = ComparisonIssue.failed;
  int _generation = 0;
  int _done = 0;
  int _total = 0;
  SourceComparisonResult? _result;

  @override
  void initState() {
    super.initState();
    _changes = _downloads.registry.changes.listen((_) {
      // A privacy or installation change invalidates both the results and
      // any in-flight request. Do not send the title to a newly added source.
      if (mounted) _stop(ComparisonIssue.changed);
    });
    _run();
  }

  @override
  void didUpdateWidget(SourceComparisonPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.bookTitle != oldWidget.bookTitle ||
        widget.currentSourceId != oldWidget.currentSourceId ||
        widget.adult != oldWidget.adult) {
      _query.text = widget.bookTitle;
      _run();
    }
  }

  @override
  void dispose() {
    _generation++;
    _changes.cancel();
    _query.dispose();
    super.dispose();
  }

  void _stop([ComparisonIssue? issue]) {
    _generation++;
    setState(() {
      _result = null;
      _phase = issue == null ? _Phase.cancelled : _Phase.failed;
      if (issue != null) _issue = issue;
    });
  }

  Future<void> _run() async {
    final search = _query.text.trim();
    if (search.isEmpty) {
      _stop(ComparisonIssue.invalid);
      return;
    }
    final generation = ++_generation;
    bool cancelled() => !mounted || generation != _generation;
    setState(() {
      _phase = _Phase.searching;
      _done = _total = 0;
      _result = null;
    });
    try {
      final registry = _downloads.registry;
      await registry.load();
      if (cancelled()) return;
      if (!registry.allows(widget.adult)) {
        _stop(ComparisonIssue.changed);
        return;
      }
      final sources = [
        for (final item in registry.entries)
          if (item.enabled && item.source.canSearch) item.source,
      ];
      if (sources.isEmpty) {
        setState(() => _phase = _Phase.empty);
        return;
      }
      final comparison = _downloads.comparison;
      if (comparison == null) {
        _stop(ComparisonIssue.failed);
        return;
      }
      final result = await comparison.compare(
        title: search,
        sources: sources,
        currentSourceId: widget.currentSourceId,
        cancelled: cancelled,
        onProgress: (done, total) {
          if (cancelled()) return;
          setState(() {
            _done = done;
            _total = total;
          });
        },
      );
      if (cancelled()) return;
      setState(() {
        _result = result;
        _phase = result == null ? _Phase.cancelled : _Phase.results;
      });
    } on ComparisonFailure catch (failure) {
      if (!cancelled()) _stop(failure.issue);
    } catch (_) {
      if (!cancelled()) _stop(ComparisonIssue.failed);
    }
  }

  @override
  Widget build(BuildContext context) =>
      sourceAccess(_downloads.registry, widget.adult, _content);

  Widget _content(BuildContext context) {
    final theme = Theme.of(context);
    final labels = context.l10n;
    final searching = _phase == _Phase.searching;
    return Scaffold(
      appBar: AppBar(title: Text(labels.comparisonTitle)),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: CustomScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: Space.page,
                      vertical: Space.sm,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: _query,
                          textInputAction: TextInputAction.search,
                          onSubmitted: (_) => _run(),
                          decoration: InputDecoration(
                            labelText: labels.comparisonQuery,
                            prefixIcon: const Icon(Icons.search_rounded),
                            suffixIcon: IconButton(
                              tooltip: searching
                                  ? labels.cancel
                                  : labels.comparisonAction,
                              icon: Icon(
                                searching
                                    ? Icons.close_rounded
                                    : Icons.refresh_rounded,
                              ),
                              onPressed: searching ? () => _stop() : _run,
                            ),
                          ),
                        ),
                        const SizedBox(height: Space.xs),
                        Text(
                          labels.comparisonCurrent(widget.currentChapters),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (searching)
                  SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        LinearProgressIndicator(
                          value: _total == 0 ? null : _done / _total,
                        ),
                        Padding(
                          padding: const EdgeInsets.all(Space.page),
                          child: Text(
                            _total == 0
                                ? labels.comparisonSearching
                                : labels.comparisonProgress(_done, _total),
                            style: theme.textTheme.bodyMedium,
                          ),
                        ),
                      ],
                    ),
                  )
                else if (_result case final result?
                    when result.entries.isNotEmpty)
                  SliverPadding(
                    padding: Space.sheet,
                    sliver: SliverList.builder(
                      itemCount:
                          result.entries.length +
                          (result.unavailable.isEmpty ? 0 : 1),
                      itemBuilder: (_, index) {
                        if (index == result.entries.length) {
                          return _unavailable(result.unavailable);
                        }
                        final entry = result.entries[index];
                        return _ComparisonCard(
                          entry: entry,
                          currentChapters: widget.currentChapters,
                          onOpen: () async {
                            if (await DownloadScope.openLinkedBook(
                              this.context,
                              entry.source.id,
                              entry.book.url,
                              stillCurrent: () => mounted,
                            )) {
                              return;
                            }
                            if (!mounted) return;
                            await Navigator.of(this.context).push<void>(
                              MaterialPageRoute(
                                builder: (_) => DetailsPage(
                                  fromSearch: true,
                                  match: (
                                    source: entry.source,
                                    book: entry.book,
                                  ),
                                  onSave: widget.onSave,
                                ),
                              ),
                            );
                          },
                        );
                      },
                    ),
                  )
                else
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: _empty(labels),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _empty(AppStrings labels) {
    final unavailable = _result?.unavailable ?? const <Source>[];
    final (title, message) = switch (_phase) {
      _Phase.empty => (
        _downloads.registry.entries.every((item) => item.source.extractorOnly)
            ? labels.comparisonEmpty
            : labels.noSources,
        labels.comparisonInstall,
      ),
      _Phase.failed => (
        labels.comparisonFailed,
        switch (_issue) {
          ComparisonIssue.invalid => labels.comparisonInvalid,
          ComparisonIssue.busy => labels.comparisonBusy,
          ComparisonIssue.changed => labels.comparisonChanged,
          ComparisonIssue.failed => labels.comparisonTryLater,
        },
      ),
      _Phase.cancelled => (labels.cancelled, labels.comparisonEdit),
      _ when unavailable.isNotEmpty => (
        labels.comparisonUnavailable,
        unavailable.map((source) => source.name).join('\n'),
      ),
      _ => (labels.comparisonNoMatches, labels.comparisonEdit),
    };
    return EmptyPanel(
      title: title,
      message: message,
      action: _phase == _Phase.empty
          ? null
          : FilledButton(onPressed: _run, child: Text(labels.comparisonRetry)),
    );
  }

  Widget _unavailable(List<Source> sources) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.comparisonUnavailable,
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: Space.xs),
          for (final source in sources)
            Text(
              source.name,
              textDirection: context.labelDirection(source.name),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
        ],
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
    final labels = context.l10n;
    final count = entry.chapterCount;
    final delta = count == null ? null : count - currentChapters;
    final (badge, background, foreground) = switch (delta) {
      null => (labels.error, colors.errorContainer, colors.onErrorContainer),
      final int n when n > 0 => (
        labels.comparisonMore(n),
        colors.primaryContainer,
        colors.onPrimaryContainer,
      ),
      final int n => (
        n == 0 ? labels.comparisonSame : labels.comparisonFewer(-n),
        colors.surfaceContainerHighest,
        colors.onSurfaceVariant,
      ),
    };
    final detail = switch ((count, entry.latestChapter)) {
      (null, _) => labels.comparisonCountFailed,
      (final int n, null) => labels.appHomeChapters(n),
      (final int n, final String title) => labels.comparisonLatest(n, title),
    };
    return Card(
      margin: const EdgeInsets.only(bottom: Space.sm),
      child: InkWell(
        borderRadius: Space.control,
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.all(Space.md),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: Space.target,
                height: Space.target * Space.coverRatio,
                child: CatalogCover(source: entry.source, book: entry.book.url),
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
                          textDirection: context.labelDirection(
                            entry.source.name,
                          ),
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: colors.primary,
                          ),
                        ),
                        if (entry.isCurrentSource)
                          _Badge(
                            labels.comparisonCurrentSource,
                            colors.secondaryContainer,
                            colors.onSecondaryContainer,
                          ),
                        _Badge(badge, background, foreground),
                      ],
                    ),
                    const SizedBox(height: Space.xs),
                    Text(
                      entry.book.title,
                      textDirection: context.labelDirection(entry.book.title),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: Space.xs),
                    Text(
                      detail,
                      maxLines: 3,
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

class _Badge extends StatelessWidget {
  const _Badge(this.label, this.background, this.foreground);
  final String label;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(color: background, borderRadius: Space.pill),
    child: Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: Space.sm,
        vertical: Space.xs,
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall
            ?.copyWith(color: foreground),
      ),
    ),
  );
}
