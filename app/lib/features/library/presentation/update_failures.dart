part of 'activity_page.dart';

typedef _ProblemChoice = ({RefreshProblem? book, List<RefreshProblem> retry});

/// Owned by one review of the same ordered failure snapshot. Keep no
/// controller or book data alive while book details are open.
final class _ProblemDraft {
  final selected = <int>{};
  SourceIssue? reason;
  bool retryableOnly = false;
  double offset = 0;
}

/// Keep the reviewed records intact. The activity filter and the current
/// chapter window do not describe the scope of the last library refresh.
class _ProblemReview extends StatefulWidget {
  const _ProblemReview({
    required this.draft,
    required this.problems,
    required this.total,
    required this.canOpen,
    required this.canRetry,
  });

  final _ProblemDraft draft;
  final List<RefreshProblem> problems;
  final int total;
  final bool canOpen, canRetry;

  @override
  State<_ProblemReview> createState() => _ProblemReviewState();
}

class _ProblemReviewState extends State<_ProblemReview> {
  Set<int> get _selected => widget.draft.selected;
  late final ScrollController _scroll;
  late final _reasons = {for (final problem in widget.problems) problem.issue};
  late final _eligible = {
    for (final (index, problem) in widget.problems.indexed)
      if (widget.canRetry && problem.canRetry) index,
  };
  late List<int> _visible;
  late List<int> _retryable;

  @override
  void initState() {
    super.initState();
    _selected.retainAll(_eligible);
    _filter();
    _scroll = ScrollController(
      initialScrollOffset: widget.draft.offset,
      keepScrollOffset: false,
    );
  }

  // Keep selection and actions keyed to the original ordered snapshot.
  void _filter() {
    final draft = widget.draft;
    _visible = [
      for (final (index, problem) in widget.problems.indexed)
        if ((draft.reason == null || draft.reason == problem.issue) &&
            (!draft.retryableOnly || _eligible.contains(index)))
          index,
    ];
    _retryable = _visible.where(_eligible.contains).toList(growable: false);
  }

  void _changeFilter(SourceIssue? reason, bool retryableOnly) {
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      widget.draft
        ..reason = reason
        ..retryableOnly = retryableOnly
        ..offset = 0;
      _filter();
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _finish(_ProblemChoice choice) {
    if (ModalRoute.isCurrentOf(context) != true) return;
    if (choice.book != null && _scroll.hasClients) {
      final position = _scroll.position;
      if (position.hasContentDimensions) {
        widget.draft.offset = position.pixels
            .clamp(position.minScrollExtent, position.maxScrollExtent)
            .toDouble();
      }
    }
    Navigator.pop(context, choice);
  }

  Widget _row(BuildContext context, int index) {
    final s = context.l10n;
    final problem = widget.problems[index];
    final title = s.bookFlowLibraryBook(problem.bookId, problem.title);
    final retry = widget.canRetry && problem.canRetry;
    final visible = _visible;
    void toggle() {
      if (!identical(visible, _visible) ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      setState(() {
        if (!_selected.add(index)) _selected.remove(index);
      });
    }

    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      subtitle: Text(problem.issue.label(s)),
      leading: retry
          ? Checkbox(
              value: _selected.contains(index),
              semanticLabel: s.bookFlowRetryBook(problem.title),
              onChanged: (_) => toggle(),
            )
          : null,
      onTap: retry ? toggle : null,
      trailing: widget.canOpen
          ? IconButton(
              tooltip: s.bookFlowOpenDetails(problem.title),
              icon: const Icon(Icons.menu_book_outlined),
              onPressed: () {
                if (identical(visible, _visible)) {
                  _finish((book: problem, retry: const []));
                }
              },
            )
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final draft = widget.draft;
    final filtered = draft.reason != null || draft.retryableOnly;
    final visible = _visible;
    final retryable = _retryable;
    final chosen = retryable.where(_selected.contains).toList(growable: false);
    final hidden = _selected.length - chosen.length;
    final all = chosen.length == retryable.length;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: ListView.builder(
            controller: _scroll,
            primary: false,
            padding: Space.sheet,
            shrinkWrap: true,
            itemCount: visible.length + 1,
            itemBuilder: (context, index) {
              if (index > 0) return _row(context, visible[index - 1]);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      s.shelfTransferFailures(widget.total),
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  if (_reasons.length > 1)
                    DropdownButton<SourceIssue?>(
                      isExpanded: true,
                      itemHeight: null,
                      value: draft.reason,
                      hint: Text(s.bookFlowAllFailureReasons),
                      items: [
                        DropdownMenuItem(
                          value: null,
                          child: Text(s.bookFlowAllFailureReasons),
                        ),
                        for (final issue in _reasons)
                          DropdownMenuItem(
                            value: issue,
                            child: Text(issue.label(s)),
                          ),
                      ],
                      onChanged: (reason) =>
                          _changeFilter(reason, draft.retryableOnly),
                    ),
                  if (_eligible.isNotEmpty &&
                      _eligible.length < widget.problems.length)
                    FilterChip(
                      label: Text(s.bookFlowRetryableOnly),
                      selected: draft.retryableOnly,
                      onSelected: (value) => _changeFilter(draft.reason, value),
                    ),
                  if (filtered) ...[
                    const SizedBox(height: Space.sm),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        s.bookFlowVisibleFailures(
                          visible.length,
                          widget.problems.length,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => _changeFilter(null, false),
                      child: Text(s.clearFilters),
                    ),
                  ] else if (widget.problems.length < widget.total) ...[
                    const SizedBox(height: Space.sm),
                    Text(
                      s.bookFlowFailuresShown(
                        widget.problems.length,
                        widget.total,
                      ),
                    ),
                  ],
                  if (retryable.isNotEmpty)
                    TextButton.icon(
                      icon: Icon(
                        all ? Icons.deselect_rounded : Icons.select_all_rounded,
                      ),
                      label: Text(
                        all
                            ? filtered
                                  ? s.bookFlowDeselectVisible
                                  : s.deselectAll
                            : s.bookFlowSelectRetryable(retryable.length),
                      ),
                      onPressed: () {
                        if (!identical(visible, _visible) ||
                            ModalRoute.isCurrentOf(context) != true) {
                          return;
                        }
                        setState(() {
                          if (all) {
                            _selected.removeAll(retryable);
                          } else {
                            _selected.addAll(retryable);
                          }
                        });
                      },
                    ),
                ],
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: Space.lg,
            vertical: Space.sm,
          ),
          child: Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Space.sm,
            children: [
              if (hidden > 0)
                TextButton(
                  onPressed: () => _changeFilter(null, false),
                  child: Text(s.bookFlowShowHiddenRetries(hidden)),
                ),
              TextButton(
                onPressed: () => Navigator.maybePop(context),
                child: Text(s.close),
              ),
              if (retryable.isNotEmpty)
                FilledButton(
                  onPressed: chosen.isEmpty
                      ? null
                      : () {
                          if (!identical(visible, _visible) ||
                              !chosen.every(_selected.contains)) {
                            return;
                          }
                          _finish((
                            book: null,
                            retry: List<RefreshProblem>.unmodifiable([
                              for (final index in chosen)
                                widget.problems[index],
                            ]),
                          ));
                        },
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      hidden > 0
                          ? s.bookFlowRetryVisible(chosen.length)
                          : s.bookFlowRetrySelected(chosen.length),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
