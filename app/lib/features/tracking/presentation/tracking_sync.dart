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
  ({bool? enabled, int? minutes, bool? wifi})? _draft;
  List<TrackerInfo> _accounts = const [];
  TrackIssue? _issue;
  TrackIssue? _accountIssue;
  bool _loadingAccounts = false;
  bool _failuresOnly = false;
  bool _busy = false;
  bool get _active => mounted && ModalRoute.isCurrentOf(context) == true;

  @override
  void initState() {
    super.initState();
    _update();
    _loadAccounts();
  }

  Future<void> _loadAccounts() async {
    if (_loadingAccounts) return;
    setState(() {
      _accountIssue = null;
      _loadingAccounts = true;
    });
    try {
      final accounts = await widget.service.accounts();
      if (mounted) _accounts = accounts;
    } catch (error) {
      if (mounted) {
        _accounts = const [];
        _accountIssue = _failure(error);
      }
    } finally {
      if (mounted) setState(() => _loadingAccounts = false);
    }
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
      if (save != null ||
          (_draft != null && _proposed(policy) == policy)) {
        _draft = null;
      }
      if (!policy.history.any((event) => !event.success)) _failuresOnly = false;
    } catch (error) {
      if (!mounted) return;
      final old = _policy;
      if (save != null && old != null) {
        _draft = (
          enabled: old.enabled == save.enabled ? null : save.enabled,
          minutes: old.minutes == save.minutes ? null : save.minutes,
          wifi: old.wifi == save.wifi ? null : save.wifi,
        );
      }
      if (save == null && !clear) _policy = null;
      _issue = _failure(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  TrackerPolicy _proposed(TrackerPolicy current) => (
    enabled: _draft?.enabled ?? current.enabled,
    minutes: _draft?.minutes ?? current.minutes,
    wifi: _draft?.wifi ?? current.wifi,
    history: current.history,
  );

  Future<void> _save({bool? enabled, int? minutes, bool? wifi}) async {
    if (_busy || !_active || _policy == null) return;
    if (_draft != null) {
      // Re-read local policy before retrying only the rejected field.
      await _update();
      if (!_active || _policy == null || _draft == null) return;
    }
    final old = _policy!;
    final next = _draft != null ? _proposed(old) : (
      enabled: enabled ?? old.enabled,
      minutes: minutes ?? old.minutes,
      wifi: wifi ?? old.wifi,
      history: old.history,
    );
    if (next.enabled && !old.enabled ||
        !next.wifi && old.wifi ||
        next.minutes < old.minutes) {
      final s = context.l10n;
      if (!await confirmReaderAction(
            context,
            s.trackingExtraAuto,
            [s.trackingExtraConsent, _settingsSummary(s, next)].join('\n\n'),
            action: s.save,
          ) ||
          !_active || _policy != old) {
        return;
      }
    }
    await _update(save: next);
  }

  String _settingsSummary(AppStrings s, TrackerPolicy value) => [
    s.communityPair(s.trackingExtraAuto, value.enabled ? s.enabled : s.disabled),
    s.communityPair(
      s.trackingExtraInterval,
      value.minutes == 0 ? s.trackingExtraImmediate : s.communityMinutes(value.minutes),
    ),
    s.communityPair(s.trackingExtraWifi, value.wifi ? s.enabled : s.disabled),
  ].join('\n');

  Future<void> _manual(TrackerInfo account) async {
    if (_busy || _loadingAccounts || !_active) return;
    final service = widget.service;
    final sync = widget.sync;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _TrackedBooksPage(
          account: account,
          service: service,
          sync: sync,
        ),
      ),
    );
    if (!_active || !identical(widget.service, service)) return;
    _loadAccounts();
    await _update();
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

  Widget _attempt(TrackerEvent event) {
    final s = context.l10n;
    return ListTile(
      leading: Icon(
        event.success ? Icons.check_circle_outline : Icons.error_outline,
        color: event.success ? null : Theme.of(context).colorScheme.error,
      ),
      title: Text(
        event.success ? s.libraryCareTrackingSuccess : s.libraryCareTrackingFailed,
      ),
      subtitle: Text([
        event.automatic ? s.trackingExtraAuto : s.trackingExtraManual,
        _time(event),
      ].join('\n')),
    );
  }

  Widget _history(TrackerPolicy policy) {
    final s = context.l10n;
    final events = policy.history;
    final results = _failuresOnly
        ? events.where((event) => !event.success).toList(growable: false)
        : events;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(s.trackingExtraLast, style: Theme.of(context).textTheme.titleMedium),
        if (events.isEmpty)
          Text(s.trackingExtraNone)
        else ...[
          _attempt(events.first),
          ExpansionTile(
            key: const PageStorageKey('tracking-history'),
            title: Text(s.trackingExtraHistory),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (events.any((event) => !event.success)) ...[
                Text(s.libraryCareTrackingHistoryHint),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FilterChip(
                    label: Text(s.libraryCareTrackingFailures),
                    selected: _failuresOnly,
                    onSelected: (value) => setState(() => _failuresOnly = value),
                  ),
                ),
              ],
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * .45,
                ),
                child: ListView.builder(
                  key: ValueKey(_failuresOnly),
                  primary: false,
                  shrinkWrap: true,
                  itemCount: results.length,
                  itemBuilder: (_, index) => _attempt(results[index]),
                ),
              ),
            ],
          ),
          TextButton(
            onPressed: _busy || _draft != null
                ? null
                : () async {
                    final confirmed = await confirmReaderAction(
                      context,
                      s.trackingExtraClear,
                      s.trackingExtraClearHint,
                      action: s.remove,
                    );
                    if (confirmed && _active && _policy == policy) {
                      await _update(clear: true);
                    }
                  },
            child: Text(s.trackingExtraClear),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final policy = _policy;
    final editing = !_busy && _draft == null;
    final wifiSupported =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    final linked = _accounts.where(
      (account) => account.connected && !account.unreadable && account.count > 0,
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(s.trackingExtraSettings),
        actions: [
          IconButton(
            tooltip: s.refresh,
            onPressed: _busy || _loadingAccounts
                ? null
                : () {
                    _loadAccounts();
                    _update();
                  },
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: Space.rail),
            child: ListView(
              padding: const EdgeInsets.all(Space.page),
              children: [
                if (_busy) const LinearProgressIndicator(),
                if (_issue case final issue? when _draft == null || policy == null)
                  ActionTile(
                    icon: Icons.refresh_rounded,
                    title: s.retry,
                    subtitle: _message(s, issue),
                    onTap: _busy ? null : () => _update(),
                  ),
                if (policy != null) ...[
                  if (_draft != null) ...[
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        s.libraryCareTrackingDraft,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    Text(_settingsSummary(s, _proposed(policy))),
                    if (_issue case final issue?) Text(_message(s, issue)),
                    Wrap(
                      spacing: Space.sm,
                      children: [
                        FilledButton.tonal(
                          onPressed: _busy ? null : () => _save(),
                          child: Text(s.retry),
                        ),
                        TextButton(
                          onPressed: _busy
                              ? null
                              : () => setState(() {
                                  _draft = null;
                                  _issue = null;
                                }),
                          child: Text(s.libraryCareTrackingDiscard),
                        ),
                      ],
                    ),
                  ],
                  SwitchListTile.adaptive(
                    title: Text(s.trackingExtraAuto),
                    subtitle: Text(s.trackingExtraConsent),
                    value: policy.enabled,
                    onChanged: editing ? (v) => _save(enabled: v) : null,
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
                          for (final m in {
                            0,
                            15,
                            30,
                            60,
                            180,
                            360,
                            720,
                            1440,
                            policy.minutes,
                          })
                            DropdownMenuItem(
                              value: m,
                              child: Text(
                                m == 0
                                    ? s.trackingExtraImmediate
                                    : s.communityMinutes(m),
                              ),
                            ),
                        ],
                        onChanged: !editing || !policy.enabled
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
                    onChanged: !editing || (!wifiSupported && !policy.wifi)
                        ? null
                        : (v) => _save(wifi: v),
                  ),
                  const Divider(),
                ],
                Text(
                  s.trackingExtraManual,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                Text(s.trackingExtraReview),
                if (_loadingAccounts)
                  LinearProgressIndicator(semanticsLabel: s.loading)
                else if (_accountIssue case final issue?)
                  ActionTile(
                    icon: Icons.refresh_rounded,
                    title: s.retry,
                    subtitle: _message(s, issue),
                    onTap: _loadAccounts,
                  )
                else if (linked.isEmpty)
                  Text(s.trackingExtraEmpty)
                else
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
                if (policy != null) ...[
                  const Divider(),
                  _history(policy),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
