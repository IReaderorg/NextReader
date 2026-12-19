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
      strings.trackerLinkHint(result.title, widget.info.destination(strings)),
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
      Text(strings.trackerSearchHint(widget.info.destination(strings))),
      TextField(
        controller: _query,
        enabled: !busy,
        maxLength: 200,
        decoration: InputDecoration(labelText: strings.bookTitle),
        textInputAction: TextInputAction.search,
        onChanged: (_) {
          if (_results != null) setState(() => _results = null);
        },
        onSubmitted: (_) => _search(),
      ),
      FilledButton(
        onPressed: busy ? null : _search,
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
                  subtitle: result.chapters > 0
                      ? strings.trackerResult(
                          strings.trackerChapters(result.chapters),
                          result.id,
                        )
                      : strings.trackerResultId(result.id),
                  onTap: busy ? null : () => _link(result),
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
  TrackingLink get _link => widget.info.link!;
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
  }) => runAndClose(
    () => widget.service.change(
      widget.info,
      action,
      bookId: widget.book.id,
      enabled: enabled,
      reading: reading,
    ),
  );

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
    final destination = widget.info.destination(strings);
    final approved = await confirmReaderAction(
      context,
      lower ? strings.trackerMoveBack : strings.trackerSendPrompt,
      '${strings.trackerAccount(widget.info.name, destination)}\n${_link.title.title}\n${reading.label(strings)}',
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
          strings.trackerAutomaticHint(widget.info.destination(strings)),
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
      strings.trackerUnlinkHint,
      action: strings.trackerUnlink,
    );
    if (approved) await _change(TrackingAction.unlink);
  }

  @override
  Widget build(BuildContext context) {
    final saved = _link.last;
    final strings = context.l10n;
    final provider = widget.info.tracker.display(strings);
    return panel(_link.title.title, [
      Text(
        saved == null
            ? strings.trackerMissingEntry(provider)
            : strings.trackerAccount(provider, saved.label(strings)),
      ),
      TextField(
        controller: _chapter,
        enabled: !busy,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(
          labelText: strings.chapter,
          helperText: strings.trackerLocalProgress(
            widget.book.chapter,
            widget.book.chapterCount,
          ),
          helperMaxLines: 3,
        ),
      ),
      DropdownButtonFormField<ReadingStatus>(
        initialValue: _status,
        isExpanded: true,
        decoration: InputDecoration(labelText: strings.status),
        items: [
          for (final state in ReadingStatus.values)
            if (widget.info.rereading || state != ReadingStatus.repeating)
              DropdownMenuItem(
                value: state,
                child: Text(
                  state.label(strings),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
        ],
        onChanged: busy
            ? null
            : (value) => setState(() => _status = value ?? _status),
      ),
      if (widget.info.scores)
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
          onChanged: busy
              ? null
              : (value) => setState(() => _rating = value ?? 0),
        ),
      FilledButton(
        onPressed: busy ? null : _send,
        child: Text(strings.trackerSendUpdate),
      ),
      if (saved != null)
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(strings.trackerAutomatic),
          value: _link.automatic,
          onChanged: busy ? null : _auto,
        ),
      OutlinedButton(
        onPressed: busy ? null : () => _change(TrackingAction.refresh),
        child: Text(strings.trackerRefreshEntry),
      ),
      TextButton(
        onPressed: busy ? null : _unlink,
        child: Text(strings.trackerUnlinkBook),
      ),
    ]);
  }
}
