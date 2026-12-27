part of 'tracking_page.dart';

/// These routes are pushed independently of TrackingPage. Keep their
/// service fixed, and retire only this stack if the owner changes.
class _TrackerSyncRoutes {
  GlobalKey<_TrackedBooksPageState>? books;
  final _routes = <ModalRoute<dynamic>>{};
  bool expired = false;

  void remember(ModalRoute<dynamic> route) {
    if (expired) {
      _remove(route);
    } else if (_routes.add(route)) {
      unawaited(
        route.popped.then<void>((_) {
          _routes.remove(route);
        }),
      );
    }
  }

  Future<void> open(BuildContext context, Widget page) async {
    if (expired) return;
    final route = MaterialPageRoute<void>(builder: (_) => page);
    remember(route);
    await Navigator.of(context).push<void>(route);
  }

  void _remove(ModalRoute<dynamic> route) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  void expire() {
    if (expired) return;
    expired = true;
    books?.currentState?._expire();
    for (final route in _routes.toList().reversed) {
      _remove(route);
    }
    _routes.clear();
  }
}

class _TrackingSyncPage extends StatefulWidget {
  const _TrackingSyncPage(this.service, this.sync, this.routes);
  final TrackingService service;
  final TrackerSync sync;
  final _TrackerSyncRoutes routes;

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
  bool _historyChanged = false;
  bool _busy = false;
  int _session = 0;
  Record? _owners;
  Listenable? _privacy;
  late VoidCallback _watchPrivacy;
  ModalRoute<dynamic>? _approval;
  bool get _current => mounted && !widget.routes.expired;
  bool get _active =>
      _current &&
      ModalRoute.isCurrentOf(context) == true &&
      SecurityScope.maybeOf(context)?.sealed != true;

  void _retireApproval() {
    _session++;
    final route = _approval;
    _approval = null;
    if (route != null) widget.routes._remove(route);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    final owners = (security, reading);
    if (_owners == owners) return;
    if (_owners != null) {
      _privacy?.removeListener(_watchPrivacy);
      _retireApproval();
    }
    _owners = owners;
    // A lock followed by unlock can happen within a single frame. Retire
    // just the decision, retaining the user's policy draft and history.
    Record privacy() => (
      security?.coverSession,
      security?.sealed,
      security?.session.adultLocked,
      reading?.incognito,
    );
    var before = privacy();
    _watchPrivacy = () {
      final next = privacy();
      if (before == next) return;
      before = next;
      _retireApproval();
    };
    _privacy = Listenable.merge([security, reading])..addListener(_watchPrivacy);
  }

  @override
  void dispose() {
    _privacy?.removeListener(_watchPrivacy);
    _retireApproval();
    super.dispose();
  }

  Future<bool> _confirm(String title, String detail, String action) async {
    if (!_active || _approval != null) return false;
    final session = _session;
    final routes = widget.routes;
    try {
      final approved = await confirmReaderAction(
        context,
        title,
        detail,
        action: action,
        onRoute: (route) {
          if (!mounted || session != _session || routes.expired) {
            routes._remove(route);
          } else {
            _approval = route;
            routes.remember(route);
          }
        },
      );
      return approved && session == _session && _active;
    } finally {
      if (session == _session) _approval = null;
    }
  }

  @override
  void initState() {
    super.initState();
    _update();
    _loadAccounts();
  }

  @override
  void didUpdateWidget(_TrackingSyncPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.sync, oldWidget.sync) ||
        !identical(widget.service, oldWidget.service)) {
      _retireApproval();
    }
    if (!identical(widget.sync, oldWidget.sync)) {
      _policy = null;
      _draft = null;
      _failuresOnly = false;
      _busy = false;
      _update();
    }
    if (!identical(widget.service, oldWidget.service)) {
      _accounts = const [];
      _loadingAccounts = false;
      _loadAccounts();
    }
  }

  Future<void> _loadAccounts() async {
    if (_loadingAccounts || !_current) return;
    final service = widget.service;
    bool current() => _current && identical(widget.service, service);
    setState(() {
      _accountIssue = null;
      _loadingAccounts = true;
    });
    try {
      final accounts = await service.accounts();
      if (current()) _accounts = accounts;
    } catch (error) {
      if (current()) {
        _accounts = const [];
        _accountIssue = _failure(error);
      }
    } finally {
      if (current()) setState(() => _loadingAccounts = false);
    }
  }

  void _showPolicy(TrackerPolicy policy) {
    _policy = policy;
    if (_draft != null && _proposed(policy) == policy) _draft = null;
    if (!policy.history.any((event) => !event.success)) _failuresOnly = false;
  }

  Future<void> _update({
    ({TrackerPolicy expected, TrackerPolicy next})? save,
    TrackerPolicy? clear,
  }) async {
    final expected = save?.expected ?? clear;
    if (!_current ||
        _busy ||
        expected != null && (!_active || _policy != expected)) {
      return;
    }
    final sync = widget.sync;
    bool current() => _current && identical(widget.sync, sync);
    setState(() {
      _busy = true;
      _issue = null;
      _historyChanged = false;
    });
    try {
      final TrackerPolicy policy;
      if (save != null) {
        policy = sync is ReviewedTrackerSync
            ? await sync.saveSyncPolicy(
                expected: save.expected,
                policy: save.next,
              )
            : await sync.syncPolicy(action: 'save', policy: save.next);
      } else if (clear != null) {
        policy = sync is ReviewedTrackerSync
            ? await sync.clearSyncHistory(expected: clear)
            : await sync.syncPolicy(action: 'clear');
      } else {
        policy = await sync.syncPolicy();
      }
      if (!current()) return;
      if (save != null) _draft = null;
      _showPolicy(policy);
    } catch (error) {
      if (!current()) return;
      if (save != null) {
        final old = save.expected;
        final next = save.next;
        _draft = (
          enabled: old.enabled == next.enabled ? null : next.enabled,
          minutes: old.minutes == next.minutes ? null : next.minutes,
          wifi: old.wifi == next.wifi ? null : next.wifi,
        );
      }
      _issue = _failure(error);
      if (expected == null) {
        _policy = null;
      } else if (_issue == TrackIssue.stale || _issue == TrackIssue.conflict) {
        // Refresh the displayed snapshot only. A clear must never be replayed
        // against attempts that arrived after the confirmation.
        try {
          final latest = await sync.syncPolicy();
          if (!current()) return;
          _showPolicy(latest);
          if (clear != null) {
            _issue = null;
            _historyChanged = true;
          }
        } catch (reloadError) {
          if (!current()) return;
          _policy = null;
          _issue = _failure(reloadError);
        }
      }
    } finally {
      if (current()) setState(() => _busy = false);
    }
  }

  String _policyIssue(AppStrings s, TrackIssue issue) => switch (issue) {
    TrackIssue.stale || TrackIssue.conflict => s.cloudStale,
    _ => _message(s, issue),
  };

  TrackerPolicy _proposed(TrackerPolicy current) => (
    enabled: _draft?.enabled ?? current.enabled,
    minutes: _draft?.minutes ?? current.minutes,
    wifi: _draft?.wifi ?? current.wifi,
    history: current.history,
  );

  Future<void> _save(
    TrackerPolicy shown, {
    bool? enabled,
    int? minutes,
    bool? wifi,
  }) async {
    if (_busy || !_active || _policy != shown) return;
    final sync = widget.sync;
    final session = _session;
    final retry = _draft != null;
    if (retry) {
      // Only carry the rejected field over to the latest local settings.
      await _update();
      if (!mounted ||
          session != _session ||
          !_active ||
          !identical(widget.sync, sync) ||
          _policy == null ||
          _draft == null) {
        return;
      }
    }
    final old = retry ? _policy! : shown;
    final next = retry
        ? _proposed(old)
        : (
            enabled: enabled ?? old.enabled,
            minutes: minutes ?? old.minutes,
            wifi: wifi ?? old.wifi,
            history: old.history,
          );
    if (next == old) return;
    if (retry ||
        next.enabled && !old.enabled ||
        !next.wifi && old.wifi ||
        next.minutes < old.minutes) {
      final s = context.l10n;
      final review = [
        s.trackingExtraConsent,
        if (retry) ...[
          [s.trackingExtraSettings, _settingsSummary(s, old)].join('\n'),
          [s.libraryCareTrackingDraft, _settingsSummary(s, next)].join('\n'),
        ] else
          _settingsSummary(s, next),
      ];
      if (!await _confirm(
            s.trackingExtraAuto,
            review.join('\n\n'),
            s.save,
          ) ||
          session != _session ||
          !_active ||
          !identical(widget.sync, sync) ||
          _policy != old) {
        return;
      }
    }
    await _update(save: (expected: old, next: next));
  }

  String _settingsSummary(AppStrings s, TrackerPolicy value) => [
    s.communityPair(
      s.trackingExtraAuto,
      value.enabled ? s.enabled : s.disabled,
    ),
    s.communityPair(
      s.trackingExtraInterval,
      value.minutes == 0
          ? s.trackingExtraImmediate
          : s.communityMinutes(value.minutes),
    ),
    s.communityPair(s.trackingExtraWifi, value.wifi ? s.enabled : s.disabled),
  ].join('\n');

  Future<void> _manual(TrackerInfo account) async {
    if (_busy || _loadingAccounts || !_active) return;
    final service = widget.service;
    final sync = widget.sync;
    final key = GlobalKey<_TrackedBooksPageState>();
    widget.routes.books = key;
    await widget.routes.open(
      context,
      _TrackedBooksPage(
        key: key,
        account: account,
        service: service,
        sync: sync,
      ),
    );
    if (!_active || !identical(widget.service, service)) return;
    await Future.wait<void>([_loadAccounts(), _update()]);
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
        event.success
            ? s.libraryCareTrackingSuccess
            : s.libraryCareTrackingFailed,
      ),
      subtitle: Text(
        [
          event.automatic ? s.trackingExtraAuto : s.trackingExtraManual,
          _time(event),
        ].join('\n'),
      ),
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
        Text(
          s.trackingExtraLast,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (_historyChanged)
          Semantics(liveRegion: true, child: Text(s.cloudStale)),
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
                    onSelected: (value) =>
                        setState(() => _failuresOnly = value),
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
                    if (!_active || _policy != policy) return;
                    final sync = widget.sync;
                    final failed = events
                        .where((event) => !event.success)
                        .length;
                    final session = _session;
                    final confirmed = await _confirm(
                      s.trackingExtraClear,
                      [
                        s.trackingExtraClearHint,
                        s.communityPair(
                          s.trackingExtraHistory,
                          s.formatNumber(events.length),
                        ),
                        s.communityPair(
                          s.libraryCareTrackingFailed,
                          s.formatNumber(failed),
                        ),
                        s.communityPair(
                          s.trackingExtraLast,
                          _time(events.first),
                        ),
                      ].join('\n\n'),
                      s.remove,
                    );
                    if (confirmed &&
                        session == _session &&
                        _active &&
                        identical(widget.sync, sync) &&
                        _draft == null &&
                        _policy == policy) {
                      await _update(clear: policy);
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
      (account) =>
          account.connected && !account.unreadable && account.count > 0,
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
                if (_issue case final issue?
                    when _draft == null || policy == null)
                  ActionTile(
                    icon: Icons.refresh_rounded,
                    title: s.retry,
                    subtitle: _policyIssue(s, issue),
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
                    if (_issue case final issue?) Text(_policyIssue(s, issue)),
                    Wrap(
                      spacing: Space.sm,
                      children: [
                        FilledButton.tonal(
                          onPressed: _busy ? null : () => _save(policy),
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
                    onChanged: editing
                        ? (v) => _save(policy, enabled: v)
                        : null,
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
                            : (v) => _save(policy, minutes: v),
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
                        : (v) => _save(policy, wifi: v),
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
                if (policy != null) ...[const Divider(), _history(policy)],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
