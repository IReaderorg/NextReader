part of 'tracking_page.dart';

class _TrackingSyncPage extends StatefulWidget {
  const _TrackingSyncPage(this.service, this.sync);
  final TrackingService service;
  final TrackerSync sync;

  @override
  State<_TrackingSyncPage> createState() => _TrackingSyncPageState();
}

class _TrackingSyncPageState extends State<_TrackingSyncPage> {
  TrackerPolicy? _policy;
  List<TrackerInfo> _accounts = const [];
  TrackIssue? _issue;
  bool _busy = false;
  bool get _active => mounted && ModalRoute.isCurrentOf(context) == true;

  @override
  void initState() {
    super.initState();
    _update();
  }

  Future<void> _update({TrackerPolicy? save, bool clear = false}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _issue = null;
    });
    try {
      final policy = await widget.sync.syncPolicy(
        action: clear
            ? 'clear'
            : save == null
            ? 'load'
            : 'save',
        policy: save,
      );
      if (!mounted) return;
      _policy = policy;
      if (save == null && !clear) {
        _accounts = await widget.service.accounts();
      }
    } on TrackingFailure catch (failure) {
      _issue = failure.issue;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save({bool? enabled, int? minutes, bool? wifi}) async {
    final old = _policy!;
    if (enabled == true ||
        wifi == false ||
        (minutes ?? old.minutes) < old.minutes) {
      final s = context.l10n;
      if (!await confirmReaderAction(
            context,
            s.trackingExtraAuto,
            s.trackingExtraConsent,
            action: s.save,
          ) ||
          !_active || _policy != old) {
        return;
      }
    }
    await _update(
      save: (
        enabled: enabled ?? old.enabled,
        minutes: minutes ?? old.minutes,
        wifi: wifi ?? old.wifi,
        history: old.history,
      ),
    );
  }

  Future<void> _manual(TrackerInfo account) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final books = await widget.sync.linked(account);
      if (!_active) return;
      final s = context.l10n;
      if (books.isEmpty) {
        notify(context, s.trackingExtraEmpty);
        return;
      }
      final selected = await Navigator.of(context).push<TrackedBook>(
        MaterialPageRoute(
          builder: (context) => Scaffold(
            appBar: AppBar(title: Text(account.tracker.display(context.l10n))),
            body: SafeArea(
              child: ListView.builder(
                itemCount: books.length + 1,
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return Padding(
                      padding: const EdgeInsets.all(Space.page),
                      child: Text(account.identity(context.l10n)),
                    );
                  }
                  final book = books[index - 1];
                  return ListTile(
                    title: Text(book.title),
                    subtitle: Text(context.l10n.trackerLocalProgress(
                      book.chapter,
                      book.chapterCount,
                    )),
                    trailing: const Icon(Icons.arrow_forward_rounded),
                    onTap: () => Navigator.pop(context, book),
                  );
                },
              ),
            ),
          ),
        ),
      );
      if (selected == null || !_active) return;
      final fresh = await widget.service.accounts(bookId: selected.id);
      if (!_active) return;
      final current = fresh.where((a) => a.tracker == account.tracker).firstOrNull;
      if (current == null || !current.connected || current.unreadable ||
          current.name != account.name || current.host != account.host ||
          current.revision != account.revision || current.link == null) {
        notify(context, context.l10n.trackerStale);
        return;
      }
      await sheet<bool>(
        context,
        _EditTracking(
          current,
          widget.service,
          TrackingBook(
            id: selected.id,
            title: selected.title,
            chapter: selected.chapter,
            chapterCount: selected.chapterCount,
          ),
        ),
      );
    } on TrackingFailure catch (failure) {
      if (mounted) notify(context, _message(context.l10n, failure.issue));
    } finally {
      if (mounted) {
        _busy = false;
        await _update();
      }
    }
  }

  String _time(TrackerEvent event) {
    final local = MaterialLocalizations.of(context);
    return [
      local.formatMediumDate(event.at),
      local.formatTimeOfDay(
        TimeOfDay.fromDateTime(event.at),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      ),
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final policy = _policy;
    final wifiSupported =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    final linked = _accounts.where(
      (account) => account.connected && !account.unreadable && account.count > 0,
    );
    return Scaffold(
      appBar: AppBar(title: Text(s.trackingExtraSettings)),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: Space.rail),
            child: ListView(
              padding: const EdgeInsets.all(Space.page),
              children: [
                if (_busy) const LinearProgressIndicator(),
                if (_issue case final issue?)
                  ActionTile(
                    icon: Icons.refresh_rounded,
                    title: s.retry,
                    subtitle: _message(s, issue),
                    onTap: _busy ? null : () => _update(),
                  ),
                if (policy != null) ...[
                  SwitchListTile.adaptive(
                    title: Text(s.trackingExtraAuto),
                    subtitle: Text(s.trackingExtraConsent),
                    value: policy.enabled,
                    onChanged: _busy ? null : (v) => _save(enabled: v),
                  ),
                  InputDecorator(
                    decoration: InputDecoration(
                      labelText: s.trackingExtraInterval,
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<int>(
                        value: policy.minutes,
                        isExpanded: true,
                        items: [
                          for (final m in const [
                            0,
                            15,
                            30,
                            60,
                            180,
                            360,
                            720,
                            1440,
                          ])
                            DropdownMenuItem(
                              value: m,
                              child: Text(
                                m == 0
                                    ? s.trackingExtraImmediate
                                    : s.communityMinutes(m),
                              ),
                            ),
                        ],
                        onChanged: _busy || !policy.enabled
                            ? null
                            : (v) => _save(minutes: v),
                      ),
                    ),
                  ),
                  Text(s.trackingExtraIntervalHint),
                  SwitchListTile.adaptive(
                    title: Text(s.trackingExtraWifi),
                    subtitle: wifiSupported
                        ? null
                        : Text(s.trackingExtraUnsupported),
                    value: policy.wifi,
                    onChanged: _busy || (!wifiSupported && !policy.wifi)
                        ? null
                        : (v) => _save(wifi: v),
                  ),
                  const Divider(),
                  Text(
                    s.trackingExtraManual,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  Text(s.trackingExtraReview),
                  if (linked.isEmpty) Text(s.trackingExtraEmpty),
                  for (final account in linked)
                    ActionTile(
                      icon: Icons.menu_book_rounded,
                      title: account.tracker.display(s),
                      subtitle: s.trackerAccount(
                        account.name,
                        s.trackerLinked(account.count),
                      ),
                      onTap: _busy ? null : () => _manual(account),
                    ),
                  const Divider(),
                  ListTile(
                    title: Text(s.trackingExtraLast),
                    subtitle: Text(
                      policy.history.isEmpty
                          ? s.trackingExtraNone
                          : _time(policy.history.first),
                    ),
                  ),
                  if (policy.history.isNotEmpty) ...[
                    ExpansionTile(
                      title: Text(s.trackingExtraHistory),
                      children: [
                        for (final event in policy.history)
                          ListTile(
                            title: Text(
                              event.automatic
                                  ? s.trackingExtraAuto
                                  : s.trackingExtraManual,
                            ),
                            subtitle: Text(_time(event)),
                            trailing: Icon(
                              event.success
                                  ? Icons.check_circle_outline
                                  : Icons.error_outline,
                              semanticLabel: event.success
                                  ? s.done
                                  : s.trackerLoadFailed,
                            ),
                          ),
                      ],
                    ),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () async {
                              final confirmed = await confirmReaderAction(
                                context,
                                s.trackingExtraClear,
                                s.trackingExtraClearHint,
                                action: s.remove,
                              );
                              if (confirmed && mounted) {
                                await _update(clear: true);
                              }
                            },
                      child: Text(s.trackingExtraClear),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
