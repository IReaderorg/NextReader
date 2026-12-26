part of 'source_access.dart';

enum _AccountAction { connect, renew, disconnect }

Future<void> _manageAccount(
  BuildContext context, {
  required SourceRegistry registry,
  required InstalledSource entry,
  required SourceAccounts accounts,
  required SecurityController security,
  required ReadingPreferences reading,
  required SourceRequestAccess row,
}) async {
  final change = await sheet<_AccountAction>(
    context,
    _AccountReview(
      registry: registry,
      entry: entry,
      accounts: accounts,
      security: security,
      reading: reading,
      row: row,
    ),
  );
  if (!context.mounted ||
      change == null ||
      security.sealed ||
      reading.incognito ||
      !identical(registry.find(entry.source.id), entry) ||
      !identical(SecurityScope.maybeOf(context), security) ||
      !identical(ReadingScope.maybeOf(context), reading)) {
    return;
  }
  final s = context.l10n;
  notify(context, switch (change) {
    _AccountAction.connect => s.sourceAccountConnected,
    _AccountAction.renew => s.sourceAccountRenewed,
    _AccountAction.disconnect => s.sourceAccountDisconnected,
  });
}

class _AccountReview extends StatefulWidget {
  const _AccountReview({
    required this.registry,
    required this.entry,
    required this.accounts,
    required this.security,
    required this.reading,
    required this.row,
  });

  final SourceRegistry registry;
  final InstalledSource entry;
  final SourceAccounts accounts;
  final SecurityController security;
  final ReadingPreferences reading;
  final SourceRequestAccess row;

  @override
  State<_AccountReview> createState() => _AccountReviewState();
}

class _AccountReviewState extends State<_AccountReview>
    with WidgetsBindingObserver {
  late final StreamSubscription<void> _changes;
  final _clock = Stopwatch()..start();
  final _tick = ValueNotifier<int>(0);
  Timer? _timer;
  SourceAccountPrompt? _prompt;
  SourceIssue? _issue;
  _AccountAction? _decision;
  bool _renewal = false, _pending = false, _busy = false;
  bool _closed = false, _hidden = false, _browserError = false;
  int _deadline = 0, _retryAt = 0;

  SourceAccountInfo get _account => widget.row.account!;

  // Switching to the official website can obscure a protected window. An
  // actual lock, private mode or changed installation invalidates the attempt.
  bool get _valid =>
      mounted &&
      !_closed &&
      widget.security.ready &&
      !widget.security.session.locked &&
      !widget.reading.incognito &&
      (!widget.entry.source.adult || !widget.security.session.adultLocked) &&
      widget.entry.enabled &&
      identical(widget.registry.find(widget.entry.source.id), widget.entry);

  bool _approved() =>
      _valid &&
      !_hidden &&
      !widget.security.sealed &&
      identical(widget.security, SecurityScope.maybeOf(context)) &&
      identical(widget.reading, ReadingScope.maybeOf(context)) &&
      ModalRoute.of(context)?.isCurrent == true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.security.addListener(_guard);
    widget.reading.addListener(_guard);
    _changes = widget.registry.changes.listen((_) => _guard());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!identical(widget.security, SecurityScope.maybeOf(context)) ||
        !identical(widget.reading, ReadingScope.maybeOf(context))) {
      _invalidate();
    } else {
      _guard();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted || _closed) return;
    if (state == AppLifecycleState.detached) {
      _invalidate();
      return;
    }
    setState(() => _hidden = state != AppLifecycleState.resumed);
    if (_hidden) {
      _timer?.cancel();
    } else if (_prompt != null) {
      _countdown();
    }
  }

  void _guard() {
    if (!_valid) _invalidate();
  }

  void _invalidate() {
    if (!mounted || _closed) return;
    _closed = true;
    _clear();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  static void _cancel(SourceAccounts backend, Source source, String attempt) {
    unawaited(backend.cancelSignIn(source, attempt).catchError((Object _) {}));
  }

  void _clear({bool connected = false}) {
    _timer?.cancel();
    final old = _prompt;
    _prompt = null;
    _pending = false;
    _browserError = false;
    if (!connected && old != null) {
      _cancel(widget.accounts, widget.entry.source, old.attempt);
    }
  }

  @override
  void dispose() {
    _closed = true;
    _clear();
    _clock.stop();
    _tick.dispose();
    _changes.cancel();
    widget.security.removeListener(_guard);
    widget.reading.removeListener(_guard);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  int _remaining(int deadline) {
    final ms = deadline - _clock.elapsedMilliseconds;
    return ms > 0 ? (ms + 999) ~/ 1000 : 0;
  }

  void _countdown() {
    _timer?.cancel();
    void update() {
      if (!_valid || _prompt == null) return;
      if (_remaining(_deadline) == 0) {
        _clear();
        setState(() => _issue = SourceIssue.expired);
      } else {
        _tick.value++;
      }
    }

    update();
    if (_prompt != null && !_hidden) {
      // Only repaint the countdown. Authorization is checked by explicit tap.
      _timer = Timer.periodic(const Duration(seconds: 1), (_) => update());
    }
  }

  bool _official(SourceAccountPrompt prompt) {
    final site = prompt.website;
    return site.scheme == 'https' &&
        site.host.isNotEmpty &&
        site.userInfo.isEmpty &&
        !site.hasQuery &&
        !site.hasFragment &&
        site.origin == widget.row.origin &&
        prompt.attempt.isNotEmpty &&
        prompt.code.isNotEmpty &&
        prompt.waitSeconds >= 0 &&
        prompt.expiresSeconds > 0;
  }

  Future<void> _openWebsite() async {
    final prompt = _prompt;
    if (!_approved() ||
        _busy ||
        prompt == null ||
        !_official(prompt) ||
        _remaining(_deadline) == 0) {
      return;
    }
    var opened = false;
    try {
      opened = await openExternalBrowser(prompt.website);
    } catch (_) {
      // The launcher exception may contain the handoff address.
    }
    if (_valid && _prompt?.attempt == prompt.attempt) {
      setState(() => _browserError = !opened);
    }
  }

  Future<void> _begin() async {
    if (_busy || !_approved() || _prompt != null || _account.connected) return;
    final accounts = widget.accounts;
    final source = widget.entry.source;
    setState(() {
      _busy = true;
      _issue = null;
    });
    try {
      final prompt = await accounts.beginSignIn(
        source,
        widget.row,
        allowRenewal: _renewal,
        approved: _approved,
      );
      if (!mounted || !_valid || ModalRoute.of(context)?.isCurrent != true) {
        _cancel(accounts, source, prompt.attempt);
        return;
      }
      if (!_official(prompt)) {
        _cancel(accounts, source, prompt.attempt);
        throw const SourceFailure(SourceIssue.invalidResponse);
      }
      _prompt = prompt;
      final now = _clock.elapsedMilliseconds;
      _deadline = now + prompt.expiresSeconds * 1000;
      _retryAt = now + prompt.waitSeconds * 1000;
      _countdown();
    } catch (error) {
      if (_valid) _issue = SourceFailure.reason(error);
    } finally {
      if (_valid) setState(() => _busy = false);
    }
  }

  Future<void> _finish() async {
    final prompt = _prompt;
    if (_busy ||
        prompt == null ||
        !_approved() ||
        _remaining(_retryAt) != 0 ||
        _remaining(_deadline) == 0) {
      return;
    }
    bool approved() =>
        _approved() &&
        _prompt?.attempt == prompt.attempt &&
        _remaining(_deadline) != 0;
    setState(() {
      _busy = true;
      _issue = null;
      _pending = false;
    });
    try {
      final result = await widget.accounts.finishSignIn(
        widget.entry.source,
        widget.row,
        prompt.attempt,
        approved: approved,
      );
      if (!mounted || !_valid || _prompt?.attempt != prompt.attempt) return;
      if (result.connected) {
        _clear(connected: true);
        if (ModalRoute.of(context)?.isCurrent == true) {
          Navigator.pop(context, _AccountAction.connect);
        }
      } else {
        _retryAt = _clock.elapsedMilliseconds + result.waitSeconds * 1000;
        _pending = true;
      }
    } catch (error) {
      if (!_valid || _prompt?.attempt != prompt.attempt) return;
      _issue = SourceFailure.reason(error);
      if (_issue == SourceIssue.network ||
          _issue == SourceIssue.timeout ||
          _issue == SourceIssue.rateLimited) {
        _retryAt = _clock.elapsedMilliseconds + prompt.waitSeconds * 1000;
      } else {
        _clear();
      }
    } finally {
      if (_valid) setState(() => _busy = false);
    }
  }

  Future<void> _change(_AccountAction action) async {
    if (_busy || !_approved() || _decision != action || _prompt != null) return;
    setState(() {
      _busy = true;
      _issue = null;
    });
    try {
      if (action == _AccountAction.renew && _account.canRenew) {
        await widget.accounts.renewSignIn(
          widget.entry.source,
          widget.row,
          approved: _approved,
        );
      } else if (action == _AccountAction.disconnect && _managed(widget.row)) {
        await widget.accounts.forgetSignIn(
          widget.entry.source,
          widget.row,
          approved: _approved,
        );
      } else {
        return;
      }
      if (mounted && _valid && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, action);
      }
    } catch (error) {
      if (_valid) _issue = SourceFailure.reason(error);
    } finally {
      if (_valid) setState(() => _busy = false);
    }
  }

  void _choose(_AccountAction? action) {
    setState(() {
      _decision = action;
      _issue = null;
    });
  }

  String _failure(AppStrings s, SourceIssue issue) => switch (issue) {
    SourceIssue.expired when _decision != null => s.catalogChanged,
    SourceIssue.expired => s.sourceAccountCodeExpired,
    SourceIssue.authentication => s.sourceAccountDenied,
    SourceIssue.cancelled || SourceIssue.staleModule => s.catalogChanged,
    _ => issue.label(s),
  };

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final account = _account;
    final prompt = _prompt;
    if (_closed || _hidden || widget.security.sealed || !_valid) {
      return const SizedBox.shrink();
    }
    final blocked =
        _busy ||
        _issue == SourceIssue.staleModule ||
        _issue == SourceIssue.changed ||
        _issue == SourceIssue.cancelled ||
        (_decision != null && _issue == SourceIssue.expired);
    return ListView(
      key: ValueKey((prompt != null, _decision)),
      padding: Space.sheet,
      shrinkWrap: true,
      children: [
        Text(s.sourceAccountTitle, style: theme.textTheme.titleLarge),
        const SizedBox(height: Space.md),
        Text(widget.entry.source.name, style: theme.textTheme.titleMedium),
        Text(widget.row.origin, textDirection: TextDirection.ltr),
        const SizedBox(height: Space.md),
        if (prompt != null) ...[
          Text(s.sourceAccountCodeHint),
          const SizedBox(height: Space.sm),
          Card(
            color: theme.colorScheme.secondaryContainer,
            child: Padding(
              padding: const EdgeInsets.all(Space.md),
              child: Text(
                prompt.code,
                textAlign: TextAlign.center,
                textDirection: TextDirection.ltr,
                style: theme.textTheme.headlineSmall?.copyWith(
                  color: theme.colorScheme.onSecondaryContainer,
                ),
              ),
            ),
          ),
          Text(prompt.website.toString(), textDirection: TextDirection.ltr),
          OutlinedButton.icon(
            icon: const Icon(Icons.open_in_new_rounded),
            onPressed: blocked ? null : _openWebsite,
            label: Text(s.openInBrowser),
          ),
          if (_browserError)
            Text(
              s.aboutCannotOpen,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          if (_pending)
            Semantics(liveRegion: true, child: Text(s.sourceAccountPending)),
          ValueListenableBuilder<int>(
            valueListenable: _tick,
            builder: (context, _, _) {
              final wait = _remaining(_retryAt);
              final expires = _remaining(_deadline);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(s.sourceAccountExpires(expires)),
                  if (wait > 0) Text(s.sourceAccountWait(wait)),
                  const SizedBox(height: Space.md),
                  FilledButton(
                    onPressed: blocked || wait > 0 || expires == 0
                        ? null
                        : _finish,
                    child: Text(s.sourceAccountApproved),
                  ),
                ],
              );
            },
          ),
        ] else ...[
          Text(s.sourceAccountClient, style: theme.textTheme.labelLarge),
          Text(account.clientId, textDirection: TextDirection.ltr),
          const SizedBox(height: Space.md),
          Text(s.sourceAccountScopes, style: theme.textTheme.labelLarge),
          if (account.scopes.isEmpty)
            Text(s.sourceAccountNoScopes)
          else
            for (final scope in account.scopes)
              Text(scope, textDirection: TextDirection.ltr),
          const SizedBox(height: Space.md),
          if (_decision case final action?) ...[
            Text(
              action == _AccountAction.renew
                  ? s.sourceAccountRenewConfirm
                  : s.sourceAccountDisconnectHint,
            ),
            const SizedBox(height: Space.md),
            FilledButton(
              onPressed: blocked ? null : () => _change(action),
              child: Text(
                action == _AccountAction.renew
                    ? s.sourceAccountRenew
                    : s.disconnect,
              ),
            ),
            TextButton(
              onPressed: _busy ? null : () => _choose(null),
              child: Text(s.back),
            ),
          ] else ...[
            Text(s.sourceAccessHint),
            if (account.connected) Text(s.sourceAccountConnected),
            if (account.canRenew) ...[
              if (!account.connected) Text(s.sourceAccountExpired),
              const SizedBox(height: Space.md),
              FilledButton.tonalIcon(
                onPressed: blocked ? null : () => _choose(_AccountAction.renew),
                icon: const Icon(Icons.refresh_rounded),
                label: Text(s.sourceAccountRenew),
              ),
            ],
            if (!account.connected) ...[
              if (widget.row.hasToken) Text(s.sourceAccountReplace),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(s.sourceAccountRenewal),
                subtitle: Text(s.sourceAccountRenewalHint),
                value: _renewal,
                onChanged: blocked
                    ? null
                    : (value) => setState(() => _renewal = value),
              ),
              FilledButton(
                onPressed: blocked ? null : _begin,
                child: Text(s.signIn),
              ),
            ],
            if (_managed(widget.row))
              OutlinedButton(
                onPressed: blocked
                    ? null
                    : () => _choose(_AccountAction.disconnect),
                child: Text(s.disconnect),
              ),
          ],
        ],
        if (_busy) const LinearProgressIndicator(),
        if (_issue case final issue?)
          Semantics(
            liveRegion: true,
            child: Text(
              _failure(s, issue),
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        TextButton(
          onPressed: () {
            _clear();
            Navigator.pop(context);
          },
          child: Text(s.cancel),
        ),
      ],
    );
  }
}
