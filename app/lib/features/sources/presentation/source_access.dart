import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show MaxLengthEnforcement;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart';
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../security/security_controller.dart';
import '../domain/registry.dart';
import '../domain/source.dart';
import '../domain/source_accounts.dart';
import '../domain/wasm_backend.dart';
import '../source_services.dart' show openExternalBrowser;
import 'advanced_network_page.dart' show clearSourceSession;
import 'shared.dart' show SourceIssueLabel;

part 'source_sign_in.dart';

enum _AccessAction { saved, account }

bool _managed(SourceRequestAccess row) =>
    row.account?.connected == true || row.account?.canRenew == true;

bool _granted(SourceRequestAccess row) =>
    row.writes ||
    row.cookies ||
    row.hasToken ||
    row.events ||
    row.sockets ||
    _managed(row);

/// Both the installed source report and declared account settings review the
/// live permission record. A declaration alone can never grant access.
Future<void> reviewSourceAccess(
  BuildContext context, {
  required SourceRegistry registry,
  required InstalledSource entry,
  required SourceRequestControls backend,
  required String origin,
  bool requireCookies = false,
  bool requireToken = false,
}) async {
  final security = SecurityScope.maybeOf(context);
  final reading = ReadingScope.maybeOf(context);
  if (security == null ||
      security.sealed ||
      reading == null ||
      reading.incognito) {
    return;
  }
  final session = security.coverSession;
  bool current() =>
      context.mounted &&
      entry.enabled &&
      entry.source.sha256.length == 64 &&
      identical(entry, registry.find(entry.source.id)) &&
      ModalRoute.of(context)?.isCurrent == true &&
      identical(security, SecurityScope.maybeOf(context)) &&
      identical(reading, ReadingScope.maybeOf(context)) &&
      security.coverSession == session &&
      !security.sealed &&
      !reading.incognito;
  if (!current()) return;
  try {
    final rows = await backend.requestAccess(entry.source);
    if (!context.mounted || !current()) return;
    final row = rows.where((item) => item.origin == origin).singleOrNull;
    final Object accounts = backend;
    if (row == null ||
        (requireCookies &&
            !row.canUseCookies &&
            (row.account == null || accounts is! SourceAccounts)) ||
        (requireToken && (kIsWeb || !row.canUseToken))) {
      notify(
        context,
        requireCookies || requireToken
            ? context.l10n.sourcePreferenceAccessUnavailable
            : context.l10n.catalogChanged,
      );
      return;
    }
    final action = await sheet<_AccessAction>(
      context,
      _AccessReview(
        registry: registry,
        entry: entry,
        backend: backend,
        security: security,
        reading: reading,
        row: row,
      ),
    );
    if (!context.mounted || !current()) return;
    if (action == _AccessAction.account &&
        accounts is SourceAccounts &&
        row.account != null) {
      final latest = (await backend.requestAccess(entry.source))
          .where((item) => item.origin == origin)
          .singleOrNull;
      if (!context.mounted || !current()) return;
      if (latest == null || !sameSourceRequest(row, latest)) {
        notify(context, context.l10n.catalogChanged);
        return;
      }
      await _manageAccount(
        context,
        registry: registry,
        entry: entry,
        accounts: accounts,
        security: security,
        reading: reading,
        row: latest,
      );
    } else if (action == _AccessAction.saved) {
      notify(context, context.l10n.sourceAccessSaved);
    }
  } catch (_) {
    if (context.mounted && current()) {
      notify(context, context.l10n.networkFailed);
    }
  }
}

class SourceAccessSection extends StatefulWidget {
  const SourceAccessSection({
    super.key,
    required this.registry,
    required this.entry,
    required this.backend,
    required this.busy,
  });

  final SourceRegistry registry;
  final InstalledSource entry;
  final SourceRequestControls backend;
  final bool busy;

  @override
  State<SourceAccessSection> createState() => _SourceAccessSectionState();
}

class _SourceAccessSectionState extends State<SourceAccessSection> {
  Future<List<SourceRequestAccess>>? _rows;
  bool _opening = false;
  bool? _wasPrivate;
  int? _session;
  bool get _busy => widget.busy || _opening;
  bool get _current =>
      mounted &&
      widget.entry.enabled &&
      widget.entry.source.sha256.length == 64 &&
      identical(widget.entry, widget.registry.find(widget.entry.source.id));

  Future<void> _open(SourceRequestAccess row) async {
    if (_busy || !_current) return;
    setState(() => _opening = true);
    try {
      await reviewSourceAccess(
        context,
        registry: widget.registry,
        entry: widget.entry,
        backend: widget.backend,
        origin: row.origin,
      );
    } finally {
      if (mounted) _reload();
    }
  }

  Future<void> _clear() async {
    if (_busy || !_current) return;
    setState(() => _opening = true);
    try {
      await clearSourceSession(
        context,
        widget.registry,
        widget.backend,
        widget.entry,
      );
    } finally {
      if (mounted) _reload();
    }
  }

  void _reload() => setState(() {
    _opening = false;
    _rows = null;
  });

  @override
  Widget build(BuildContext context) {
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    if (!_current || security == null || security.sealed || reading == null) {
      _rows = null;
      return const SizedBox.shrink();
    }
    if (_wasPrivate != reading.incognito || _session != security.coverSession) {
      _wasPrivate = reading.incognito;
      _session = security.coverSession;
      _rows = null;
    }
    final s = context.l10n;
    return StreamBuilder<void>(
      stream: widget.registry.changes,
      builder: (context, _) {
        if (!_current) return const SizedBox.shrink();
        return FutureBuilder<List<SourceRequestAccess>>(
          future: _rows ??= widget.backend.requestAccess(widget.entry.source),
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const SizedBox.shrink();
            }
            if (snapshot.hasError) {
              return ListTile(
                title: Text(s.sourceAccess),
                subtitle: Text(s.networkFailed),
                trailing: IconButton(
                  tooltip: s.retry,
                  onPressed: _busy ? null : _reload,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              );
            }
            final rows = snapshot.requireData;
            if (rows.isEmpty) return const SizedBox.shrink();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  s.sourceAccess,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: Space.sm),
                Text(
                  reading.incognito
                      ? s.sourceAccessPrivate
                      : s.sourceAccessHint,
                ),
                const SizedBox(height: Space.sm),
                SettingsGroup(
                  children: [
                    for (final row in rows)
                      if (kIsWeb &&
                          !row.canWrite &&
                          !row.canUseCookies &&
                          !row.canReadEvents &&
                          !row.canReadSockets &&
                          (row.account == null ||
                              widget.backend is! SourceAccounts) &&
                          !row.hasToken)
                        ListTile(
                          title: Text(
                            row.origin,
                            textDirection: TextDirection.ltr,
                          ),
                          subtitle: Text(s.sourceAccessNative),
                        )
                      else
                        ActionTile(
                          icon: Icons.shield_outlined,
                          title: row.origin,
                          subtitle: reading.incognito
                              ? s.disabled
                              : row.account?.connected == true
                              ? s.sourceAccountConnected
                              : row.account?.canRenew == true
                              ? s.sourceAccountExpired
                              : _granted(row)
                              ? s.enabled
                              : s.disabled,
                          onTap: _busy || reading.incognito
                              ? null
                              : () => _open(row),
                        ),
                    ActionTile(
                      icon: Icons.delete_outline,
                      title: s.networkClear,
                      onTap: _busy ? null : _clear,
                    ),
                  ],
                ),
                const SizedBox(height: Space.md),
              ],
            );
          },
        );
      },
    );
  }
}

class _AccessReview extends StatefulWidget {
  const _AccessReview({
    required this.registry,
    required this.entry,
    required this.backend,
    required this.security,
    required this.reading,
    required this.row,
  });

  final SourceRegistry registry;
  final InstalledSource entry;
  final SourceRequestControls backend;
  final SecurityController security;
  final ReadingPreferences reading;
  final SourceRequestAccess row;

  @override
  State<_AccessReview> createState() => _AccessReviewState();
}

class _AccessReviewState extends State<_AccessReview> {
  late final int _session;
  late final StreamSubscription<void> _changes;
  late bool _events = widget.row.events;
  late bool _sockets = widget.row.sockets;
  late bool _writes = widget.row.writes;
  late bool _cookies = widget.row.cookies;
  late bool _token = widget.row.hasToken;
  TextEditingController? _bearer;
  TextEditingController? _replacement;
  bool _closed = false;
  bool _reviewing = false;
  bool _revokeAll = false;
  bool _busy = false;
  SourceIssue? _issue;

  bool get _allowed =>
      mounted &&
      !_closed &&
      widget.entry.enabled &&
      !widget.security.sealed &&
      widget.security.coverSession == _session &&
      !widget.reading.incognito &&
      (!widget.entry.source.adult || !widget.security.session.adultLocked) &&
      identical(widget.registry.find(widget.entry.source.id), widget.entry);

  bool _approved() =>
      _allowed &&
      identical(SecurityScope.maybeOf(context), widget.security) &&
      identical(ReadingScope.maybeOf(context), widget.reading) &&
      ModalRoute.of(context)?.isCurrent == true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    _session = widget.security.coverSession;
    widget.security.addListener(_guard);
    widget.reading.addListener(_guard);
    _changes = widget.registry.changes.listen((_) => _guard());
    if (!kIsWeb && widget.row.canUseToken) {
      _bearer = TextEditingController();
      _replacement = TextEditingController();
    }
  }

  void _erase() {
    _bearer?.clear();
    _replacement?.clear();
  }

  void _guard() {
    if (!mounted || _closed || _allowed) return;
    _erase();
    setState(() => _closed = true);
  }

  @override
  void dispose() {
    widget.security.removeListener(_guard);
    widget.reading.removeListener(_guard);
    _changes.cancel();
    _erase();
    _bearer?.dispose();
    _replacement?.dispose();
    super.dispose();
  }

  void _review({bool revoke = false}) {
    if (_busy || !_approved()) return;
    if (!revoke &&
        !_managed(widget.row) &&
        _token &&
        (kIsWeb ||
            _bearer!.text.isEmpty ||
            _bearer!.text.length > 4096 ||
            _replacement!.text.length > 4096)) {
      setState(() => _issue = SourceIssue.accessInvalid);
      return;
    }
    if (revoke) _erase();
    FocusScope.of(context).unfocus();
    setState(() {
      _issue = null;
      _revokeAll =
          revoke ||
          (!_managed(widget.row) &&
              !_writes &&
              !_cookies &&
              !_token &&
              !_events &&
              !_sockets);
      _reviewing = true;
    });
  }

  Future<void> _apply() async {
    if (_busy || !_reviewing || !_approved()) return;
    final managed = _managed(widget.row);
    final token = !_revokeAll && _token;
    final manual = token && !managed && !kIsWeb;
    if (manual && _bearer!.text.isEmpty) {
      setState(() {
        _reviewing = false;
        _issue = SourceIssue.accessInvalid;
      });
      return;
    }
    final events = !_revokeAll && _events;
    final sockets = !_revokeAll && _sockets;
    final writes = !_revokeAll && _writes;
    final cookies = !_revokeAll && _cookies;
    setState(() => _busy = true);
    try {
      final rows = await widget.backend.setRequestAccess(
        widget.entry.source,
        reviewed: widget.row,
        events: events,
        sockets: sockets,
        writes: writes,
        cookies: cookies,
        bearer: manual ? _bearer!.text : '',
        refreshBearer: manual ? _replacement!.text : '',
        removeToken: managed ? _revokeAll : widget.row.hasToken && !token,
        consent: true,
        approved: _approved,
      );
      if (!mounted) return;
      if (!_approved()) {
        setState(() => _closed = true);
        return;
      }
      final updated = rows
          .where((row) => row.origin == widget.row.origin)
          .singleOrNull;
      if (updated == null ||
          updated.events != events ||
          updated.sockets != sockets ||
          updated.writes != writes ||
          updated.cookies != cookies ||
          updated.hasToken != token ||
          (managed &&
              !_revokeAll &&
              (updated.account?.connected != widget.row.account?.connected ||
                  updated.account?.canRenew != widget.row.account?.canRenew)) ||
          (_revokeAll && _managed(updated))) {
        throw const SourceFailure(SourceIssue.changed);
      }
      Navigator.pop(context, _AccessAction.saved);
    } catch (error) {
      if (!mounted) return;
      final issue = SourceFailure.reason(error);
      setState(() {
        _reviewing = false;
        _issue = issue;
        _closed =
            _closed ||
            issue == SourceIssue.changed ||
            issue == SourceIssue.staleModule;
      });
    } finally {
      if (mounted) {
        _erase();
        setState(() => _busy = false);
      }
    }
  }

  void _account() {
    if (_busy || !_approved()) return;
    final row = widget.row;
    if (_sockets != row.sockets ||
        _events != row.events ||
        _writes != row.writes ||
        _cookies != row.cookies ||
        _token != row.hasToken ||
        _bearer?.text.isNotEmpty == true ||
        _replacement?.text.isNotEmpty == true) {
      notify(context, context.l10n.sourceAccountUnsaved);
      return;
    }
    Navigator.pop(context, _AccessAction.account);
  }

  Widget _secret(
    TextEditingController controller,
    String label, {
    String? hint,
  }) => Padding(
    padding: const EdgeInsets.only(top: Space.md),
    child: TextField(
      controller: controller,
      obscureText: true,
      enableIMEPersonalizedLearning: false,
      autocorrect: false,
      enableSuggestions: false,
      autofillHints: null,
      keyboardType: TextInputType.visiblePassword,
      textDirection: TextDirection.ltr,
      maxLength: 4096,
      maxLengthEnforcement: MaxLengthEnforcement.none,
      decoration: InputDecoration(
        labelText: label,
        helperText: hint,
        helperMaxLines: 5,
        counterText: '',
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final row = widget.row;
    final source = widget.entry.source;
    final managed = _managed(row);
    final change =
        _sockets != row.sockets ||
        _events != row.events ||
        _writes != row.writes ||
        _cookies != row.cookies ||
        _token != row.hasToken ||
        (_token && !managed && !kIsWeb);
    Widget status(String label, bool enabled) => ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(enabled ? Icons.check_circle_outline : Icons.block_rounded),
      title: Text(label),
      subtitle: Text(enabled ? s.enabled : s.disabled),
    );

    return PopScope<_AccessAction>(
      canPop: !_busy,
      child: SingleChildScrollView(
        padding: Space.sheet,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _reviewing ? s.sourceAccessReview : s.sourceAccess,
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: Space.md),
            if (!_allowed)
              Text(
                widget.security.sealed || widget.reading.incognito
                    ? s.sourceAccessPrivate
                    : s.catalogChanged,
              )
            else ...[
              Text(source.name, style: theme.textTheme.titleMedium),
              Text(row.origin, textDirection: TextDirection.ltr),
              if (_reviewing) ...[
                Text(s.sourceReportId(source.id)),
                Text(s.sourceReportVersion(source.version)),
                Text(s.sourceReportFingerprint(source.sha256)),
              ],
              const SizedBox(height: Space.md),
              Text(s.sourceAccessHint),
              if (_reviewing) ...[
                if (_revokeAll) Text(s.sourceAccessRevoke),
                if (row.canWrite) ...[
                  status(s.sourceAccessWrites, !_revokeAll && _writes),
                  if (!_revokeAll && _writes) Text(s.sourceAccessWritesHint),
                ],
                if (row.canReadEvents)
                  status(s.sourceAccessEvents, !_revokeAll && _events),
                if (row.canReadSockets)
                  status(s.sourceAccessSockets, !_revokeAll && _sockets),
                if (row.canUseCookies)
                  status(s.sourceAccessCookies, !_revokeAll && _cookies),
                if (managed) ...[
                  status(
                    s.sourceAccountTitle,
                    !_revokeAll && row.account!.connected,
                  ),
                  if (row.account!.canRenew)
                    status(s.sourceAccountRenewal, !_revokeAll),
                  if (_revokeAll) Text(s.sourceAccountDisconnectHint),
                ] else if (row.canUseToken) ...[
                  status(s.sourceAccessToken, !_revokeAll && _token),
                  if (row.hasToken && (_revokeAll || !_token))
                    Text(s.sourceAccessClearToken),
                  if (!_revokeAll && _token)
                    status(
                      s.sourceAccessReplacement,
                      _replacement!.text.isNotEmpty,
                    ),
                ],
                if (_busy) const LinearProgressIndicator(),
                const SizedBox(height: Space.md),
                FilledButton(
                  onPressed: _busy ? null : _apply,
                  child: Text(_revokeAll ? s.revoke : s.approve),
                ),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() => _reviewing = false),
                  child: Text(s.back),
                ),
              ] else ...[
                if (row.account case final account?
                    when widget.backend is SourceAccounts)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.account_circle_outlined),
                    title: Text(managed ? s.sourceAccountTitle : s.signIn),
                    subtitle: Text(
                      account.connected
                          ? s.sourceAccountConnected
                          : account.canRenew
                          ? s.sourceAccountExpired
                          : s.sourceAccountReview,
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: _account,
                  ),
                if (row.canWrite)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.sourceAccessWrites),
                    subtitle: Text(s.sourceAccessWritesHint),
                    value: _writes,
                    onChanged: (value) => setState(() => _writes = value),
                  ),
                if (row.canReadSockets)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.sourceAccessSockets),
                    subtitle: Text(s.sourceAccessSocketsHint),
                    value: _sockets,
                    onChanged: (value) => setState(() => _sockets = value),
                  ),
                if (row.canReadEvents)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.sourceAccessEvents),
                    subtitle: Text(s.sourceAccessEventsHint),
                    value: _events,
                    onChanged: (value) => setState(() => _events = value),
                  ),
                if (row.canUseCookies)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.sourceAccessCookies),
                    subtitle: Text(s.sourceAccessCookiesHint),
                    value: _cookies,
                    onChanged: (value) => setState(() => _cookies = value),
                  ),
                if (!managed && row.canUseToken && kIsWeb) ...[
                  Text(
                    row.account == null
                        ? s.sourceAccessNative
                        : s.sourceAccountNative,
                  ),
                  if (row.hasToken)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(s.sourceAccessClearToken),
                      value: !_token,
                      onChanged: (value) =>
                          setState(() => _token = value != true),
                    ),
                ] else if (!managed && row.canUseToken) ...[
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.sourceAccessToken),
                    value: _token,
                    onChanged: (value) => setState(() {
                      _token = value;
                      if (!value) _erase();
                      _issue = null;
                    }),
                  ),
                  if (_token) ...[
                    if (row.hasToken) Text(s.sourceAccessTokenPresent),
                    _secret(_bearer!, s.cloudAccessToken),
                    _secret(
                      _replacement!,
                      s.sourceAccessReplacement,
                      hint: s.sourceAccessReplacementHint,
                    ),
                  ] else if (row.hasToken)
                    Text(s.sourceAccessClearToken),
                ],
                if (_issue case final issue?)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      issue.label(s),
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                const SizedBox(height: Space.md),
                FilledButton(
                  onPressed: change && !(kIsWeb && _token && !managed)
                      ? () => _review()
                      : null,
                  child: Text(s.sourceAccessReview),
                ),
                if (_granted(row))
                  OutlinedButton(
                    onPressed: () => _review(revoke: true),
                    child: Text(s.sourceAccessRevoke),
                  ),
              ],
            ],
            TextButton(
              onPressed: _busy ? null : () => Navigator.pop(context),
              child: Text(s.cancel),
            ),
          ],
        ),
      ),
    );
  }
}
