part of 'migration_dialog.dart';

class _MatchPicker extends StatefulWidget {
  const _MatchPicker(this.review, this.row);

  final MigrationReview review;
  final MigrationRow row;

  @override
  State<_MatchPicker> createState() => _MatchPickerState();
}

class _MatchPickerState extends State<_MatchPicker> {
  final _query = TextEditingController();
  final _scroll = ScrollController();
  Timer? _typing;
  List<int>? _matches;
  String _term = '';
  bool _closing = false;

  // The sheet belongs to one immutable review. Only explicit assignments
  // reserve targets. The engine can reconsider an automatic match.
  late final _reserved = <int, int>{
    for (final entry in widget.review.choices.entries)
      if (entry.key != widget.row.index && entry.value != null)
        entry.value!: entry.key,
  };
  late final _automatic = <int, int>{
    for (final row in widget.review.plan.rows)
      if (row.index != widget.row.index &&
          row.targetIndex != null &&
          !widget.review.choices.containsKey(row.index))
        row.targetIndex!: row.index,
  };

  @override
  void dispose() {
    _typing?.cancel();
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _search(String input, {bool immediate = false}) {
    _typing?.cancel();
    final search = ChapterSearch(input);
    final chapters = widget.review.details.chapters;
    if (_scroll.hasClients) _scroll.jumpTo(0);

    void apply() {
      if (!mounted || _closing || _query.text.trim() != search.term) return;
      final ordinal = search.number;
      final pattern = search.pattern;
      // No index list for an unfiltered book, and no title scan for #123.
      final matches = search.term.isEmpty
          ? null
          : pattern == null
          ? <int>[
              if (ordinal != null && ordinal <= chapters.length) ordinal - 1,
            ]
          : [
              for (var i = 0; i < chapters.length; i++)
                if (i + 1 == ordinal || pattern.hasMatch(chapters[i].title)) i,
            ];
      setState(() {
        _term = search.term;
        _matches = matches;
      });
    }

    if (!immediate &&
        search.pattern != null &&
        ChapterSearch.defer(chapters.length, search.term)) {
      setState(() {});
      _typing = Timer(ChapterSearch.delay, apply);
    } else {
      apply();
    }
  }

  void _choose(int choice, String displayedTerm) {
    if (_closing ||
        ModalRoute.isCurrentOf(context) != true ||
        displayedTerm != _term ||
        _query.text.trim() != displayedTerm ||
        _reserved.containsKey(choice)) {
      return;
    }
    _closing = true;
    Navigator.pop(context, choice);
  }

  Widget _choices(BuildContext context, String term) {
    final s = context.l10n;
    final review = widget.review;
    final row = widget.row;
    final target = row.targetIndex;
    final manual = review.choices.containsKey(row.index);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.lg),
          child: Text(
            s.bookFlowCurrentEdition,
            style: Theme.of(context).textTheme.labelLarge,
          ),
        ),
        ListTile(
          title: Text(s.healthChapterTitle(row.index + 1, row.title)),
          subtitle: Text(
            target == null
                ? s.migrationUnmatched
                : s.migrationMatched(
                    s.healthChapterTitle(
                      target + 1,
                      review.details.chapters[target].title,
                    ),
                  ),
          ),
          trailing: target == null
              ? null
              : IconButton(
                  tooltip: s.bookFlowJump,
                  icon: const Icon(Icons.my_location_rounded),
                  onPressed: () {
                    _query.text = '#${target + 1}';
                    _search(_query.text, immediate: true);
                  },
                ),
        ),
        ListTile(
          leading: const Icon(Icons.auto_fix_high),
          selected: !manual,
          trailing: !manual ? const Icon(Icons.check_rounded) : null,
          title: Text(s.migrationAutomatic),
          onTap: () => _choose(-2, term),
        ),
        ListTile(
          leading: const Icon(Icons.link_off),
          selected: manual && target == null,
          trailing: manual && target == null
              ? const Icon(Icons.check_rounded)
              : null,
          title: Text(s.migrationKeep),
          onTap: () => _choose(-1, term),
        ),
        const Divider(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final review = widget.review;
    final chapters = review.details.chapters;
    final visible = _matches;
    final count = visible?.length ?? chapters.length;
    final term = _term;
    final pending = _query.text.trim() != term;
    final manual = review.choices.containsKey(widget.row.index);
    return CustomScrollView(
      controller: _scroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        PinnedHeaderSliver(
          child: Material(
            color:
                Theme.of(context).bottomSheetTheme.modalBackgroundColor ??
                Theme.of(context).colorScheme.surfaceContainerLow,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.lg,
                Space.sm,
                Space.lg,
                Space.sm,
              ),
              child: TextField(
                controller: _query,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  labelText: s.searchChapters,
                  hintText: s.bookFlowChapterSearchHint,
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _query.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: s.clearSearch,
                          icon: const Icon(Icons.clear_rounded),
                          onPressed: () {
                            _query.clear();
                            _search('');
                          },
                        ),
                ),
                onChanged: _search,
                onSubmitted: (value) => _search(value, immediate: true),
              ),
            ),
          ),
        ),
        if (pending)
          const SliverToBoxAdapter(child: LinearProgressIndicator())
        else ...[
          if (term.isEmpty) SliverToBoxAdapter(child: _choices(context, term)),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (term.isNotEmpty) ...[
                    Text(
                      s.bookFlowCurrentEdition,
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                    Text(
                      s.healthChapterTitle(
                        widget.row.index + 1,
                        widget.row.title,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: Space.sm),
                  ],
                  Text(
                    s.bookFlowTargetEdition,
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                  Text(review.details.book.title),
                  Text(review.source.name),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      count == 0
                          ? s.noResultsFound
                          : s.bookFlowVisibleCount(count, chapters.length),
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverList.builder(
            itemCount: count,
            itemBuilder: (context, position) {
              final index = visible?[position] ?? position;
              final owner = _reserved[index];
              final automatic = _automatic[index];
              final current = index == widget.row.targetIndex;
              final detail = owner != null
                  ? s.bookFlowManualTarget(owner + 1)
                  : automatic != null
                  ? s.bookFlowAutomaticTarget(automatic + 1)
                  : current
                  ? manual
                        ? s.bookFlowManualMatch
                        : s.migrationAutomatic
                  : null;
              return ListTile(
                key: ValueKey(index),
                enabled: owner == null,
                selected: current && manual,
                title: Text(
                  s.healthChapterTitle(index + 1, chapters[index].title),
                ),
                subtitle: detail == null ? null : Text(detail),
                trailing: current
                    ? const Icon(Icons.link_rounded)
                    : owner != null
                    ? const Icon(Icons.lock_outline_rounded)
                    : null,
                onTap: owner == null ? () => _choose(index, term) : null,
              );
            },
          ),
        ],
        const SliverToBoxAdapter(child: SizedBox(height: Space.lg)),
      ],
    );
  }
}
