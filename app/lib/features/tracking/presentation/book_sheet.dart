part of 'tracking_page.dart';

class _LinkTitle extends StatefulWidget {
  const _LinkTitle(this.info, this.service, this.book);
  final TrackerInfo info;
  final TrackingService service;
  final TrackingBook book;
  @override
  State<_LinkTitle> createState() => _LinkTitleState();
}

class _LinkTitleState extends _TrackerSheet<_LinkTitle> {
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
    if (mounted && _query.text == query) setState(() => _results = results);
  });

  Future<void> _link(TrackerTitle result) async {
    final strings = context.l10n;
    final approved = await confirmReaderAction(
      context,
      strings.trackerLinkPrompt,
      [
        widget.book.title,
        widget.info.identity(strings),
        strings.trackerLinkHint(result.title, widget.info.destination(strings)),
        result.details(strings),
      ].join('\n\n'),
      action: strings.trackerLink,
    );
    if (approved) {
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
          if (_results != null) setState(() => _results = null);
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

class _EditTracking extends StatefulWidget {
  const _EditTracking(this.info, this.service, this.book);
  final TrackerInfo info;
  final TrackingService service;
  final TrackingBook book;
  @override
  State<_EditTracking> createState() => _EditTrackingState();
}

class _EditTrackingState extends _TrackerSheet<_EditTracking> {
  @override
  bool get reloadOnConflict => false;

  late TrackerInfo _account = widget.info;
  TrackingLink get _link => _account.link!;
  bool _needsReview = false;
  bool _statusEdited = false;
  final _summary = GlobalKey();
  late final _chapter = TextEditingController(
    text: widget.book.chapter.toString(),
  );
  late ReadingStatus _status =
      _link.last?.status ??
      (widget.book.chapter == 0
          ? ReadingStatus.planned
          : ReadingStatus.reading);
  int _rating = 0;

  @override
  void dispose() {
    _chapter.dispose();
    super.dispose();
  }

  Future<void> _change(
    TrackingAction action, {
    bool? enabled,
    Reading? reading,
  }) => runAndClose(() async {
    try {
      await widget.service.change(
        _account,
        action,
        bookId: widget.book.id,
        enabled: enabled,
        reading: reading,
      );
    } on TrackingFailure catch (failure) {
      if (failure.issue == TrackIssue.conflict) _needsReview = true;
      rethrow;
    }
  });

  String _match(AppStrings strings) => [
    widget.book.title,
    _account.identity(strings),
    _link.title.title,
    _link.title.details(strings),
  ].join('\n');

  Future<void> _refreshEntry() => run(() async {
    await widget.service.change(
      _account,
      TrackingAction.refresh,
      bookId: widget.book.id,
    );
    if (!mounted || !active) return;
    _needsReview = true;
    final accounts = await widget.service.accounts(bookId: widget.book.id);
    if (!mounted || !active) return;
    final fresh = accounts.where((a) => a.tracker == _account.tracker).firstOrNull;
    if (fresh == null || !fresh.connected || fresh.unreadable ||
        fresh.name != _account.name || fresh.host != _account.host ||
        fresh.link?.title.id != _link.title.id) {
      throw const TrackingFailure(TrackIssue.stale, 'refresh');
    }
    setState(() {
      _account = fresh;
      _needsReview = false;
      if (!_statusEdited && _link.last != null) _status = _link.last!.status;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _summary.currentContext;
      if (mounted && active && target != null) Scrollable.ensureVisible(target);
    });
  });

  Future<void> _send() async {
    final value = int.tryParse(_chapter.text.trim(), radix: 10);
    // Only representable chapter input can cross either transport.
    if (value == null || value < 0 || value > 0x7fffffff) {
      setState(() => issue = TrackIssue.rejected);
      return;
    }
    final reading = Reading(
      chapter: value,
      status: _status,
      score: _rating == 0 ? null : _rating,
    );
    final lower = value < (_link.last?.chapter ?? 0);
    final strings = context.l10n;
    final approved = await confirmReaderAction(
      context,
      lower ? strings.trackerMoveBack : strings.trackerSendPrompt,
      [
        _match(strings),
        if (_link.last case final saved?)
          strings.trackerAccount(_account.destination(strings), saved.label(strings)),
        strings.trackerAccount(strings.trackerSend, reading.label(strings)),
      ].join('\n\n'),
      action: strings.trackerSend,
    );
    if (approved) await _change(TrackingAction.send, reading: reading);
  }

  Future<void> _auto(bool enable) async {
    final strings = context.l10n;
    if (enable &&
        !await confirmReaderAction(
          context,
          strings.trackerAutomaticPrompt,
          [
            _match(strings),
            strings.trackerAutomaticHint(_account.destination(strings)),
          ].join('\n\n'),
          action: strings.enable,
        )) {
      return;
    }
    await _change(TrackingAction.automatic, enabled: enable);
  }

  Future<void> _unlink() async {
    final strings = context.l10n;
    final approved = await confirmReaderAction(
      context,
      strings.trackerUnlinkPrompt,
      [_match(strings), strings.trackerUnlinkHint].join('\n\n'),
      action: strings.trackerUnlink,
    );
    if (approved) await _change(TrackingAction.unlink);
  }

  @override
  Widget build(BuildContext context) {
    final saved = _link.last;
    final strings = context.l10n;
    final provider = _account.destination(strings);
    return panel(_link.title.title, [
      Text(_link.title.details(strings)),
      Text(_account.identity(strings)),
      Semantics(
        key: _summary,
        liveRegion: true,
        child: Text(
          saved == null
              ? strings.trackerMissingEntry(provider)
              : strings.trackerAccount(provider, saved.label(strings)),
        ),
      ),
      Text(widget.book.title, style: Theme.of(context).textTheme.titleMedium),
      Text(strings.trackerLocalProgress(widget.book.chapter, widget.book.chapterCount)),
      if (saved != null && saved.chapter != widget.book.chapter)
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.xs,
          children: [
            OutlinedButton(
              onPressed: blocked ? null : () => _chapter.text = widget.book.chapter.toString(),
              child: Text(strings.libraryCareUseLocalChapter),
            ),
            OutlinedButton(
              onPressed: blocked ? null : () => _chapter.text = saved.chapter.toString(),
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
        key: ValueKey(_account.revision),
        initialValue: _status,
        isExpanded: true,
        decoration: InputDecoration(labelText: strings.status),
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
            : (value) => setState(() {
                _statusEdited = true;
                _status = value ?? _status;
              }),
      ),
      if (_account.scores)
        DropdownButtonFormField<int>(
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
      FilledButton(
        onPressed: blocked || _needsReview ? null : _send,
        child: Text(strings.trackerSendUpdate),
      ),
      if (saved != null)
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(strings.trackerAutomatic),
          value: _link.automatic,
          onChanged: blocked || (_needsReview && !_link.automatic) ? null : _auto,
        ),
      OutlinedButton(
        onPressed: blocked ? null : _refreshEntry,
        child: Text(strings.trackerRefreshEntry),
      ),
      TextButton(
        onPressed: blocked ? null : _unlink,
        child: Text(strings.trackerUnlinkBook),
      ),
    ]);
  }
}
