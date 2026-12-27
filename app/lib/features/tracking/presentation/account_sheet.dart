part of 'tracking_page.dart';

class _Connect extends StatefulWidget {
  const _Connect(this.info, this.service, this.browser, {super.key});
  final TrackerInfo info;
  final TrackingService service;
  final TrackerBrowser browser;

  @override
  State<_Connect> createState() => _ConnectState();
}

class _ConnectState extends _TrackerSheet<_Connect> {
  final _token = TextEditingController();
  final _client = TextEditingController();
  final _clientSecret = TextEditingController();
  final _authCode = TextEditingController();
  final _kitsuUser = TextEditingController();
  final _kitsuPass = TextEditingController();
  final _server = TextEditingController();
  bool _waiting = false;

  @override
  void _expire() {
    widget.browser.cancel();
    super._expire();
  }

  @override
  void dispose() {
    for (final controller in [
      _token,
      _client,
      _clientSecret,
      _authCode,
      _kitsuUser,
      _kitsuPass,
      _server,
    ]) {
      controller.clear();
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _authorize() => run(() async {
    _waiting = true;
    try {
      final connected = await widget.browser.authorize(
        widget.info.tracker,
        clientId: _client.text,
        reply: context.l10n.trackerCallback,
      );
      if (connected && mounted && active) Navigator.pop(context, true);
    } finally {
      _waiting = false;
    }
  });

  Future<void> _signInKitsu() => runAndClose(
    () => widget.service.connect(
      widget.info.tracker,
      TrackingMethod.kitsuPassword,
      username: _kitsuUser.text,
      secret: _take(_kitsuPass),
    ),
  );

  Future<void> _exchangeAniListCode() => runAndClose(
    () => widget.service.connect(
      widget.info.tracker,
      TrackingMethod.aniListCode,
      clientId: _client.text,
      secret: _take(_clientSecret),
      code: _take(_authCode),
    ),
  );

  Future<void> _connect() => run(() async {
    final tracker = widget.info.tracker;
    String? origin;
    if (tracker == Tracker.myNovelList) {
      origin = await widget.service.origin(_server.text);
      if (!mounted || !active) return;
      final strings = context.l10n;
      final approved = await _confirm(
        strings.trackerTrustTitle,
        strings.trackerTrustBody(origin),
        strings.trackerTrustConnect,
      );
      if (!approved || !mounted || !active) return;
    }
    await widget.service.connect(
      tracker,
      TrackingMethod.token,
      secret: _take(_token),
      origin: origin,
    );
    if (mounted && active) Navigator.pop(context, true);
  });

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final info = widget.info;
    final tracker = info.tracker;
    final name = tracker.display(strings);
    final tokenLabel = switch (tracker) {
      Tracker.mangaUpdates => strings.trackerSessionToken,
      Tracker.myNovelList => strings.apiToken,
      _ => strings.cloudAccessToken,
    };
    return panel(strings.trackerConnect(name), [
      if (tracker == Tracker.myNovelList) ...[
        Text(strings.trackerUseCustom),
        _credentialField(
          'tracking-server',
          strings.trackerHttpsServer,
          _server,
          busy: busy,
          obscure: false,
          keyboardType: TextInputType.url,
        ),
      ] else
        Text(strings.trackerVerifyToken(name, info.destination(strings))),
      if (tracker == Tracker.kitsu)
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text(strings.trackerKitsuSignIn),
          children: [
            Text(strings.trackerKitsuHint(info.destination(strings))),
            const SizedBox(height: Space.md),
            _credentialField(
              'kitsu-username',
              strings.trackerKitsuUsername,
              _kitsuUser,
              busy: busy,
              obscure: false,
              keyboardType: TextInputType.emailAddress,
            ),
            const SizedBox(height: Space.sm),
            _credentialField(
              'kitsu-password',
              strings.trackerKitsuPassword,
              _kitsuPass,
              busy: busy,
            ),
            const SizedBox(height: Space.sm),
            OutlinedButton(
              key: const Key('kitsu-signin-btn'),
              onPressed: busy ? null : _signInKitsu,
              child: Text(strings.trackerKitsuConnect),
            ),
          ],
        ),
      if (info.redirect case final redirect?)
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          enabled: !_waiting,
          title: Text(strings.trackerBrowser),
          children: [
            Text(strings.trackerRegister),
            SelectableText(redirect, textDirection: TextDirection.ltr),
            if (info.registration case final address?)
              TextButton(
                onPressed: busy
                    ? null
                    : () => run(() => widget.browser.register(address)),
                child: Text(strings.trackerDeveloperSettings),
              ),
            _credentialField(
              'tracker-client',
              strings.trackerClientId,
              _client,
              busy: busy,
              obscure: false,
            ),
            const SizedBox(height: Space.md),
            Text(
              tracker == Tracker.aniList
                  ? strings.trackerAniListHint
                  : strings.trackerMyAnimeListHint,
            ),
            const SizedBox(height: Space.sm),
            OutlinedButton(
              onPressed: busy ? null : _authorize,
              child: Text(strings.trackerOpen(name)),
            ),
            if (tracker == Tracker.aniList) ...[
              const SizedBox(height: Space.md),
              _credentialField(
                'anilist-secret',
                strings.trackerSecret,
                _clientSecret,
                busy: busy,
              ),
              const SizedBox(height: Space.sm),
              _credentialField(
                'anilist-code',
                strings.trackerCode,
                _authCode,
                busy: busy,
              ),
              const SizedBox(height: Space.sm),
              OutlinedButton(
                key: const Key('anilist-exchange-btn'),
                onPressed: busy ? null : _exchangeAniListCode,
                child: Text(strings.trackerExchange),
              ),
            ],
            if (_waiting) ...[
              Semantics(liveRegion: true, child: Text(strings.trackerPending)),
              TextButton(
                onPressed: widget.browser.cancel,
                child: Text(strings.cancel),
              ),
            ],
          ],
        ),
      if (info.supportsRefresh)
        _RefreshTokenFields(info, widget.service, busy, runAndClose),
      _credentialField('tracking-token', tokenLabel, _token, busy: busy),
      FilledButton(
        onPressed: busy ? null : _connect,
        child: Text(strings.connect),
      ),
    ]);
  }
}

class _RefreshTokenFields extends StatefulWidget {
  const _RefreshTokenFields(this.info, this.service, this.busy, this.submit);
  final TrackerInfo info;
  final TrackingService service;
  final bool busy;
  final Future<void> Function(Future<void> Function()) submit;

  @override
  State<_RefreshTokenFields> createState() => _RefreshTokenFieldsState();
}

class _RefreshTokenFieldsState extends State<_RefreshTokenFields> {
  final _refresh = TextEditingController();
  final _client = TextEditingController();

  @override
  void dispose() {
    _refresh.clear();
    _refresh.dispose();
    _client.dispose();
    super.dispose();
  }

  Future<void> _refreshToken() => widget.submit(
    () => widget.service.connect(
      widget.info.tracker,
      TrackingMethod.refresh,
      clientId: _client.text,
      secret: _take(_refresh),
      replaceRevision: widget.info.connected ? widget.info.revision : null,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final tracker = widget.info.tracker;
    final connected = widget.info.connected;
    final prefix = connected ? 'manage-refresh' : 'tracker-refresh';
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text(
        connected
            ? strings.trackerRefreshConnected
            : strings.trackerRefreshExisting,
      ),
      children: [
        if (tracker == Tracker.myAnimeList) ...[
          _credentialField(
            '$prefix-client',
            strings.trackerMalClient,
            _client,
            busy: widget.busy,
            obscure: false,
          ),
          const SizedBox(height: Space.sm),
        ],
        _credentialField(
          '$prefix-token',
          strings.cloudRefreshToken,
          _refresh,
          busy: widget.busy,
        ),
        const SizedBox(height: Space.sm),
        if (connected)
          FilledButton.tonal(
            key: Key('$prefix-btn'),
            onPressed: widget.busy ? null : _refreshToken,
            child: Text(strings.trackerUpdateToken),
          )
        else
          OutlinedButton(
            key: Key('$prefix-btn'),
            onPressed: widget.busy ? null : _refreshToken,
            child: Text(strings.trackerRefresh(tracker.display(strings))),
          ),
      ],
    );
  }
}

class _ManageAccount extends StatefulWidget {
  const _ManageAccount(this.info, this.service, {super.key});
  final TrackerInfo info;
  final TrackingService service;
  @override
  State<_ManageAccount> createState() => _ManageAccountState();
}

class _ManageAccountState extends _TrackerSheet<_ManageAccount> {
  Future<void> _disconnect() async {
    final strings = context.l10n;
    final info = widget.info;
    final approved = await _confirm(
      strings.trackerDisconnect(info.tracker.display(strings)),
      info.unreadable
          ? strings.trackerDisconnectUnknown
          : [
              info.identity(strings),
              strings.trackerLinked(info.count),
              strings.trackerDisconnectDetail,
            ].join('\n\n'),
      strings.disconnect,
    );
    if (approved) {
      await runAndClose(
        () => widget.service.change(info, TrackingAction.disconnect),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = widget.info;
    final strings = context.l10n;
    return panel(info.tracker.display(strings), [
      if (!info.unreadable) ...[
        Text(strings.trackerConnectedAs(info.name)),
        if (info.host case final host? when host.isNotEmpty)
          Text(host, textDirection: TextDirection.ltr),
        Text(strings.trackerLinked(info.count)),
      ],
      if (info.unreadable)
        Text(strings.trackerUnreadable)
      else if (info.issue case final issue?)
        Text(_message(strings, issue)),
      if (info.supportsRefresh)
        _RefreshTokenFields(info, widget.service, blocked, runAndClose),
      if (info.unreadable)
        FilledButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: Text(strings.retry),
        ),
      OutlinedButton(
        onPressed: blocked ? null : _disconnect,
        child: Text(strings.disconnect),
      ),
    ]);
  }
}
