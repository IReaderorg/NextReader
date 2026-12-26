part of 'migration_dialog.dart';

class _EditionComparison extends StatelessWidget {
  const _EditionComparison({
    required this.book,
    required this.origin,
    required this.target,
  });

  final Book book;
  final MigrationOrigin origin;
  final BookMatch target;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final type = theme.textTheme;
    final source = origin.sourceId ?? book.sourceId ?? origin.legacySourceId;
    final current = Uri.tryParse(origin.bookUrl ?? '');
    Widget heading(String label) => Semantics(
      header: true,
      child: Text(
        label,
        style: type.labelLarge?.copyWith(color: theme.colorScheme.primary),
      ),
    );
    Widget location(Uri url) => Text(
      '${url.origin}${url.path}',
      textDirection: TextDirection.ltr,
      style: type.bodySmall,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        heading(s.bookFlowCurrentEdition),
        Text(book.title, style: type.titleMedium),
        if (book.author.isNotEmpty) Text(book.author),
        if (source != null && source.isNotEmpty)
          Text(source, textDirection: TextDirection.ltr, style: type.bodySmall),
        if (current != null &&
            (current.scheme == 'https' || current.scheme == 'http') &&
            current.host.isNotEmpty)
          location(current),
        const SizedBox(height: Space.md),
        heading(s.bookFlowTargetEdition),
        Text(target.book.title, style: type.titleMedium),
        if (target.book.author.isNotEmpty) Text(target.book.author),
        Text(target.source.name),
        location(target.book.url),
      ],
    );
  }
}

enum _ReviewFilter {
  all,
  ambiguous,
  unmatched,
  retained,
  manual,
  automatic,
  current,
  offline,
  read,
  bookmarked,
  notes,
  appended;

  String label(AppStrings s) => switch (this) {
    all => s.all,
    ambiguous => s.providerRecoverAmbiguous,
    unmatched => s.migrationUnmatched,
    retained => s.bookFlowMigrationRetained,
    manual => s.bookFlowManualMatch,
    automatic => s.migrationAutomatic,
    current => s.currentChapter,
    offline => s.offline,
    read => s.read,
    bookmarked => s.bookmarked,
    notes => s.bookNotes,
    appended => s.bookFlowMigrationAppended,
  };
}

class _ReviewChapters extends StatefulWidget {
  const _ReviewChapters({
    super.key,
    required this.review,
    required this.book,
    required this.origin,
    required this.onChoose,
    required this.busy,
    required this.onFiltered,
  });
  final MigrationReview review;
  final Book book;
  final MigrationOrigin origin;
  final ValueChanged<MigrationRow> onChoose;
  final bool busy;
  final ValueChanged<bool> onFiltered;

  @override
  State<_ReviewChapters> createState() => _ReviewChaptersState();
}

class _ReviewChaptersState extends State<_ReviewChapters> {
  static const _size = 50;
  final _query = TextEditingController();
  final _scroll = ScrollController(keepScrollOffset: false);
  final _controls = GlobalKey();
  Timer? _timer;
  int _request = 0;
  _ReviewFilter _filter = _ReviewFilter.all;
  int _first = 0;
  int _total = 0;
  List<int> _page = const [];
  bool _pending = false;
  bool _filtered = false;

  void clearFilters() {
    if (!mounted || widget.busy || !_filtered) return;
    final anchor =
        !_pending && _filter != _ReviewFilter.appended && _page.isNotEmpty
        ? _page.first
        : 0;
    _query.clear();
    _filter = _ReviewFilter.all;
    _change(first: (anchor ~/ _size) * _size, navigate: true);
  }

  @override
  void initState() {
    super.initState();
    _initialPage();
  }

  @override
  void didUpdateWidget(_ReviewChapters old) {
    super.didUpdateWidget(old);
    if (!identical(old.review.plan.rows, widget.review.plan.rows) ||
        old.review.plan.token != widget.review.plan.token ||
        old.book.chapter != widget.book.chapter) {
      _timer?.cancel();
      if (!_filtered) {
        _initialPage();
      } else {
        _pending = true;
        final request = ++_request;
        final pixels = _scroll.hasClients ? _scroll.offset : 0.0;
        scheduleMicrotask(() {
          if (mounted && request == _request) {
            unawaited(_find(request, restore: pixels));
          }
        });
      }
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _initialPage() {
    _total = widget.review.plan.rows.length;
    if (_first >= _total) {
      _first = _total == 0 ? 0 : ((_total - 1) ~/ _size) * _size;
    }
    _page = List.generate(
      (_total - _first).clamp(0, _size).toInt(),
      (i) => _first + i,
    );
    _pending = false;
  }

  _ReviewFilter _status(MigrationRow row) {
    if (widget.review.choices.containsKey(row.index)) {
      return row.targetIndex == null
          ? _ReviewFilter.retained
          : _ReviewFilter.manual;
    }
    if (row.targetIndex != null) return _ReviewFilter.automatic;
    return row.reason == 'ambiguous'
        ? _ReviewFilter.ambiguous
        : _ReviewFilter.unmatched;
  }

  bool _accept(MigrationRow row) => switch (_filter) {
    _ReviewFilter.all => true,
    _ReviewFilter.offline => row.available,
    _ReviewFilter.read => row.wasRead,
    _ReviewFilter.bookmarked => row.bookmarked,
    _ReviewFilter.notes => row.notes > 0,
    _ReviewFilter.current => row.index == widget.book.chapter,
    _ => _status(row) == _filter,
  };

  void _change({int first = 0, bool typing = false, bool navigate = false}) {
    if (widget.busy) return;
    _timer?.cancel();
    final request = ++_request;
    final filtered =
        _filter != _ReviewFilter.all || _query.text.trim().isNotEmpty;
    if (_filtered != filtered) {
      _filtered = filtered;
      widget.onFiltered(filtered);
    }
    setState(() {
      _first = first;
      if (_filtered) {
        _pending = true;
      } else {
        _initialPage();
      }
    });
    if (!_filtered) {
      if (navigate) _position(request);
      return;
    }
    final length = _filter == _ReviewFilter.appended
        ? widget.review.plan.append.length
        : widget.review.plan.rows.length;
    if (typing && ChapterSearch.defer(length, _query.text)) {
      _timer = Timer(ChapterSearch.delay, () => _find(request));
    } else {
      unawaited(_find(request, navigate: navigate));
    }
  }

  void _position(int request, [double? restore]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || request != _request || !_scroll.hasClients) return;
      if (restore != null) {
        _scroll.jumpTo(
          restore.clamp(0.0, _scroll.position.maxScrollExtent).toDouble(),
        );
      } else if (_controls.currentContext case final controls?) {
        unawaited(Scrollable.ensureVisible(controls));
      } else {
        _scroll.jumpTo(0);
      }
    });
  }

  // Keep only this page and the last page, so an edit removing the final
  // match can fall back one page without retaining the entire result set.
  Future<void> _find(
    int request, {
    double? restore,
    bool navigate = false,
  }) async {
    final plan = widget.review.plan;
    final chapters = widget.review.details.chapters;
    final append = _filter == _ReviewFilter.appended;
    final count = append ? plan.append.length : plan.rows.length;
    final search = ChapterSearch(_query.text);
    final pattern = search.pattern;
    final number = search.number;
    final page = <int>[];
    final last = <int>[];
    var total = 0;
    final budget = Stopwatch()..start();
    for (var i = 0; i < count; i++) {
      if (i % 128 == 0 && budget.elapsedMicroseconds >= 2500) {
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || request != _request) return;
        budget.reset();
      }
      final row = append ? null : plan.rows[i];
      if (row != null && !_accept(row)) continue;
      final target = append ? plan.append[i] : row?.targetIndex;
      final ordinal = row?.index ?? target!;
      if (search.term.isNotEmpty &&
          number != ordinal + 1 &&
          !(row != null && pattern?.hasMatch(row.title) == true) &&
          !(target != null &&
              pattern?.hasMatch(chapters[target].title) == true)) {
        continue;
      }
      if (total % _size == 0) last.clear();
      last.add(i);
      if (total >= _first && page.length < _size) page.add(i);
      total++;
    }
    if (!mounted || request != _request) return;
    setState(() {
      _total = total;
      _page = page.isEmpty ? last : page;
      if (page.isEmpty) _first = total - last.length;
      _pending = false;
    });
    if (restore != null || navigate) _position(request, restore);
  }

  Widget _overview(AppStrings s, TextTheme type) {
    final review = widget.review;
    final plan = review.plan;
    return Padding(
      padding: const EdgeInsets.all(Space.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _EditionComparison(
            book: widget.book,
            origin: widget.origin,
            target: (source: review.source, book: review.details.book),
          ),
          const SizedBox(height: Space.md),
          Text(
            s.migrationSummary(
              plan.matched,
              plan.unmatched,
              plan.append.length,
            ),
            style: type.labelLarge,
          ),
          const SizedBox(height: Space.sm),
          Text(s.migrationDetails, style: type.bodySmall),
          const SizedBox(height: Space.sm),
          Text(s.migrationUndo, style: type.labelLarge),
          Text(s.migrationUndoDetail, style: type.bodySmall),
          if (plan.matched == 0) ...[
            const SizedBox(height: Space.sm),
            Text(
              SourceIssue.migrationMatch.label(s),
              style: type.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _pager(AppStrings s) {
    final enabled = !widget.busy && !_pending;
    return Row(
      children: [
        IconButton(
          tooltip: s.migrationPickerPrevious,
          onPressed: enabled && _first > 0
              ? () => _change(first: _first - _size, navigate: true)
              : null,
          icon: const Icon(Icons.chevron_left_rounded),
        ),
        Expanded(
          child: Semantics(
            liveRegion: true,
            child: Text(
              _pending
                  ? s.loading
                  : _total == 0
                  ? s.noMatchesFound
                  : s.bookFlowMigrationRange(
                      _first + 1,
                      _first + _page.length,
                      _total,
                    ),
              textAlign: TextAlign.center,
            ),
          ),
        ),
        IconButton(
          tooltip: s.nextPage,
          onPressed: enabled && _first + _page.length < _total
              ? () => _change(first: _first + _size, navigate: true)
              : null,
          icon: const Icon(Icons.chevron_right_rounded),
        ),
      ],
    );
  }

  Widget _tools(AppStrings s) => Padding(
    key: _controls,
    padding: const EdgeInsets.symmetric(horizontal: Space.lg),
    child: Column(
      children: [
        TextField(
          enabled: !widget.busy,
          controller: _query,
          textInputAction: TextInputAction.search,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          onChanged: (_) => _change(typing: true),
          onSubmitted: (_) => _change(),
          decoration: InputDecoration(
            labelText: _filter == _ReviewFilter.appended
                ? s.searchChapters
                : s.bookFlowMigrationSearch,
            suffixIcon: _query.text.isEmpty
                ? null
                : IconButton(
                    tooltip: s.clearSearch,
                    onPressed: () {
                      _query.clear();
                      _change();
                    },
                    icon: const Icon(Icons.clear_rounded),
                  ),
          ),
        ),
        Row(
          children: [
            Expanded(
              child: PopupMenuButton<_ReviewFilter>(
                enabled: !widget.busy,
                tooltip: s.filter,
                initialValue: _filter,
                onSelected: (filter) {
                  if (!mounted || widget.busy || filter == _filter) return;
                  _filter = filter;
                  _change();
                },
                itemBuilder: (_) => [
                  for (final option in _ReviewFilter.values)
                    PopupMenuItem(value: option, child: Text(option.label(s))),
                ],
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: Space.target),
                  child: Row(
                    children: [
                      const Icon(Icons.filter_list_rounded),
                      const SizedBox(width: Space.sm),
                      Expanded(child: Text(_filter.label(s))),
                    ],
                  ),
                ),
              ),
            ),
            if (_filtered)
              IconButton(
                tooltip: s.clearFilters,
                onPressed: widget.busy ? null : clearFilters,
                icon: const Icon(Icons.filter_alt_off_rounded),
              ),
          ],
        ),
        _pager(s),
      ],
    ),
  );

  Widget _row(AppStrings s, int position) {
    final review = widget.review;
    if (_filter == _ReviewFilter.appended) {
      final index = review.plan.append[position];
      return ListTile(
        key: ValueKey(('append', index)),
        leading: const Icon(Icons.playlist_add_rounded),
        title: Text(
          s.healthChapterTitle(index + 1, review.details.chapters[index].title),
        ),
        subtitle: Text(s.bookFlowMigrationAppended),
      );
    }
    final row = review.plan.rows[position];
    final target = row.targetIndex;
    final details = [
      if (row.index == widget.book.chapter) s.currentChapter,
      if (row.available) s.offline,
      if (row.wasRead) s.read,
      if (row.bookmarked) s.bookmarked,
      if (row.notes > 0) s.migrationNotes(row.notes),
    ];
    return ListTile(
      key: ValueKey(row.index),
      title: Text(s.healthChapterTitle(row.index + 1, row.title)),
      subtitle: Text(
        [
          _status(row).label(s),
          if (target != null)
            s.migrationMatched(
              s.healthChapterTitle(
                target + 1,
                review.details.chapters[target].title,
              ),
            ),
          if (details.isNotEmpty) details.join(' · '),
        ].join('\n'),
      ),
      trailing: Icon(target == null ? Icons.link_off : Icons.link),
      onTap: widget.busy
          ? null
          : () {
              if (!_pending &&
                  !widget.busy &&
                  identical(review.plan.rows, widget.review.plan.rows)) {
                widget.onChoose(row);
              }
            },
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final count = _pending ? 0 : _page.length;
    final footer = _total > _size && !_pending;
    return ListView.builder(
      controller: _scroll,
      itemCount: 2 + count + (footer ? 1 : 0),
      itemBuilder: (context, i) {
        if (i == 0) return _overview(s, Theme.of(context).textTheme);
        if (i == 1) return _tools(s);
        if (i == count + 2) return _pager(s);
        return _row(s, _page[i - 2]);
      },
    );
  }
}
