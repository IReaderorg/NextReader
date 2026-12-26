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

class _ProviderRecoveryPageState extends State<_ProviderRecoveryPage> {
  int _start = 0;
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
      if (_start != start || _plan == null) {
        _start = start;
        _plan = null;
        _choices = const {};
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
      if (!_current) return;
      if (widget.providerBookId != plan.providerBookId) {
        throw const ProviderLinkFailure(ProviderLinkIssue.stale);
      }
      // Read local metadata only. Opening a chapter here could trigger a
      // download, bypassing the review and changing the proposed matches.
      final chapters = plan.rows.isEmpty
          ? const <ChapterInfo>[]
          : await widget.owner.library.contents(plan.providerBookId);
      if (!_current) return;
      for (final row in plan.rows) {
        final target = row.targetIndex;
        if (target != null && (target < 0 || target >= chapters.length)) {
          throw const ProviderLinkFailure(ProviderLinkIssue.stale);
        }
      }
      // Changing one choice can move other automatic matches. Keep checks
      // only for unchanged pairs on the same page of the same edition.
      final previous = _plan;
      if (previous == null || previous.providerTitle != plan.providerTitle) {
        _selected.clear();
      } else if (_selected.isNotEmpty) {
        final prior = {for (final row in previous.rows) row.index: row};
        _selected.retainAll({
          for (final row in plan.rows)
            if (row == prior[row.index] && row.targetIndex != null &&
                _chapters[row.targetIndex!].title == chapters[row.targetIndex!].title)
              row.index,
        });
      }
      _plan = plan;
      _choices = choices;
      _chapters = chapters;
    } catch (error) {
      if (!mounted || !_current) return;
      final issue = ProviderLinkFailure.reason(error);
      if (_plan != null && issue == ProviderLinkIssue.limit) {
        notify(context, _recoveryIssue(context.l10n, issue));
      } else {
        _error = issue;
        _plan = null;
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _choose(MigrationRow row) async {
    if (_busy || !_current || row.reason == 'protected') return;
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
    if (selected == null || !_current || _busy || plan != _plan ||
        ModalRoute.isCurrentOf(context) != true) return;
    final choices = Map.of(_choices);
    if (selected == _ProviderChapterPicker.automatic) {
      choices.remove(row.index);
    } else {
      choices[row.index] = selected == _ProviderChapterPicker.skip ? null : selected;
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
        plan.rows.where((row) => row.targetIndex != null).length == selected.length) {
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
    return subset;
  }

  Future<void> _advance(ProviderRecoveryPlan plan, {required bool apply}) async {
    if (_busy || !_current || plan != _plan ||
        ModalRoute.isCurrentOf(context) != true) return;
    if (apply) {
      final selected = [
        for (final row in plan.rows)
          if (row.targetIndex != null && _selected.contains(row.index)) row,
      ];
      if (selected.isEmpty || selected.length != _selected.length) return;
      final ProviderRecoveryPlan reviewed;
      setState(() => _busy = true);
      try {
        reviewed = await _selectedPlan(plan, selected);
      } catch (error) {
        if (!_current) return;
        final issue = ProviderLinkFailure.reason(error);
        if (issue == ProviderLinkIssue.limit) {
          notify(context, _recoveryIssue(context.l10n, issue));
        } else {
          setState(() {
            _error = issue;
            _plan = null;
          });
        }
        return;
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      if (!_current || _plan != plan ||
          ModalRoute.isCurrentOf(context) != true) return;
      final s = context.l10n;
      final approved = await confirmReaderAction(
        context,
        s.providerRecover,
        [
          s.bookFlowLibraryBook(widget.owner.book.id, widget.owner.book.title),
          s.bookFlowCopyFrom(s.bookFlowLibraryBook(plan.providerBookId, plan.providerTitle)),
          s.providerRecoverCount(selected.length, plan.rows.length - selected.length),
          for (final row in selected)
            s.bookFlowChapterPair(
              row.index + 1, row.title,
              row.targetIndex! + 1, _chapters[row.targetIndex!].title,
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
          !selected.every((row) => _selected.contains(row.index)) ||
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
            _plan = null;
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
      notify(context, context.l10n.providerRecoverDone(selected.length));
    }
    if (!mounted || !_current) return;
    final next = plan.nextStart;
    if (next == null) {
      if (ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      } else {
        setState(() {
          _plan = null;
          _error = ProviderLinkIssue.stale;
        });
      }
    } else {
      await _preview(next, const {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final plan = _plan;
    final issue = _current ? _error : ProviderLinkIssue.stale;
    return PopScope(
      canPop: !_committing,
      child: Scaffold(
        appBar: AppBar(title: Text(s.providerRecover)),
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
                        onPressed: _busy ? null : () => _preview(_start, const {}),
                        child: Text(s.refresh),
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
    return Column(
      children: [
        if (_busy) const LinearProgressIndicator(),
        Expanded(
          child: ListView.builder(
            key: ValueKey(_start),
            padding: Space.sheet,
            itemCount: plan.rows.length + 2,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      s.bookFlowLibraryBook(widget.owner.book.id, widget.owner.book.title),
                      style: type.titleLarge,
                    ),
                    const SizedBox(height: Space.sm),
                    Text(
                      s.bookFlowCopyFrom(s.bookFlowLibraryBook(plan.providerBookId, plan.providerTitle)),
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
                    ],
                    const SizedBox(height: Space.md),
                    if (plan.matched > 0)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: Text(s.selectAll),
                        value: _selected.length == plan.matched,
                        onChanged: _busy ? null : (value) => setState(() {
                          _selected.clear();
                          if (value == true) {
                            for (final row in plan.rows) {
                              if (row.targetIndex != null && row.reason != 'protected') {
                                _selected.add(row.index);
                              }
                            }
                          }
                        }),
                      ),
                  ],
                );
              }
              if (index > plan.rows.length) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (plan.rows.isNotEmpty) ...[
                      const Divider(),
                      Text(
                        s.providerRecoverCount(_selected.length, plan.rows.length - _selected.length),
                        style: type.titleMedium,
                      ),
                      const SizedBox(height: Space.md),
                    ],
                    if (plan.matched > 0)
                      FilledButton(
                        onPressed: _busy || _selected.isEmpty
                            ? null
                            : () => _advance(plan, apply: true),
                        child: Text(s.providerRecover),
                      ),
                    TextButton(
                      onPressed: _busy ? null : () => _advance(plan, apply: false),
                      child: Text(
                        plan.nextStart != null
                            ? s.providerRecoverSkip
                            : plan.matched > 0
                            ? s.cancel
                            : s.done,
                      ),
                    ),
                  ],
                );
              }
              final row = plan.rows[index - 1];
              final target = row.targetIndex;
              final protected = row.reason == 'protected';
              return ListTile(
                contentPadding: EdgeInsets.zero,
                leading: target == null || protected
                    ? null
                    : Checkbox(
                        semanticLabel: s.healthChapterTitle(row.index + 1, row.title),
                        value: _selected.contains(row.index),
                        onChanged: _busy ? null : (value) => setState(() {
                          if (value == true) {
                            _selected.add(row.index);
                          } else {
                            _selected.remove(row.index);
                          }
                        }),
                      ),
                title: Text(s.healthChapterTitle(row.index + 1, row.title)),
                subtitle: Text([
                  if (target != null)
                    s.migrationMatched([
                      s.formatNumber(target + 1),
                      _chapters[target].title,
                    ].join(' · ')),
                  [
                    _recoveryReason(s, row.reason),
                    if (row.wasRead) s.read,
                    if (row.bookmarked) s.bookmarked,
                    if (row.notes > 0) s.migrationNotes(row.notes),
                  ].join(' · '),
                ].join('\n')),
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
  late final _indices = List.generate(widget.chapters.length, (i) => i);
  var _search = ChapterSearch('');

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final indices = _search.results(widget.chapters, _indices);
    return ListView.builder(
      padding: Space.sheet,
      itemCount: indices.length + 3,
      itemBuilder: (context, index) {
        if (index == 0) {
          return TextField(
            controller: _query,
            decoration: InputDecoration(
              labelText: s.searchChapters,
              helperText: widget.row.title,
              prefixIcon: const Icon(Icons.search),
            ),
            onChanged: (value) => setState(() => _search = ChapterSearch(value)),
          );
        }
        if (index == 1) {
          return ListTile(
            title: Text(s.migrationAutomatic),
            leading: const Icon(Icons.auto_fix_high),
            onTap: () => Navigator.pop(context, _ProviderChapterPicker.automatic),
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
          enabled: chapter.available && !assigned,
          onTap: () => Navigator.pop(context, ordinal),
        );
      },
    );
  }
}
