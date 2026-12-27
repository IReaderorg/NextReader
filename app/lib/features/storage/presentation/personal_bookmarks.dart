part of 'personal_panel.dart';

const _bookmarkPageSize = 100;
typedef _BookmarkAnswer = ({int offset, List<int> keep, List<int> remove});

extension _PersonalBookmarks on _PersonalSyncPanelState {
  Future<void> _compareBookmarks(PersonalSyncState state) async {
    final Object? store = _store;
    if (!_enabled ||
        store is! BookmarkReviewStore ||
        _reviewDialog != null ||
        !_connected(state) ||
        !state.content.chapters) {
      return;
    }
    if (_setupKey.currentState?._dirty == true) {
      notify(context, context.l10n.libraryCareProjectDraft);
      return;
    }
    final epoch = _epoch;
    final config = widget.config.revision;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final settings = ReadingScope.maybeOf(context);
    final page = ModalRoute.of(context);
    bool valid() =>
        mounted &&
        epoch == _epoch &&
        _foreground &&
        !_hidden &&
        config == widget.config.revision &&
        identical(store, _store) &&
        page?.isActive == true &&
        identical(settings, ReadingScope.maybeOf(context)) &&
        identical(security, SecurityScope.maybeOf(context)) &&
        security?.coverSession == session &&
        !personalSyncHidden(context) &&
        _selectionDraft == null &&
        _setupKey.currentState?._dirty != true &&
        _reviewed(state) &&
        state.pending == _state?.pending &&
        state.bookmarkConflicts == _state?.bookmarkConflicts;
    bool current() => valid() && page?.isCurrent == true;
    if (!current()) return;

    void watch() {
      if (mounted &&
          epoch == _epoch &&
          (security?.coverSession != session ||
              security?.sealed == true ||
              security?.session.adultLocked == true ||
              settings?.incognito == true)) {
        _cancel();
      }
    }

    void track(ModalRoute<dynamic> route) {
      // An outgoing page can rebuild during the next page's transition.
      // It must never take ownership of the new review's cancellation.
      if (valid()) {
        if (route.isCurrent) _reviewDialog = route;
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (route.isActive) route.navigator?.removeRoute(route);
        });
      }
    }

    final privacy = Listenable.merge([security, settings])..addListener(watch);
    try {
      final s = context.l10n;
      final address = state.destination;
      final destination = [
        _title(s, state.provider),
        if (state.provider == PersonalProvider.supabase && state.sharedSignIn)
          s.recoverySharedAccount,
        '\u2066$address\u2069',
      ].join('\n');
      final approved = await confirmReaderAction(
        context,
        s.personalBookmarks,
        [destination, s.personalBookmarksFetch].join('\n\n'),
        action: s.personalRecoveryPreview,
        onRoute: track,
      );
      _reviewDialog = null;
      if (!approved || !mounted || !current() || !_enabled) return;
      await _act((syncStore) async {
        _bookmarkTransfer = true;
        var offset = 0;
        String? previewId;
        int? total;
        while (current()) {
          if (!await _checkReview(
                syncStore,
                state,
                current,
                'reviewBookmarks',
              ) ||
              !current()) {
            return null;
          }
          final review = await store.reviewBookmarks(state, offset: offset);
          if (!mounted || !current()) return null;
          if (review == null) {
            notify(context, context.l10n.personalBookmarksUnavailable);
            return null;
          }
          previewId ??= review.previewId;
          total ??= review.total;
          if (review.previewId != previewId ||
              review.total != total ||
              offset > total ||
              offset != 0 && offset == total ||
              review.choices.length !=
                  (total - offset).clamp(0, _bookmarkPageSize)) {
            throw const PersonalFailure(
              PersonalIssue.changed,
              'reviewBookmarks',
            );
          }
          if (total == 0) {
            notify(context, context.l10n.personalBookmarksMatch);
            return null;
          }
          // Keep the reviewed page immutable. Never carry a decision across
          // a page boundary or derive an ID from a title or a chapter number.
          final rows = List<BookmarkDifference>.unmodifiable(review.choices);
          for (var i = 0; i < rows.length; i++) {
            final row = rows[i];
            if (review.previewId.isEmpty ||
                row.slot != offset + i ||
                row.number < 1 ||
                row.local == row.remote) {
              throw const PersonalFailure(
                PersonalIssue.changed,
                'reviewBookmarks',
              );
            }
          }
          final _BookmarkAnswer? answer;
          final pageOffset = offset;
          _reviewingBooks = true;
          try {
            answer = await showDialog<_BookmarkAnswer>(
              context: context,
              barrierDismissible: false,
              builder: (context) {
                track(ModalRoute.of(context)!);
                if (!valid() || pageOffset != offset) {
                  return const SizedBox.shrink();
                }
                return Dialog.fullscreen(
                  child: _BookmarkChoices(
                    key: ObjectKey(rows),
                    rows: rows,
                    total: review.total,
                    destination: destination,
                    valid: () => pageOffset == offset && valid(),
                  ),
                );
              },
            );
          } finally {
            _reviewingBooks = false;
            _reviewDialog = null;
          }
          if (!mounted || answer == null || !current()) return null;
          if (answer.offset != offset) {
            if (answer.keep.isNotEmpty ||
                answer.remove.isNotEmpty ||
                (answer.offset - offset).abs() != _bookmarkPageSize ||
                answer.offset < 0 ||
                answer.offset >= total) {
              return null;
            }
            offset = answer.offset;
            continue;
          }
          if (answer.keep.isEmpty && answer.remove.isEmpty) return null;
          if (!await _checkReview(
                syncStore,
                state,
                current,
                'resolveBookmarks',
              ) ||
              !current()) {
            return null;
          }
          if (!listEquals(rows, review.choices)) {
            throw const PersonalFailure(
              PersonalIssue.changed,
              'resolveBookmarks',
            );
          }
          return store.resolveBookmarks(
            state,
            previewId: review.previewId,
            keep: answer.keep,
            remove: answer.remove,
          );
        }
        return null;
      }, transfer: true);
    } finally {
      privacy.removeListener(watch);
    }
  }
}

class _BookmarkChoices extends StatefulWidget {
  const _BookmarkChoices({
    super.key,
    required this.rows,
    required this.total,
    required this.destination,
    required this.valid,
  });

  final List<BookmarkDifference> rows;
  final int total;
  final String destination;
  final bool Function() valid;

  @override
  State<_BookmarkChoices> createState() => _BookmarkChoicesState();
}

class _BookmarkChoicesState extends State<_BookmarkChoices> {
  final _decisions = <int, bool>{};
  List<BookmarkDifference>? _review;
  bool _finished = false;
  int get _offset => widget.rows.first.slot;
  bool get _active =>
      mounted &&
      !_finished &&
      widget.valid() &&
      ModalRoute.isCurrentOf(context) == true &&
      !personalSyncHidden(context);

  void _page(int offset) {
    if (!_active ||
        _review != null ||
        _decisions.isNotEmpty ||
        offset < 0 ||
        offset >= widget.total) {
      return;
    }
    _finished = true;
    Navigator.pop<_BookmarkAnswer>(context, (
      offset: offset,
      keep: const <int>[],
      remove: const <int>[],
    ));
  }

  void _preview() {
    if (!_active || _review != null || _decisions.isEmpty) return;
    setState(() {
      _review = List.unmodifiable(
        widget.rows.where((row) => _decisions.containsKey(row.slot)),
      );
    });
  }

  void _apply(List<BookmarkDifference> reviewed) {
    if (!_active ||
        !identical(reviewed, _review) ||
        reviewed.isEmpty ||
        reviewed.length != _decisions.length ||
        reviewed.length > _bookmarkPageSize) {
      return;
    }
    final keep = <int>[];
    final remove = <int>[];
    for (final row in reviewed) {
      final decision = _decisions[row.slot];
      if (decision == null) return;
      (decision ? keep : remove).add(row.slot);
    }
    _finished = true;
    Navigator.pop<_BookmarkAnswer>(context, (
      offset: _offset,
      keep: List.unmodifiable(keep),
      remove: List.unmodifiable(remove),
    ));
  }

  void _edit() {
    if (_active) setState(() => _review = null);
  }

  void _cancel() {
    if (_finished || ModalRoute.isCurrentOf(context) != true) return;
    _finished = true;
    Navigator.pop(context);
  }

  Widget _row(AppStrings s, BookmarkDifference item) {
    final chosen = _decisions[item.slot];
    Widget option(bool keep, String label) => ChoiceChip(
      selected: chosen == keep,
      label: Text(label),
      onSelected: (select) {
        if (!_active || _review != null || chosen != _decisions[item.slot]) {
          return;
        }
        setState(() {
          if (select) {
            _decisions[item.slot] = keep;
          } else {
            _decisions.remove(item.slot);
          }
        });
      },
    );
    return Padding(
      key: ValueKey(item.slot),
      padding: const EdgeInsets.symmetric(
        horizontal: Space.md,
        vertical: Space.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(item.book, style: Theme.of(context).textTheme.titleMedium),
          Text(s.bookOrdinal(s.formatNumber(item.number))),
          if (item.chapter.isNotEmpty) Text(item.chapter),
          Text(item.local ? s.personalBookmarkHere : s.personalBookmarkThere),
          if (_review != null)
            Text(
              chosen == true
                  ? s.personalBookmarkKeep
                  : s.personalBookmarkRemove,
              style: Theme.of(context).textTheme.titleSmall,
            )
          else
            Wrap(
              spacing: Space.sm,
              children: [
                option(true, s.personalBookmarkKeep),
                option(false, s.personalBookmarkRemove),
              ],
            ),
          const Divider(),
        ],
      ),
    );
  }

  Widget _actions(AppStrings s, List<BookmarkDifference>? review) {
    final keep = _decisions.values.where((value) => value).length;
    final next = _offset + _bookmarkPageSize;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: Space.md,
        vertical: Space.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              s.personalBookmarksCounts(keep, _decisions.length - keep),
            ),
          ),
          Wrap(
            spacing: Space.sm,
            alignment: WrapAlignment.end,
            children: [
              if (review == null && widget.total > _bookmarkPageSize) ...[
                IconButton(
                  tooltip: s.imageReaderPrevious,
                  onPressed: _decisions.isEmpty && _offset > 0
                      ? () => _page(_offset - _bookmarkPageSize)
                      : null,
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
                IconButton(
                  tooltip: s.nextPage,
                  onPressed: _decisions.isEmpty && next < widget.total
                      ? () => _page(next)
                      : null,
                  icon: const Icon(Icons.chevron_right_rounded),
                ),
              ],
              TextButton(onPressed: _cancel, child: Text(s.cancel)),
              if (review != null)
                TextButton(onPressed: _edit, child: Text(s.edit)),
              FilledButton(
                onPressed: _decisions.isEmpty
                    ? null
                    : review == null
                    ? _preview
                    : () => _apply(review),
                child: Text(
                  review == null ? s.personalBookmarksReview : s.apply,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    if (personalSyncHidden(context) || !widget.valid()) {
      return SafeArea(
        child: Center(
          child: TextButton(onPressed: _cancel, child: Text(s.cancel)),
        ),
      );
    }
    final review = _review;
    final rows = review ?? widget.rows;
    return PopScope<_BookmarkAnswer>(
      canPop: review == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && review != null) _edit();
      },
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: Space.rail),
              child: LayoutBuilder(
                builder: (context, box) => Column(
                  children: [
                    Expanded(
                      child: ListView.builder(
                        key: ObjectKey(rows),
                        itemCount: rows.length + 1,
                        itemBuilder: (_, index) {
                          if (index > 0) return _row(s, rows[index - 1]);
                          return Padding(
                            padding: const EdgeInsets.all(Space.md),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Semantics(
                                  header: true,
                                  child: Text(
                                    review == null
                                        ? s.personalBookmarks
                                        : s.personalBookmarksReview,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleLarge,
                                  ),
                                ),
                                Text(widget.destination),
                                const SizedBox(height: Space.md),
                                if (review == null) ...[
                                  Text(
                                    s.personalBookmarksRange(
                                      _offset + 1,
                                      _offset + rows.length,
                                      widget.total,
                                    ),
                                  ),
                                  Text(s.personalBookmarksChoose),
                                ] else
                                  Text(s.personalBookmarksApplyHint),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                    const Divider(height: 1),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: box.maxHeight * .42,
                      ),
                      child: SingleChildScrollView(
                        primary: false,
                        child: _actions(s, review),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
