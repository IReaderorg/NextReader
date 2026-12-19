part of 'tracking_page.dart';

class _Connect extends StatefulWidget {
  const _Connect(this.tracker, this.manage, this.auth);
  final Tracker tracker;
  final ManageTracking manage;
  final SignIn auth;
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
  final _refresh = TextEditingController();
  final _server = TextEditingController();

  @override
  void dispose() {
    widget.auth.cancel();
    _token.clear();
    _token.dispose();
    _client.dispose();
    _clientSecret.clear();
    _clientSecret.dispose();
    _authCode.clear();
    _authCode.dispose();
    _kitsuUser.dispose();
    _kitsuPass.clear();
    _kitsuPass.dispose();
    _refresh.clear();
    _refresh.dispose();
    _server.dispose();
    super.dispose();
  }

  Future<void> _authorize() => run(() async {
    final token = await widget.auth.authorize(
      widget.tracker,
      _client.text.trim(),
    );
    if (!mounted || token == null) return;
    await widget.manage.connect(widget.tracker, token);
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context, true);
    }
  });

  Future<void> _signInKitsu() => run(() async {
    final token = await widget.auth.signInWithPassword(
      widget.tracker,
      username: _kitsuUser.text.trim(),
      password: _kitsuPass.text,
    );
    _kitsuPass.clear();
    if (!mounted) return;
    await widget.manage.connect(widget.tracker, token);
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context, true);
    }
  });

  Future<void> _exchangeAniListCode() => run(() async {
    final token = await widget.auth.exchangeCode(
      widget.tracker,
      clientId: _client.text.trim(),
      clientSecret: _clientSecret.text.trim(),
      code: _authCode.text.trim(),
      redirectUri: widget.auth.redirect(widget.tracker),
    );
    _clientSecret.clear();
    _authCode.clear();
    if (!mounted) return;
    await widget.manage.connect(widget.tracker, token);
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context, true);
    }
  });

  Future<void> _refreshAndConnect() => run(() async {
    final token = await widget.auth.refreshToken(
      widget.tracker,
      refreshToken: _refresh.text.trim(),
      clientId: _client.text.trim(),
    );
    _refresh.clear();
    if (!mounted) return;
    await widget.manage.connect(widget.tracker, token);
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context, true);
    }
  });

  Future<void> _connect() => run(() async {
    final tracker = widget.tracker;
    final server = tracker == Tracker.myNovelList
        ? trustedServer(_server.text)
        : null;
    if (!validToken(_token.text.trim())) throw TrackIssue.credentials;
    if (server != null &&
        !await _confirm(
          context,
          'Trust this server?',
          'Only continue if you control or trust ${server.origin}. It will receive your API token, searches and any updates you send.',
          'Trust and connect',
        )) {
      return;
    }
    if (!mounted) return;
    final token = _token.text.trim();
    _token.clear();
    await widget.manage.connect(tracker, token, origin: server);
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context, true);
    }
  });

  @override
  Widget build(BuildContext context) {
    final tracker = widget.tracker;
    final api = tracker.apiHost;
    final tokenLabel = switch (tracker) {
      Tracker.mangaUpdates => 'Session token',
      Tracker.myNovelList => context.l10n.apiToken,
      _ => 'Access token',
    };
    final supportsRefresh =
        tracker == Tracker.myAnimeList || tracker == Tracker.kitsu;
    return panel('Connect ${tracker.display}', [
      Text(
        api == null
            ? 'Use a trusted MyNovelList v1 server. Enter the HTTPS origin without a path.'
            : 'Use a token issued by ${tracker.display}. Connecting sends it to $api to verify the account.',
      ),
      if (api == null)
        TextField(
          controller: _server,
          enabled: !busy,
          autocorrect: false,
          keyboardType: TextInputType.url,
          textDirection: TextDirection.ltr,
          decoration: const InputDecoration(labelText: 'HTTPS server'),
        ),
      if (tracker == Tracker.kitsu)
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('Sign in with Kitsu email & password'),
          children: [
            const Text(
              'Exchanges your Kitsu credentials directly with kitsu.app for an OAuth access token. Your password is never stored.',
            ),
            const SizedBox(height: Space.sm),
            TextField(
              key: const Key('kitsu-username'),
              controller: _kitsuUser,
              enabled: !busy,
              autocorrect: false,
              keyboardType: TextInputType.emailAddress,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(
                labelText: 'Kitsu email or username',
              ),
            ),
            const SizedBox(height: Space.sm),
            TextField(
              key: const Key('kitsu-password'),
              controller: _kitsuPass,
              enabled: !busy,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(labelText: 'Kitsu password'),
            ),
            const SizedBox(height: Space.md),
            FilledButton.tonal(
              key: const Key('kitsu-signin-btn'),
              onPressed: busy ? null : _signInKitsu,
              child: const Text('Sign in to Kitsu'),
            ),
          ],
        ),
      if (tracker.browser)
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('Sign in with your browser'),
          children: [
            const Text(
              'Register a public client and use this exact redirect address. Keep client secrets private.',
            ),
            const SizedBox(height: Space.sm),
            SelectableText(
              widget.auth.redirect(tracker),
              textDirection: TextDirection.ltr,
            ),
            TextButton(
              onPressed: busy
                  ? null
                  : () => run(() => widget.auth.register(tracker)),
              child: const Text('Open developer settings'),
            ),
            TextField(
              controller: _client,
              enabled: !busy,
              autocorrect: false,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(labelText: 'Public client ID'),
            ),
            const SizedBox(height: Space.md),
            Text(
              tracker == Tracker.aniList
                  ? 'After approval, paste the displayed token below, or exchange an authorization code.'
                  : 'NextReader will wait two minutes for the browser and connect after you approve.',
            ),
            const SizedBox(height: Space.sm),
            OutlinedButton(
              onPressed: busy ? null : _authorize,
              child: Text('Open ${tracker.display}'),
            ),
            if (tracker == Tracker.aniList) ...[
              const SizedBox(height: Space.md),
              TextField(
                key: const Key('anilist-secret'),
                controller: _clientSecret,
                enabled: !busy,
                obscureText: true,
                autocorrect: false,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(
                  labelText: 'Client secret (for auth-code flow)',
                ),
              ),
              const SizedBox(height: Space.sm),
              TextField(
                key: const Key('anilist-code'),
                controller: _authCode,
                enabled: !busy,
                autocorrect: false,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(
                  labelText: 'Authorization code',
                ),
              ),
              const SizedBox(height: Space.sm),
              OutlinedButton(
                key: const Key('anilist-exchange-btn'),
                onPressed: busy ? null : _exchangeAniListCode,
                child: const Text('Exchange AniList code'),
              ),
            ],
            if (busy)
              TextButton(
                onPressed: widget.auth.cancel,
                child: Text(context.l10n.cancel),
              ),
          ],
        ),
      if (supportsRefresh)
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('Refresh existing OAuth token'),
          children: [
            if (tracker == Tracker.myAnimeList) ...[
              TextField(
                key: const Key('tracker-refresh-client'),
                controller: _client,
                enabled: !busy,
                autocorrect: false,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(
                  labelText: 'MAL client ID',
                ),
              ),
              const SizedBox(height: Space.sm),
            ],
            TextField(
              key: const Key('tracker-refresh-token'),
              controller: _refresh,
              enabled: !busy,
              obscureText: true,
              autocorrect: false,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(labelText: 'Refresh token'),
            ),
            const SizedBox(height: Space.sm),
            OutlinedButton(
              key: const Key('tracker-refresh-btn'),
              onPressed: busy ? null : _refreshAndConnect,
              child: Text('Refresh ${tracker.display} token'),
            ),
          ],
        ),
      TextField(
        key: const Key('tracking-token'),
        controller: _token,
        enabled: !busy,
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        autofillHints: null,
        textDirection: TextDirection.ltr,
        decoration: InputDecoration(labelText: tokenLabel),
      ),
      FilledButton(
        onPressed: busy ? null : _connect,
        child: Text(context.l10n.connect),
      ),
    ]);
  }
}

class _ManageAccount extends StatefulWidget {
  const _ManageAccount(this.tracker, this.manage, this.info, this.auth);
  final Tracker tracker;
  final ManageTracking manage;
  final TrackerInfo info;
  final SignIn auth;
  @override
  State<_ManageAccount> createState() => _ManageAccountState();
}

class _ManageAccountState extends _TrackerSheet<_ManageAccount> {
  final _refresh = TextEditingController();
  final _client = TextEditingController();

  @override
  void dispose() {
    widget.auth.cancel();
    _refresh.clear();
    _refresh.dispose();
    _client.dispose();
    super.dispose();
  }

  Future<void> _refreshExistingToken() => run(() async {
    final token = await widget.auth.refreshToken(
      widget.tracker,
      refreshToken: _refresh.text.trim(),
      clientId: _client.text.trim(),
    );
    _refresh.clear();
    await widget.manage.updateToken(widget.tracker, token);
  }, close: true);

  Future<void> _disconnect() async {
    final approved = await _confirm(
      context,
      'Disconnect ${widget.tracker.display}?',
      widget.info.unreadable
          ? 'This removes the entire local record for this provider, including its token and any book links. Your online list stays intact.'
          : 'This removes the token and all ${widget.info.count} book links on this device. Your online list stays intact. Revoke access on the service to invalidate the token.',
      context.l10n.disconnect,
    );
    if (approved) {
      await run(() => widget.manage.disconnect(widget.tracker), close: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final supportsRefresh =
        !widget.info.unreadable &&
        (widget.tracker == Tracker.myAnimeList ||
            widget.tracker == Tracker.kitsu);
    return panel(widget.tracker.display, [
      if (!widget.info.unreadable)
        Text(
          'Connected as ${widget.info.name}. Open a book and choose Tracking to manage its link and automatic updates.',
        ),
      if (widget.info.issue case final issue?) Text(_message(issue)),
      if (supportsRefresh)
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('Refresh OAuth token'),
          children: [
            if (widget.tracker == Tracker.myAnimeList) ...[
              TextField(
                key: const Key('manage-refresh-client'),
                controller: _client,
                enabled: !busy,
                autocorrect: false,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(labelText: 'MAL client ID'),
              ),
              const SizedBox(height: Space.sm),
            ],
            TextField(
              key: const Key('manage-refresh-token'),
              controller: _refresh,
              enabled: !busy,
              obscureText: true,
              autocorrect: false,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(labelText: 'Refresh token'),
            ),
            const SizedBox(height: Space.sm),
            FilledButton.tonal(
              key: const Key('manage-refresh-btn'),
              onPressed: busy ? null : _refreshExistingToken,
              child: const Text('Update access token'),
            ),
          ],
        ),
      if (widget.info.unreadable)
        FilledButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: Text(context.l10n.retry),
        ),
      OutlinedButton(
        onPressed: busy ? null : _disconnect,
        child: Text(context.l10n.disconnect),
      ),
    ]);
  }
}
