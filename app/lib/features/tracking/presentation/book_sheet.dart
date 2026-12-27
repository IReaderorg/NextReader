part of 'tracking_page.dart';

class _LinkTitle extends StatefulWidget {
  const _LinkTitle(this.info, this.service, this.book, {super.key});
  final TrackerInfo info;
  final TrackingService service;
  final TrackingBook book;
  @override
  State<_LinkTitle> createState() => _LinkTitleState();
}

class _LinkTitleState extends _TrackerSheet<_LinkTitle> {
  @override
  bool get involvesBook => true;

  late final _query = TextEditingController(text: widget.book.title);
  List<TrackerTitle>? _results;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _search() => run(() async {
    _results = null;
    final query = _query.text;
    final results = await widget.service.search(widget.info, query);
    if (mounted && active && _query.text == query) {
      setState(() => _results = results);
    }
  });

  Future<void> _link(TrackerTitle result) async {
    final results = _results;
    if (blocked ||
        issue == TrackIssue.conflict ||
        results == null ||
        !results.contains(result)) {
      return;
    }
    final strings = context.l10n;
    final approved = await _confirm(
      strings.trackerLinkPrompt,
      [
        widget.book.title,
        widget.info.identity(strings),
        strings.trackerLinkHint(result.title, widget.info.destination(strings)),
        result.details(strings),
      ].join('\n\n'),
      strings.trackerLink,
    );
    if (approved && identical(results, _results)) {
      await runAndClose(
        () => widget.service.change(
          widget.info,
          TrackingAction.link,
          bookId: widget.book.id,
          title: result,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    return panel(widget.info.tracker.display(strings), [
      Text(strings.trackerConnectedAs(widget.info.name)),
      Text(widget.book.title, style: Theme.of(context).textTheme.titleMedium),
      Text(strings.trackerSearchHint(widget.info.destination(strings))),
      TextField(
        controller: _query,
        enabled: !blocked,
        maxLength: 200,
        decoration: InputDecoration(labelText: strings.bookTitle),
        textInputAction: TextInputAction.search,
        onChanged: (_) {
          if (_results != null) {
            _retireReview();
            setState(() => _results = null);
          }
        },
        onSubmitted: (_) => _search(),
      ),
      FilledButton(
        onPressed: blocked ? null : _search,
        child: Text(strings.search),
      ),
      if (_results case final results?)
        if (results.isEmpty)
          Text(strings.trackerNoMatches)
        else
          SettingsGroup(
            children: [
              for (final result in results)
                ActionTile(
                  icon: Icons.link_rounded,
                  title: result.title,
                  subtitle: result.details(strings),
                  onTap: blocked || issue == TrackIssue.conflict
                      ? null
                      : () => _link(result),
                ),
            ],
          ),
    ]);
  }
}

bool _trackingPrivate(BuildContext context) {
  final security = SecurityScope.maybeOf(context);
  return security?.sealed == true ||
      security?.session.adultLocked == true ||
      ReadingScope.maybeOf(context)?.incognito == true;
}

class _EditTracking extends StatefulWidget {
  const _EditTracking(this.info, this.service, this.book, {super.key});
  final TrackerInfo info;
  final TrackingService service;
  final TrackingBook book;
  @override
  State<_EditTracking> createState() => _EditTrackingState();
}

class _EditTrackingState extends _TrackerSheet<_EditTracking> {
  @override
  bool get involvesBook => true;

  @override
  bool get reloadOnConflict => false;

  late TrackerInfo _account = widget.info;
  late TrackedBook _book = widget.book._snapshot;
  TrackingLink get _link => _account.link!;
  bool _needsReview = false;
  bool _reloadPending = false;
  bool _compare = false;
  bool _revisionChanged = false;
  final _summary = GlobalKey();
  @override
  GlobalKey get conflictSummary => _summary;

  void _accountChanged(TrackerInfo next) {
    if (_invalidated || next.revision == _account.revision) return;
    // The account list has no per-book link. Wait for an explicit local
    // reload of this book before allowing another action on the match.
    _requireReload();
  }

  void _bookChanged(TrackedBook next) {
    if (_invalidated || next == _book) return;
    if (next.id != _book.id || next.title != _book.title) {
      _expire();
      return;
    }
    final follow = !_dirty && _chapter.text == _book.chapter.toString();
    _book = next;
    _requireReload(followLocal: follow);
  }

  void _requireReload({bool followLocal = false}) {
    _retireReview();
    _revisionChanged = _reloadPending = _needsReview = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _invalidated) return;
      setState(() {
        if (followLocal && !_dirty) {
          _chapter.text = _book.chapter.toString();
          _status = _initialStatus;
          _baseline = _draft;
        }
      });
    });
  }

  late final _chapter = TextEditingController(text: _book.chapter.toString());
  ReadingStatus? _supported(ReadingStatus status) =>
      status == ReadingStatus.repeating && !_account.rereading ? null : status;
  ReadingStatus? get _initialStatus => _supported(
    _link.last?.status ??
        (_book.chapter == 0 ? ReadingStatus.planned : ReadingStatus.reading),
  );
  late ReadingStatus? _status = _initialStatus;
  int _rating = 0;
  (String, ReadingStatus?, int) get _draft => (_chapter.text, _status, _rating);
  late (String, ReadingStatus?, int) _baseline;
  bool get _dirty => _draft != _baseline;

  @override
  void initState() {
    super.initState();
    _baseline = _draft;
  }

  Future<bool> _ask(String title, String detail, String action) async {
    if (!mounted || blocked || !active || _confirming) return false;
    final draft = _draft;
    final account = _account;
    final review = _review;
    return await _confirm(title, detail, action) &&
        mounted &&
        active &&
        !blocked &&
        review == _review &&
        identical(account, _account) &&
        draft == _draft;
  }

  Future<bool> _discard() {
    final s = context.l10n;
    return _ask(
      s.providerDiscard,
      [
        _book.title,
        _link.title.title,
        s.libraryCareTrackerDiscardHint,
      ].join('\n'),
      s.libraryCareTrackingDiscard,
    );
  }

  Future<void> _leave() async {
    if (busy || _confirming || !active) return;
    if (!expired && _dirty && !await _discard()) return;
    if (mounted && active && !busy) Navigator.pop(context);
  }

  bool _sameLink(TrackerInfo info) =>
      info.connected &&
      info.tracker == _account.tracker &&
      info.host == _account.host &&
      info.name == _account.name &&
      info.link?.title.id == _link.title.id &&
      info.rereading == _account.rereading &&
      info.scores == _account.scores;

  @override
  void didUpdateWidget(_EditTracking oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.service, oldWidget.service) ||
        widget.book.id != oldWidget.book.id ||
        widget.book.title != oldWidget.book.title ||
        widget.info.unreadable ||
        !_sameLink(widget.info)) {
      _expire();
      return;
    }
    if (widget.info.revision != oldWidget.info.revision &&
        widget.info.revision != _account.revision) {
      _acceptMatch(widget.info);
    }
    if (widget.book._snapshot != oldWidget.book._snapshot) {
      _bookChanged(widget.book._snapshot);
    }
  }

  @override
  void dispose() {
    _chapter.dispose();
    super.dispose();
  }

  Future<void> _change(
    TrackingAction action, {
    bool? enabled,
    Reading? reading,
    (String, String, String)? confirmation,
  }) async {
    if (!mounted || blocked || !active || _reloadPending) return;
    final sharing = action == TrackingAction.send || enabled == true;
    if (sharing && (_needsReview || confirmation == null)) return;
    final review = _review;
    final account = _account;
    final service = widget.service;
    final draft = _draft;
    bool current() =>
        mounted && active && review == _review && identical(account, _account);
    await run(() async {
      try {
        // Read the local edition before presenting the confirmation. The
        // engine checks it again before contacting the tracker, independently
        // of a deliberately different chapter entered by the reader.
        String? reviewKey;
        if (sharing && service is TrackerProgressSync) {
          final rows = await (service as TrackerProgressSync).reviewProgress(
            account,
            [_book.id],
          );
          if (!mounted || !current() || draft != _draft) return;
          if (rows.length != 1 ||
              rows.single.title.id != _link.title.id ||
              rows.single.book.id != _book.id ||
              rows.single.book.title != _book.title) {
            notify(context, context.l10n.trackerStale);
            _expire();
            return;
          }
          if (rows.single.book != _book) {
            _bookChanged(rows.single.book);
            return;
          }
          reviewKey = rows.single.reviewKey;
        }
        if (confirmation != null &&
            !await _confirm(
              confirmation.$1,
              confirmation.$2,
              confirmation.$3,
            )) {
          return;
        }
        if (!mounted || !current() || draft != _draft) return;
        await service.change(
          account,
          action,
          bookId: _book.id,
          enabled: enabled,
          reading: reading,
          reviewKey: reviewKey,
        );
        if (mounted && current()) Navigator.pop(context, true);
      } on TrackingFailure catch (failure) {
        if (!current()) return;
        await _handleFailure(failure);
        rethrow;
      }
    });
  }

  String _match(AppStrings strings) => [
    _book.title,
    _account.identity(strings),
    _link.title.title,
    _link.title.details(strings),
  ].join('\n');

  void _acceptMatch(TrackerInfo fresh) {
    _retireReview();
    final keep = _dirty || _needsReview;
    _account = fresh;
    _compare = keep;
    if (!keep) {
      _status = _initialStatus;
      _rating = 0;
      _baseline = _draft;
    }
    _reloadPending = false;
    _needsReview = false;
    _revisionChanged = false;
  }

  Future<void> _handleFailure(TrackingFailure failure) async {
    if (!mounted || !active) return;
    if (failure.issue == TrackIssue.conflict) _needsReview = true;
    if (failure.issue != TrackIssue.stale) return;
    // A changed local revision may still be the same match. Read only the
    // local snapshot. Never repeat the failed action or a provider lookup.
    _revisionChanged = _reloadPending = _needsReview = true;
    await _readMatch();
    if (!mounted || !active) return;
    _needsReview = true;
    throw TrackingFailure(TrackIssue.conflict, failure.operation);
  }

  Future<void> _refreshEntry() => run(() async {
    if (!_reloadPending) {
      try {
        await widget.service.change(
          _account,
          TrackingAction.refresh,
          bookId: _book.id,
        );
      } on TrackingFailure catch (failure) {
        await _handleFailure(failure);
        rethrow;
      }
      if (!mounted || expired) return;
      // The remote step succeeded. A retry now reads the local snapshot only.
      _reloadPending = true;
    }
    await _readMatch();
  });

  Future<void> _readMatch() async {
    if (!active) return;
    final account = _account;
    final review = _review;
    final List<TrackerInfo> accounts;
    try {
      accounts = await widget.service.accounts(bookId: _book.id);
    } on TrackingFailure {
      rethrow;
    } catch (error) {
      throw TrackingFailure(TrackIssue.storage, 'accounts', error);
    }
    if (!mounted ||
        expired ||
        !active ||
        !identical(account, _account) ||
        review != _review) {
      return;
    }
    final fresh = accounts
        .where((a) => a.tracker == _account.tracker)
        .firstOrNull;
    if (fresh?.unreadable == true) {
      throw const TrackingFailure(TrackIssue.storage, 'accounts');
    }
    if (fresh == null || !_sameLink(fresh)) {
      notify(context, context.l10n.trackerStale);
      _expire();
      throw const TrackingFailure(TrackIssue.stale, 'refresh');
    }
    setState(() => _acceptMatch(fresh));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _summary.currentContext;
      if (mounted && active && target != null) Scrollable.ensureVisible(target);
    });
  }

  int? _knownScore(Reading saved) {
    final score = saved.score;
    return _account.scores && score != null && score >= 1 && score <= 10
        ? score
        : null;
  }

  String _lastKnown(AppStrings s, Reading saved) {
    final score = _knownScore(saved);
    final status = saved.status.label(s);
    if (score != null) {
      return s.trackerReadingScore(status, saved.chapter, score);
    }
    return [
      s.trackerReading(status, saved.chapter),
      if (_account.scores) s.trackerAccount(s.trackerScore, s.unknown),
    ].join('\n');
  }

  String _proposed(AppStrings s) => [
    s.trackerAccount(
      s.chapter,
      _chapter.text.trim().isEmpty ? s.unknown : _chapter.text.trim(),
    ),
    s.trackerAccount(s.status, _status?.label(s) ?? s.unknown),
    if (_account.scores)
      s.trackerAccount(
        s.trackerScore,
        _rating == 0 ? s.trackerNoChange : s.trackerRating(_rating),
      ),
  ].join('\n');

  Future<void> _restore(Reading saved) async {
    if (blocked || !active || _reloadPending || !identical(saved, _link.last)) {
      return;
    }
    if (_dirty && !await _discard()) return;
    if (!mounted || !active || blocked || !identical(saved, _link.last)) return;
    setState(() {
      _chapter.text = saved.chapter.toString();
      _status = _supported(saved.status);
      _rating = _knownScore(saved) ?? 0;
      _baseline = _draft;
      if (issue == TrackIssue.rejected) issue = null;
    });
  }

  Future<void> _send() async {
    final status = _status;
    if (status == null ||
        _needsReview ||
        _reloadPending ||
        blocked ||
        !active) {
      return;
    }
    final value = int.tryParse(_chapter.text.trim(), radix: 10);
    // Only representable chapter input can cross either transport.
    if (value == null || value < 0 || value > 0x7fffffff) {
      setState(() => issue = TrackIssue.rejected);
      return;
    }
    final reading = Reading(
      chapter: value,
      status: status,
      score: _rating == 0 ? null : _rating,
    );
    final lower = value < (_link.last?.chapter ?? 0);
    final strings = context.l10n;
    await _change(
      TrackingAction.send,
      reading: reading,
      confirmation: (
        lower ? strings.trackerMoveBack : strings.trackerSendPrompt,
        [
          _match(strings),
          if (_link.last case final saved?)
            strings.trackerAccount(
              strings.libraryCareTrackerLastKnown,
              _lastKnown(strings, saved),
            ),
          strings.trackerAccount(strings.trackerSend, reading.label(strings)),
          if (_account.scores && reading.score == null)
            strings.trackerAccount(
              strings.trackerScore,
              strings.trackerNoChange,
            ),
        ].join('\n\n'),
        strings.trackerSend,
      ),
    );
  }

  Future<void> _auto(bool enable) async {
    if (_dirty && !await _discard()) return;
    if (!mounted || blocked || !active) return;
    final strings = context.l10n;
    await _change(
      TrackingAction.automatic,
      enabled: enable,
      confirmation: enable
          ? (
              strings.trackerAutomaticPrompt,
              [
                _match(strings),
                strings.trackerAutomaticHint(_account.destination(strings)),
              ].join('\n\n'),
              strings.enable,
            )
          : null,
    );
  }

  Future<void> _unlink() async {
    if (_dirty && !await _discard()) return;
    if (!mounted || blocked || !active) return;
    final strings = context.l10n;
    final approved = await _ask(
      strings.trackerUnlinkPrompt,
      [_match(strings), strings.trackerUnlinkHint].join('\n\n'),
      strings.trackerUnlink,
    );
    if (approved) await _change(TrackingAction.unlink);
  }

  @override
  Widget build(BuildContext context) {
    if (_invalidated) return const SizedBox.shrink();
    final saved = _link.last;
    final strings = context.l10n;
    final provider = _account.destination(strings);
    final compare = _compare || _needsReview || _reloadPending && _dirty;
    final content = panel(_link.title.title, [
      Text(_link.title.details(strings)),
      Text(_account.identity(strings)),
      Text(_book.title, style: Theme.of(context).textTheme.titleMedium),
      ValueListenableBuilder<TextEditingValue>(
        key: _summary,
        valueListenable: _chapter,
        builder: (_, _, _) => Semantics(
          liveRegion: true,
          child: Text(
            [
              if (issue == TrackIssue.conflict || _revisionChanged)
                strings.trackerConflict,
              strings.trackerLocalProgress(_book.chapter, _book.chapterCount),
              if (saved != null)
                strings.trackerAccount(
                  strings.libraryCareTrackerLastKnown,
                  _lastKnown(strings, saved),
                )
              else if (_needsReview || _reloadPending)
                strings.trackerAccount(
                  strings.libraryCareTrackerLastKnown,
                  strings.unknown,
                )
              else
                strings.trackerMissingEntry(provider),
              if (compare)
                strings.trackerAccount(
                  strings.libraryCareRuleDraft,
                  _proposed(strings),
                ),
            ].join('\n\n'),
          ),
        ),
      ),
      if (compare && saved != null && !_reloadPending)
        OutlinedButton.icon(
          onPressed: blocked ? null : () => _restore(saved),
          icon: const Icon(Icons.restore_rounded),
          label: Text(strings.libraryCareTrackerRestore),
        ),
      if (saved != null && saved.chapter != _book.chapter)
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.xs,
          children: [
            OutlinedButton(
              onPressed: blocked
                  ? null
                  : () => _chapter.text = _book.chapter.toString(),
              child: Text(strings.libraryCareUseLocalChapter),
            ),
            OutlinedButton(
              onPressed: blocked
                  ? null
                  : () => _chapter.text = saved.chapter.toString(),
              child: Text(strings.libraryCareUseRemoteChapter),
            ),
          ],
        ),
      TextField(
        controller: _chapter,
        enabled: !blocked,
        textDirection: TextDirection.ltr,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(labelText: strings.chapter),
      ),
      DropdownButtonFormField<ReadingStatus>(
        key: ValueKey(_status),
        initialValue: _status,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: strings.status,
          errorText: _status == null
              ? strings.libraryCareTrackerUnsupported
              : null,
          errorMaxLines: 5,
        ),
        items: [
          for (final state in ReadingStatus.values)
            if (_account.rereading || state != ReadingStatus.repeating)
              DropdownMenuItem(
                value: state,
                child: Text(
                  state.label(strings),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
        ],
        onChanged: blocked
            ? null
            : (value) => setState(() => _status = value ?? _status),
      ),
      if (_account.scores)
        DropdownButtonFormField<int>(
          key: ValueKey(_rating),
          initialValue: _rating,
          isExpanded: true,
          decoration: InputDecoration(labelText: strings.trackerScore),
          items: [
            DropdownMenuItem(
              value: 0,
              child: Text(
                strings.trackerNoChange,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            for (var n = 1; n <= 10; n++)
              DropdownMenuItem(value: n, child: Text(strings.trackerRating(n))),
          ],
          onChanged: blocked
              ? null
              : (value) => setState(() => _rating = value ?? 0),
        ),
      Wrap(
        alignment: WrapAlignment.end,
        spacing: Space.sm,
        children: [
          TextButton(
            onPressed: blocked ? null : _leave,
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed:
                blocked || _needsReview || _reloadPending || _status == null
                ? null
                : _send,
            child: Text(strings.trackerSendUpdate),
          ),
        ],
      ),
      if (saved != null)
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(strings.trackerAutomatic),
          value: _link.automatic,
          onChanged:
              blocked || _reloadPending || (_needsReview && !_link.automatic)
              ? null
              : _auto,
        ),
      if (_reloadPending && !_revisionChanged && !busy)
        Semantics(
          liveRegion: true,
          child: Text(strings.libraryCareTrackingRead),
        ),
      OutlinedButton(
        onPressed: blocked ? null : _refreshEntry,
        child: Text(
          _reloadPending
              ? strings.libraryCareTrackingReload
              : strings.trackerRefreshEntry,
        ),
      ),
      TextButton(
        onPressed: blocked || _reloadPending ? null : _unlink,
        child: Text(strings.trackerUnlinkBook),
      ),
    ]);
    // Read the live fields even if Back follows an edit in the same frame.
    // A successful submission still closes directly via runAndClose.
    return PopScope<bool>(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _leave();
      },
      child: content,
    );
  }
}
