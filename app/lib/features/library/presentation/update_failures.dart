part of 'activity_page.dart';

typedef _ProblemChoice = ({RefreshProblem? book, List<RefreshProblem> retry});

/// Owned by one review of the same ordered failure snapshot. Keep no
/// controller or book data alive while book details are open.
final class _ProblemDraft {
  final selected = <int>{};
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
  late final _eligible = [
    for (final (index, problem) in widget.problems.indexed)
      if (widget.canRetry && problem.canRetry) index,
  ];

  @override
  void initState() {
    super.initState();
    _selected.retainAll(_eligible);
    _scroll = ScrollController(
      initialScrollOffset: widget.draft.offset,
      keepScrollOffset: false,
    );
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
    void toggle() => setState(() {
      if (!_selected.add(index)) _selected.remove(index);
    });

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
              onPressed: () => _finish((book: problem, retry: const [])),
            )
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final all = _selected.length == _eligible.length;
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
            itemCount: widget.problems.length + 1,
            itemBuilder: (context, index) {
              if (index > 0) return _row(context, index - 1);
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
                  if (widget.problems.length < widget.total) ...[
                    const SizedBox(height: Space.sm),
                    Text(s.bookFlowFailuresShown(widget.problems.length, widget.total)),
                  ],
                  if (_eligible.isNotEmpty)
                    TextButton.icon(
                      icon: Icon(all ? Icons.deselect_rounded : Icons.select_all_rounded),
                      label: Text(all ? s.deselectAll : s.bookFlowSelectRetryable(_eligible.length)),
                      onPressed: () => setState(() {
                        if (all) {
                          _selected.clear();
                        } else {
                          _selected.addAll(_eligible);
                        }
                      }),
                    ),
                ],
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.sm),
          child: Wrap(
            alignment: WrapAlignment.end,
            spacing: Space.sm,
            children: [
              TextButton(
                onPressed: () => Navigator.maybePop(context),
                child: Text(s.close),
              ),
              if (_eligible.isNotEmpty)
                FilledButton(
                  onPressed: _selected.isEmpty ? null : () => _finish((
                    book: null,
                    retry: List<RefreshProblem>.unmodifiable([
                      for (final index in _eligible)
                        if (_selected.contains(index)) widget.problems[index],
                    ]),
                  )),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(s.bookFlowRetrySelected(_selected.length)),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
