part of 'tracking_page.dart';

class _LinkTitle extends StatefulWidget {
  const _LinkTitle(this.tracker, this.manage, this.book, this.info);
  final Tracker tracker;
  final ManageTracking manage;
  final TrackingBook book;
  final TrackerInfo info;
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
    final results = await widget.manage.search(widget.tracker, _query.text);
    if (mounted) setState(() => _results = results);
  });

  Future<void> _link(TrackerTitle result) async {
    final approved = await _confirm(
      context,
      'Link this title?',
      'Check “${result.title}” on ${widget.info.host ?? widget.tracker.display} and save its link on this device. Your online list stays intact.',
      'Link title',
    );
    if (approved) {
      await run(
        () => widget.manage.link(widget.tracker, widget.book.id, result),
        close: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) => panel(widget.tracker.display, [
    Text(
      'Search sends only the text below to ${widget.info.host ?? widget.tracker.display}.',
    ),
    TextField(
      controller: _query,
      enabled: !busy,
      maxLength: 200,
      decoration: InputDecoration(labelText: context.l10n.bookTitle),
      textInputAction: TextInputAction.search,
      onChanged: (_) {
        if (_results != null) setState(() => _results = null);
      },
      onSubmitted: (_) => _search(),
    ),
    FilledButton(
      onPressed: busy ? null : _search,
      child: Text(context.l10n.search),
    ),
    if (_results case final results?)
      if (results.isEmpty)
        const Text('No matches. Try a shorter title.')
      else
        SettingsGroup(
          children: [
            for (final result in results)
              ActionTile(
                icon: Icons.link_rounded,
                title: result.title,
                subtitle: result.chapters > 0
                    ? '${result.chapters} ${context.l10n.chapters} · #${result.id}'
                    : '#${result.id}',
                onTap: busy ? null : () => _link(result),
              ),
          ],
        ),
  ]);
}

class _EditTracking extends StatefulWidget {
  const _EditTracking(this.tracker, this.manage, this.book, this.info);
  final Tracker tracker;
  final ManageTracking manage;
  final TrackingBook book;
  final TrackerInfo info;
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

  Future<void> _send() async {
    final value = int.tryParse(_chapter.text.trim());
    if (value == null || value < 0 || value > 1000000) {
      setState(() => issue = TrackIssue.rejected);
      return;
    }
    final reading = Reading(
      chapter: value,
      status: _status,
      score: _rating == 0 ? null : _rating,
    );
    final lower = value < (_link.last?.chapter ?? 0);
    final approved = await _confirm(
      context,
      lower ? 'Move progress back?' : 'Send this update?',
      '${widget.info.host ?? widget.tracker.display} · ${widget.info.name}\n${_link.title.title}\n${_status.label(context)} · ${context.l10n.chapter} $value${_rating == 0 ? '' : ' · $_rating/10'}',
      'Send',
    );
    if (approved) {
      await run(
        () => widget.manage.send(widget.tracker, widget.book.id, reading),
        close: true,
      );
    }
  }

  Future<void> _auto(bool active) async {
    if (active &&
        !await _confirm(
          context,
          'Send progress automatically?',
          'After each completed chapter, check ${widget.info.host ?? widget.tracker.display} and advance this book while its status is Reading or Rereading. Incognito reading is excluded.',
          context.l10n.enable,
        )) {
      return;
    }
    await run(
      () => widget.manage.automatic(widget.tracker, widget.book.id, active),
      close: true,
    );
  }

  Future<void> _unlink() async {
    final approved = await _confirm(
      context,
      'Unlink this book?',
      'Remove the local link and stop updates. Your online entry stays intact.',
      'Unlink',
    );
    if (approved) {
      await run(
        () => widget.manage.unlink(widget.tracker, widget.book.id),
        close: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final saved = _link.last;
    final tracker = widget.tracker;
    return panel(_link.title.title, [
      Text(
        saved == null
            ? 'No entry yet on ${tracker.display}. Sending will create it.'
            : '${tracker.display} · ${saved.status.label(context)} · ${context.l10n.chapter} ${saved.chapter}${saved.score == null ? '' : ' · ${saved.score}/10'}',
      ),
      TextField(
        controller: _chapter,
        enabled: !busy,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(
          labelText: context.l10n.chapter,
          helperText:
              '${widget.book.chapter} of ${widget.book.chapterCount} completed locally',
          helperMaxLines: 3,
        ),
      ),
      DropdownButtonFormField<ReadingStatus>(
        initialValue: _status,
        isExpanded: true,
        decoration: InputDecoration(labelText: context.l10n.status),
        items: [
          for (final state in ReadingStatus.values)
            if (tracker.rereading || state != ReadingStatus.repeating)
              DropdownMenuItem(
                value: state,
                child: Text(
                  state.label(context),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
        ],
        onChanged: busy
            ? null
            : (value) => setState(() => _status = value ?? _status),
      ),
      if (tracker.scores)
        DropdownButtonFormField<int>(
          initialValue: _rating,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Score'),
          items: [
            const DropdownMenuItem(
              value: 0,
              child: Text('No change', overflow: TextOverflow.ellipsis),
            ),
            for (var n = 1; n <= 10; n++)
              DropdownMenuItem(value: n, child: Text('$n / 10')),
          ],
          onChanged: busy
              ? null
              : (value) => setState(() => _rating = value ?? 0),
        ),
      FilledButton(
        onPressed: busy ? null : _send,
        child: const Text('Send update'),
      ),
      if (saved != null)
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Automatic updates'),
          value: _link.automatic,
          onChanged: busy ? null : _auto,
        ),
      OutlinedButton(
        onPressed: busy
            ? null
            : () => run(
                () => widget.manage.refresh(tracker, widget.book.id),
                close: true,
              ),
        child: const Text('Refresh entry'),
      ),
      TextButton(
        onPressed: busy ? null : _unlink,
        child: const Text('Unlink book'),
      ),
    ]);
  }
}
