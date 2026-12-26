part of 'provider_links_page.dart';

String _recoveryIssue(AppStrings s, ProviderLinkIssue issue) => switch (issue) {
  ProviderLinkIssue.invalid => s.providerRecoverUnavailable,
  ProviderLinkIssue.limit => s.providerRecoverLimit,
  ProviderLinkIssue.stale => s.providerRecoverStale,
  ProviderLinkIssue.damaged => s.providerDamaged,
  ProviderLinkIssue.unavailable => s.providerFailed,
};

String _recoveryReason(AppStrings s, String reason) => switch (reason) {
  'url' => s.providerRecoverUrl,
  'title' => s.providerRecoverTitle,
  'manual' => s.providerRecoverManual,
  'ambiguous' => s.providerRecoverAmbiguous,
  'skipped' => s.providerRecoverSkipped,
  'protected' => s.providerRecoverProtected,
  'unavailable' => s.providerRecoverMissing,
  _ => s.migrationUnmatched,
};

class _ProviderRecoveryPage extends StatefulWidget {
  const _ProviderRecoveryPage({
    required this.owner,
    required this.edition,
    required this.providerBookId,
    required this.repository,
  });

  final ProviderLinksPage owner;
  final ProviderEdition edition;
  final int providerBookId;
  final ProviderRecoveryRepository repository;

  @override
  State<_ProviderRecoveryPage> createState() => _ProviderRecoveryPageState();
}

// Keep only edited pairs when paging. A receipt is never reused on return.
typedef _RecoveryDraft = ({
  String edition,
  Map<int, int?> choices,
  Set<int> selected,
  Map<int, (MigrationRow, String?)> pairs,
  String query,
});

class _ProviderRecoveryPageState extends State<_ProviderRecoveryPage> {
  int _start = 0;
  final _previous = <int>[];
  final _drafts = <int, _RecoveryDraft>{};
  final _query = TextEditingController();
  var _search = ChapterSearch('');
  Map<int, int?> _choices = const {};
  final _selected = <int>{};
  ProviderRecoveryPlan? _plan;
  List<ChapterInfo> _chapters = const [];
  ProviderLinkIssue? _error;
  bool _busy = false;
  bool _committing = false;
  SecurityController? _security;
  int? _session;
  bool _initialized = false;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  bool get _dirty => _choices.isNotEmpty || _selected.isNotEmpty;

  void _remember() {
    final plan = _plan;
    if (plan == null || !_dirty) return;
    _drafts[_start] = (
      edition: plan.providerTitle,
      choices: _choices,
      selected: Set.of(_selected),
      pairs: {
        for (final row in plan.rows)
          if (_selected.contains(row.index) || _choices.containsKey(row.index))
            row.index: (
              row,
              row.targetIndex == null
                  ? null
                  : _chapters[row.targetIndex!].title,
            ),
      },
      query: _query.text,
    );
  }

  Future<void> _visit(int start) async {
    if (_busy || !_current || ModalRoute.isCurrentOf(context) != true) return;
    _remember();
    if (start > _start) {
      _previous.add(_start);
    } else {
      _previous.removeWhere((value) => value >= start);
    }
    final draft = _drafts[start];
    _query.text = draft?.query ?? '';
    _search = ChapterSearch(_query.text);
    await _preview(start, draft?.choices ?? const {});
  }

  Future<bool> _discard({bool leaving = false}) async {
    final s = context.l10n;
    return await confirmReaderAction(
          context,
          s.providerDiscard,
          leaving ? s.bookFlowDiscardRecovery : s.providerRecoverStale,
          action: s.bookFlowDiscardDraft,
        ) &&
        mounted &&
        _current &&
        !_committing &&
        (leaving || !_busy) &&
        ModalRoute.isCurrentOf(context) == true;
  }

  Future<void> _leave() async {
    if (_committing || ModalRoute.isCurrentOf(context) != true) return;
    if (_current &&
        (_dirty || _drafts.isNotEmpty) &&
        !await _discard(leaving: true)) {
      return;
    }
    if (mounted) Navigator.pop(context);
  }

  Future<void> _retry() async {
    if (_busy || !_current) return;
    _remember();
    if ((_error == ProviderLinkIssue.stale ||
            _error == ProviderLinkIssue.invalid) &&
        _drafts.containsKey(_start)) {
      if (!await _discard()) return;
      _drafts.remove(_start);
      _choices = const {};
      _selected.clear();
      _plan = null;
    }
    await _preview(_start, _drafts[_start]?.choices ?? _choices);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      _preview(0, const {});
    }
  }

  bool get _current =>
      mounted &&
      identical(_security, SecurityScope.maybeOf(context)) &&
      _security?.sealed != true &&
      _session == _security?.coverSession;

  Future<void> _preview(int start, Map<int, int?> choices) async {
    if (_busy) return;
    final security = SecurityScope.maybeOf(context);
    if (security?.sealed == true) return;
    setState(() {
      _busy = true;
      _security = security;
      _session = security?.coverSession;
      _error = null;
      if (_start != start) {
        _start = start;
        _plan = null;
        _choices = const {};
        _selected.clear();
        _chapters = const [];
      }
    });
    try {
      final plan = await widget.repository.previewRecovery(
        bookId: widget.owner.book.id,
        editionKey: widget.edition.key,
        start: start,
        choices: choices,
      );
      if (!mounted || !_current) return;
      if (widget.providerBookId != plan.providerBookId) {
        throw const ProviderLinkFailure(ProviderLinkIssue.stale);
      }
      // Read local metadata only. Opening a chapter here could trigger a
      // download, bypassing the review and changing the proposed matches.
      final chapters = plan.rows.isEmpty
          ? const <ChapterInfo>[]
          : await _providerHeadings(plan.providerBookId);
      if (!mounted || !_current) return;
      for (final row in plan.rows) {
        final target = row.targetIndex;
        if (target != null &&
            (target < 0 ||
                target >= chapters.length ||
                !chapters[target].available)) {
          throw const ProviderLinkFailure(ProviderLinkIssue.stale);
        }
      }
      // Changing one choice can move other automatic matches. Keep checks
      // only for unchanged pairs on the same page of the same edition.
      final previous = _plan;
      final draft = _drafts[start];
      if (draft != null) {
        final rows = {for (final row in plan.rows) row.index: row};
        if (draft.edition != plan.providerTitle ||
            draft.pairs.entries.any((entry) {
              final (before, title) = entry.value;
              final target = before.targetIndex;
              return rows[entry.key] != before ||
                  (target != null && title != chapters[target].title);
            })) {
          throw const ProviderLinkFailure(ProviderLinkIssue.stale);
        }
        _selected
          ..clear()
          ..addAll(draft.selected);
        _drafts.remove(start);
      } else if (previous == null) {
        _selected.clear();
      } else {
        final prior = {for (final row in previous.rows) row.index: row};
        if (previous.providerTitle != plan.providerTitle ||
            previous.nextStart != plan.nextStart ||
            previous.rows.length != plan.rows.length ||
            plan.rows.any(
              (row) =>
                  prior[row.index]?.title != row.title ||
                  (row.targetIndex != null &&
                      (row.targetIndex! >= _chapters.length ||
                          _chapters[row.targetIndex!].title !=
                              chapters[row.targetIndex!].title)),
            )) {
          throw const ProviderLinkFailure(ProviderLinkIssue.stale);
        }
        final count = _selected.length;
        _selected.retainAll({
          for (final row in plan.rows)
            if (row == prior[row.index] && row.targetIndex != null) row.index,
        });
        if (count != _selected.length) {
          notify(context, context.l10n.bookFlowListChanged);
        }
      }
      _plan = plan;
      _choices = choices;
      _chapters = chapters;
    } catch (error) {
      if (!mounted || !_current) return;
      final issue = ProviderLinkFailure.reason(error);
      if (_plan != null &&
          _drafts[start] == null &&
          issue != ProviderLinkIssue.stale) {
        notify(context, _recoveryIssue(context.l10n, issue));
      } else {
        _error = issue;
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<List<ChapterInfo>> _providerHeadings(int id) async {
    final library = widget.owner.library;
    if (library is ReviewedChapters) {
      try {
        final catalog = await (library as ReviewedChapters).chapterCatalog(
          id,
          current: () => _current,
        );
        if (catalog != null) return catalog.rows;
      } on ChapterFlagsIssue catch (issue) {
        throw ProviderLinkFailure(
          issue == ChapterFlagsIssue.stale
              ? ProviderLinkIssue.stale
              : ProviderLinkIssue.unavailable,
        );
      }
    }
    if (!_current) throw const ProviderLinkFailure(ProviderLinkIssue.stale);
    return library.contents(id);
  }

  Future<void> _choose(MigrationRow row) async {
    if (_busy ||
        !_current ||
        row.reason == 'protected' ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final plan = _plan;
    final selected = await sheet<int>(
      context,
      _ProviderChapterPicker(
        row: row,
        chapters: _chapters,
        assigned: {
          for (final entry in _choices.entries)
            if (entry.key != row.index && entry.value != null) entry.value!,
        },
      ),
    );
    if (!mounted ||
        selected == null ||
        !_current ||
        _busy ||
        plan != _plan ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final choices = Map.of(_choices);
    if (selected == _ProviderChapterPicker.automatic) {
      if (!choices.containsKey(row.index)) return;
      choices.remove(row.index);
    } else {
      final value = selected == _ProviderChapterPicker.skip ? null : selected;
      if (choices.containsKey(row.index) && choices[row.index] == value) return;
      choices[row.index] = value;
    }
    await _preview(_start, choices);
  }

  // The local receipt covers a whole page. Exclude unchecked matches through
  // the existing preview operation, then compare the receipt with the review.
  Future<ProviderRecoveryPlan> _selectedPlan(
    ProviderRecoveryPlan plan,
    List<MigrationRow> selected,
  ) async {
    if (selected.length == plan.matched &&
        plan.rows.where((row) => row.targetIndex != null).length ==
            selected.length) {
      return plan;
    }
    final subset = await widget.repository.previewRecovery(
      bookId: widget.owner.book.id,
      editionKey: widget.edition.key,
      start: _start,
      choices: {
        ..._choices,
        for (final row in plan.rows)
          if (row.targetIndex != null && !_selected.contains(row.index))
            row.index: null,
      },
    );
    if (subset.providerBookId != plan.providerBookId ||
        subset.providerTitle != plan.providerTitle ||
        subset.nextStart != plan.nextStart ||
        subset.matched != selected.length ||
        !listEquals(
          subset.rows.where((row) => row.targetIndex != null).toList(),
          selected,
        )) {
      throw const ProviderLinkFailure(ProviderLinkIssue.stale);
    }
    // A fresh subset receipt can refer to a different edition at the same
    // indices. MigrationRow contains only the original chapter title.
    if (!mounted || !_current || ModalRoute.isCurrentOf(context) != true) {
      throw const ProviderLinkFailure(ProviderLinkIssue.stale);
    }
    final chapters = await _providerHeadings(subset.providerBookId);
    for (final row in selected) {
      final index = row.targetIndex!;
      if (index >= chapters.length ||
          !chapters[index].available ||
          chapters[index].title != _chapters[index].title) {
        throw const ProviderLinkFailure(ProviderLinkIssue.stale);
      }
    }
    return subset;
  }

  bool _visible(MigrationRow row) {
    if (_search.term.isEmpty || row.index + 1 == _search.number) return true;
    final pattern = _search.pattern;
    return pattern != null &&
        (pattern.hasMatch(row.title) ||
            (row.targetIndex != null &&
                pattern.hasMatch(_chapters[row.targetIndex!].title)));
  }

  void _clearSearch() => setState(() {
    _query.clear();
    _search = ChapterSearch('');
  });

  Future<void> _advance(
    ProviderRecoveryPlan plan, {
    required bool apply,
  }) async {
    if (_busy ||
        !_current ||
        plan != _plan ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    if (apply) {
      final selected = [
        for (final row in plan.rows)
          if (row.targetIndex != null &&
              row.reason != 'protected' &&
              _selected.contains(row.index) &&
              _visible(row))
            row,
      ];
      if (selected.isEmpty || selected.length != _selected.length) return;
      final ProviderRecoveryPlan reviewed;
      setState(() => _busy = true);
      try {
        reviewed = await _selectedPlan(plan, selected);
      } catch (error) {
        if (!mounted || !_current) return;
        final issue = ProviderLinkFailure.reason(error);
        if (issue == ProviderLinkIssue.limit) {
          notify(context, _recoveryIssue(context.l10n, issue));
        } else {
          setState(() {
            _error = issue;
          });
        }
        return;
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      if (!mounted ||
          !_current ||
          _plan != plan ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      final s = context.l10n;
      final approved = await confirmReaderAction(
        context,
        s.providerRecover,
        [
          s.bookFlowLibraryBook(widget.owner.book.id, widget.owner.book.title),
          s.bookFlowCopyFrom(
            s.bookFlowLibraryBook(plan.providerBookId, plan.providerTitle),
          ),
          s.providerRecoverCount(
            selected.length,
            plan.rows.length - selected.length,
          ),
          if (_choices.entries.any(
            (e) => e.value != null && !_selected.contains(e.key),
          ))
            s.bookFlowUncheckedRecovery,
          for (final row in selected)
            s.bookFlowChapterPair(
              row.index + 1,
              row.title,
              row.targetIndex! + 1,
              _chapters[row.targetIndex!].title,
            ),
          s.providerRecoverHint,
          s.providerRecoverMixed,
        ].join('\n\n'),
        action: s.apply,
      );
      if (!mounted ||
          !approved ||
          !_current ||
          _busy ||
          _plan != plan ||
          selected.length != _selected.length ||
          !selected.every(
            (row) => _selected.contains(row.index) && _visible(row),
          ) ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      setState(() {
        _busy = true;
        _committing = true;
      });
      final refresh = widget.owner.onRecovered;
      try {
        await reviewed.apply();
      } catch (error) {
        if (mounted) {
          setState(() {
            _error = ProviderLinkFailure.reason(error);
          });
        }
        return;
      } finally {
        if (mounted) {
          setState(() {
            _busy = false;
            _committing = false;
          });
        }
      }
      refresh?.call();
      if (!mounted || !_current) return;
      _choices = const {};
      _selected.clear();
      notify(context, context.l10n.providerRecoverDone(selected.length));
    }
    if (!mounted || !_current) return;
    final next = plan.nextStart;
    if (ModalRoute.isCurrentOf(context) != true) {
      if (apply) setState(() => _error = ProviderLinkIssue.stale);
    } else if (next != null) {
      await _visit(next);
    } else if (_drafts.isNotEmpty) {
      await _visit(_drafts.keys.first);
    } else {
      await _leave();
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final plan = _plan;
    final issue = _current ? _error : ProviderLinkIssue.stale;
    return PopScope<void>(
      canPop: !_committing && (!_current || (!_dirty && _drafts.isEmpty)),
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _leave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(s.providerRecover),
          actions: [
            if (_current && _previous.isNotEmpty)
              IconButton(
                tooltip: s.migrationPickerPrevious,
                icon: const Icon(Icons.chevron_left),
                onPressed: _busy ? null : () => _visit(_previous.last),
              ),
            if (issue == null && plan?.nextStart != null)
              IconButton(
                tooltip: s.nextPage,
                icon: const Icon(Icons.chevron_right),
                onPressed: _busy ? null : () => _visit(plan!.nextStart!),
              ),
          ],
        ),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: Space.rail),
              child: issue != null
                  ? EmptyPanel(
                      title: widget.edition.title,
                      message: [
                        _recoveryIssue(s, issue),
                        if (issue == ProviderLinkIssue.stale &&
                            widget.edition.localBookId == null)
                          s.providerRecoverUnavailable,
                      ].join('\n\n'),
                      action: FilledButton(
                        onPressed: _busy
                            ? null
                            : _current
                            ? _retry
                            : _leave,
                        child: Text(_current ? s.refresh : s.close),
                      ),
                    )
                  : plan == null
                  ? const Center(child: CircularProgressIndicator())
                  : _review(context, plan),
            ),
          ),
        ),
      ),
    );
  }

  Widget _review(BuildContext context, ProviderRecoveryPlan plan) {
    final s = context.l10n;
    final type = Theme.of(context).textTheme;
    final rows = _search.term.isEmpty
        ? plan.rows
        : plan.rows.where(_visible).toList();
    final eligible = {
      for (final row in rows)
        if (row.targetIndex != null && row.reason != 'protected') row.index,
    };
    final hidden = _selected.where((index) => !eligible.contains(index)).length;
    return Column(
      children: [
        if (_busy) const LinearProgressIndicator(),
        Expanded(
          child: ListView.builder(
            key: ValueKey(_start),
            padding: Space.sheet,
            itemCount: rows.length + 2,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      s.bookFlowLibraryBook(
                        widget.owner.book.id,
                        widget.owner.book.title,
                      ),
                      style: type.titleLarge,
                    ),
                    const SizedBox(height: Space.sm),
                    Text(
                      s.bookFlowCopyFrom(
                        s.bookFlowLibraryBook(
                          plan.providerBookId,
                          plan.providerTitle,
                        ),
                      ),
                      style: type.titleMedium,
                    ),
                    Text(_summary(s, widget.edition)),
                    const SizedBox(height: Space.md),
                    Text(
                      plan.rows.isEmpty
                          ? s.providerRecoverEmpty
                          : s.providerRecoverHint,
                    ),
                    if (plan.rows.isNotEmpty) ...[
                      const SizedBox(height: Space.sm),
                      Text(s.providerRecoverMixed, style: type.bodySmall),
                      const SizedBox(height: Space.md),
                      Text(
                        s.bookFlowRecoveryRange(
                          plan.rows.first.index + 1,
                          plan.rows.last.index + 1,
                        ),
                        style: type.titleMedium,
                      ),
                      TextField(
                        controller: _query,
                        enabled: !_busy,
                        decoration: InputDecoration(
                          labelText: s.bookFlowSearchBatch,
                          hintText: s.bookFlowChapterSearchHint,
                          prefixIcon: const Icon(Icons.search),
                          suffixIcon: _query.text.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: s.clearSearch,
                                  icon: const Icon(Icons.clear),
                                  onPressed: _busy ? null : _clearSearch,
                                ),
                        ),
                        onChanged: (value) =>
                            setState(() => _search = ChapterSearch(value)),
                      ),
                      Text(
                        rows.isEmpty
                            ? s.noMatchesFound
                            : s.bookFlowVisibleCount(
                                rows.length,
                                plan.rows.length,
                              ),
                      ),
                    ],
                    const SizedBox(height: Space.md),
                    if (eligible.isNotEmpty)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: Text(s.bookFlowSelectMatches(eligible.length)),
                        value: _selected.containsAll(eligible),
                        onChanged: _busy
                            ? null
                            : (value) => setState(() {
                                if (value == true) {
                                  _selected.addAll(eligible);
                                } else {
                                  _selected.removeAll(eligible);
                                }
                              }),
                      ),
                  ],
                );
              }
              if (index > rows.length) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (plan.rows.isNotEmpty) ...[
                      const Divider(),
                      Text(
                        s.providerRecoverCount(
                          _selected.length,
                          plan.rows.length - _selected.length,
                        ),
                        style: type.titleMedium,
                      ),
                      const SizedBox(height: Space.md),
                    ],
                    if (hidden > 0)
                      TextButton(
                        onPressed: _busy ? null : _clearSearch,
                        child: Text(s.bookFlowHiddenRecovery(hidden)),
                      )
                    else if (plan.matched > 0)
                      FilledButton(
                        onPressed: _busy || _selected.isEmpty
                            ? null
                            : () => _advance(plan, apply: true),
                        child: Text(s.providerRecover),
                      ),
                    if (plan.nextStart == null)
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => _advance(plan, apply: false),
                        child: Text(
                          _drafts.isNotEmpty
                              ? s.bookFlowRestoreChoice
                              : _dirty || plan.matched > 0
                              ? s.cancel
                              : s.done,
                        ),
                      ),
                  ],
                );
              }
              final row = rows[index - 1];
              final target = row.targetIndex;
              final protected = row.reason == 'protected';
              return ListTile(
                key: ValueKey(row.index),
                contentPadding: EdgeInsets.zero,
                leading: target == null || protected
                    ? null
                    : Checkbox(
                        semanticLabel: s.healthChapterTitle(
                          row.index + 1,
                          row.title,
                        ),
                        value: _selected.contains(row.index),
                        onChanged: _busy
                            ? null
                            : (value) => setState(() {
                                if (value == true) {
                                  _selected.add(row.index);
                                } else {
                                  _selected.remove(row.index);
                                }
                              }),
                      ),
                title: Text(s.healthChapterTitle(row.index + 1, row.title)),
                subtitle: Text(
                  [
                    if (target != null)
                      s.migrationMatched(
                        [
                          s.formatNumber(target + 1),
                          _chapters[target].title,
                        ].join(' · '),
                      ),
                    [
                      _recoveryReason(s, row.reason),
                      if (row.wasRead) s.read,
                      if (row.bookmarked) s.bookmarked,
                      if (row.notes > 0) s.migrationNotes(row.notes),
                    ].join(' · '),
                  ].join('\n'),
                ),
                trailing: Icon(
                  protected
                      ? Icons.lock_outline
                      : target == null
                      ? Icons.link_off
                      : Icons.link,
                ),
                onTap: protected || _busy ? null : () => _choose(row),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _ProviderChapterPicker extends StatefulWidget {
  const _ProviderChapterPicker({
    required this.row,
    required this.chapters,
    required this.assigned,
  });

  static const automatic = -2, skip = -1;
  final MigrationRow row;
  final List<ChapterInfo> chapters;
  final Set<int> assigned;

  @override
  State<_ProviderChapterPicker> createState() => _ProviderChapterPickerState();
}

class _ProviderChapterPickerState extends State<_ProviderChapterPicker> {
  final _query = TextEditingController();
  late final _indices = List<int>.generate(
    widget.chapters.length,
    (i) => i,
    growable: false,
  );
  late final _downloaded = _indices
      .where((i) => widget.chapters[i].available)
      .toList();
  bool _onlyDownloaded = false;
  Timer? _timer;
  var _search = ChapterSearch('');

  void _filter(String value) {
    _timer?.cancel();
    void update() => setState(() {
      _timer = null;
      _search = ChapterSearch(value);
    });
    if (ChapterSearch.defer(widget.chapters.length, value)) {
      setState(() => _timer = Timer(ChapterSearch.delay, update));
    } else {
      update();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final pool = _onlyDownloaded ? _downloaded : _indices;
    final indices = _search.results(widget.chapters, pool);
    final row = widget.row;
    final target = row.targetIndex;
    return ListView.builder(
      padding: Space.sheet,
      itemCount: indices.length + 3,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                target == null
                    ? s.healthChapterTitle(row.index + 1, row.title)
                    : s.bookFlowChapterPair(
                        row.index + 1,
                        row.title,
                        target + 1,
                        widget.chapters[target].title,
                      ),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: Space.md),
              TextField(
                controller: _query,
                decoration: InputDecoration(
                  labelText: s.searchChapters,
                  hintText: s.bookFlowChapterSearchHint,
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _query.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: s.clearSearch,
                          icon: const Icon(Icons.clear),
                          onPressed: () {
                            _query.clear();
                            _filter('');
                          },
                        ),
                ),
                onChanged: _filter,
              ),
              if (_downloaded.length < _indices.length)
                FilterChip(
                  label: Text(s.downloadedChapters),
                  selected: _onlyDownloaded,
                  onSelected: (value) =>
                      setState(() => _onlyDownloaded = value),
                ),
              if (_timer != null)
                const LinearProgressIndicator()
              else
                Text(
                  indices.isEmpty
                      ? s.noMatchesFound
                      : s.bookFlowVisibleCount(indices.length, _indices.length),
                ),
            ],
          );
        }
        if (index == 1) {
          return ListTile(
            title: Text(s.migrationAutomatic),
            leading: const Icon(Icons.auto_fix_high),
            onTap: () =>
                Navigator.pop(context, _ProviderChapterPicker.automatic),
          );
        }
        if (index == 2) {
          return ListTile(
            title: Text(s.migrationKeep),
            leading: const Icon(Icons.link_off),
            onTap: () => Navigator.pop(context, _ProviderChapterPicker.skip),
          );
        }
        final ordinal = indices[index - 3];
        final chapter = widget.chapters[ordinal];
        final assigned = widget.assigned.contains(ordinal);
        return ListTile(
          leading: Text(s.formatNumber(ordinal + 1)),
          title: Text(chapter.title),
          selected: widget.row.targetIndex == ordinal,
          subtitle: assigned
              ? Text(s.migrationAssigned)
              : chapter.available
              ? null
              : Text(s.providerRecoverMissing),
          enabled: _timer == null && chapter.available && !assigned,
          onTap: () => Navigator.pop(context, ordinal),
        );
      },
    );
  }
}
