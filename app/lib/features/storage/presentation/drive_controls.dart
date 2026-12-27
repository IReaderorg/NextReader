part of 'sync_backup_page.dart';

class _DriveControls extends StatefulWidget {
  const _DriveControls({
    required this.state,
    required this.reviewScope,
    required this.store,
    required this.busy,
    required this.submit,
    required this.hasLibrary,
    required this.onChanged,
  });
  final CloudSyncState state;
  final int reviewScope;
  final CloudSyncStore store;
  final bool busy;
  final _SubmitCloud submit;
  final bool hasLibrary;
  final VoidCallback? onChanged;

  @override
  State<_DriveControls> createState() => _DriveControlsState();
}

class _DriveControlsState extends State<_DriveControls> {
  late final _client = TextEditingController(text: widget.state.drive.clientId);
  Uri? _authorization;
  List<_DriveCopy>? _files;
  _DriveCopy? _selected;
  final _previews = <_DriveCopy, BackupReport>{};
  bool _requireRevision = false;
  ModalRoute<dynamic>? _reviewDialog;
  SecurityController? _owner;
  Object? _reading;
  int? _session;
  int _scope = 0;
  bool _private = false;
  CloudIssue? _listIssue;
  bool _reviewing = false;
  Timer? _timer;
  String? _transfer;
  DriveProgress? _progress;
  bool _cancelling = false;
  static int _sequence = 0;

  int get _revision => widget.state.revision;
  CloudDrive get _drive => widget.state.drive;

  void _forgetCopies([CloudSyncStore? previousStore]) {
    final id = _transfer;
    if (id != null && !_cancelling) {
      final store = previousStore ?? widget.store;
      unawaited(store.cancel(id).catchError((Object _) {}));
    }
    _scope++;
    _files = null;
    _selected = null;
    _previews.clear();
    _listIssue = null;
    _timer?.cancel();
    _transfer = null;
    _progress = null;
    _cancelling = false;
    final dialog = _reviewDialog;
    _reviewDialog = null;
    if (dialog != null) {
      scheduleMicrotask(() {
        if (dialog.isActive) dialog.navigator?.removeRoute(dialog);
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final owner = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    final hidden =
        owner?.sealed == true ||
        owner?.session.adultLocked == true ||
        reading?.incognito == true;
    if (!identical(owner, _owner) ||
        !identical(reading, _reading) ||
        _session != owner?.coverSession ||
        _private != hidden) {
      _authorization = null;
      _forgetCopies();
    }
    _owner = owner;
    _session = owner?.coverSession;
    _reading = reading;
    _private = hidden;
  }

  @override
  void didUpdateWidget(_DriveControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.state.drive;
    if (!identical(oldWidget.store, widget.store)) _requireRevision = false;
    final changedAccount =
        !identical(oldWidget.store, widget.store) ||
        before.accountLabel != _drive.accountLabel;
    final changedClient = before.clientId != _drive.clientId;
    if (changedAccount ||
        (changedClient &&
            (_client.text == before.clientId ||
                _client.text.trim() == _drive.clientId ||
                _drive.pending))) {
      _client.text = _drive.clientId;
    }
    if (!_drive.pending ||
        changedAccount ||
        (changedClient && before.pending)) {
      _authorization = null;
    }
    if (widget.reviewScope != oldWidget.reviewScope ||
        before.hasAccessToken != _drive.hasAccessToken ||
        before.pending != _drive.pending ||
        changedAccount ||
        changedClient ||
        oldWidget.state.revision != _revision) {
      _forgetCopies(oldWidget.store);
    }
  }

  bool _current(CloudSyncStore store, int revision, int scope) =>
      mounted &&
      scope == _scope &&
      !_private &&
      _drive.hasAccessToken &&
      !_drive.pending &&
      identical(widget.store, store) &&
      _revision == revision &&
      identical(_owner, SecurityScope.maybeOf(context)) &&
      _owner?.sealed != true &&
      _owner?.session.adultLocked != true &&
      _session == _owner?.coverSession &&
      identical(_reading, ReadingScope.maybeOf(context)) &&
      ReadingScope.maybeOf(context)?.incognito != true &&
      ModalRoute.isCurrentOf(context) == true;

  bool _sameDrive(CloudSyncState latest) =>
      latest.revision == _revision &&
      latest.drive.accountLabel == _drive.accountLabel &&
      latest.drive.clientId == _drive.clientId &&
      latest.drive.hasAccessToken &&
      !latest.drive.pending;

  @override
  void dispose() {
    _forgetCopies();
    _client.dispose();
    super.dispose();
  }

  // Account dialogs cover this route. Keep the original store and lock
  // session through dismissal, before handing any reply to the store.
  bool Function() _accountSession() {
    final scope = _scope;
    final state = widget.state;
    final store = widget.store;
    final owner = _owner;
    final session = _session;
    final adultLocked = owner?.session.adultLocked;
    final reading = ReadingScope.maybeOf(context);
    final private = reading?.incognito;
    return () =>
        mounted &&
        scope == _scope &&
        identical(state, widget.state) &&
        identical(store, widget.store) &&
        identical(owner, SecurityScope.maybeOf(context)) &&
        owner?.coverSession == session &&
        owner?.sealed != true &&
        owner?.session.adultLocked == adultLocked &&
        identical(reading, ReadingScope.maybeOf(context)) &&
        reading?.incognito == private &&
        ModalRoute.isCurrentOf(context) == true;
  }

  Future<void> _start() async {
    if (!mounted || widget.busy || _reviewing) return;
    final current = _accountSession();
    if (!current()) return;
    final reply = context.l10n.cloudReply;
    await widget.submit(() async {
      if (!current()) return null;
      final store = widget.store;
      final config = _client.text.trim() == _drive.clientId
          ? widget.state
          : await store.configureDrive(
              _revision,
              _client.text,
              _drive.accountLabel,
            );
      if (!current()) return config;
      final auth = await store.beginAuthorization(config.revision, reply);
      if (!current()) return auth.state;
      _authorization = auth.url;
      final opened = await store.openAuthorization(auth.url);
      if (!mounted || !current()) return auth.state;
      if (!opened) {
        notify(context, context.l10n.cloudBrowserFailed);
      }
      return auth.state;
    });
  }

  Future<void> _accountPrompt({
    required String title,
    required String action,
    required List<PromptField> fields,
    required Future<CloudSyncState> Function(
      CloudSyncStore store,
      int revision,
      List<String> values,
    )
    submit,
    String? hint,
  }) async {
    if (!mounted || widget.busy || _reviewing) return;
    final current = _accountSession();
    if (!current()) return;
    final scope = _scope;
    final store = widget.store;
    final revision = _revision;
    List<String>? entered;
    setState(() => _reviewing = true);
    try {
      final values = await showInputPrompt(
        context,
        title: title,
        hint: hint,
        action: action,
        fields: fields,
        onRoute: (route) => _watch(route, scope, account: true),
      );
      entered = values;
      if (values == null || !current() || widget.busy) return;
      await widget.submit(() async {
        if (!current()) return null;
        final next = await submit(store, revision, values);
        if (current()) _forgetCopies();
        return next;
      });
    } finally {
      entered?.clear();
      _reviewDialog = null;
      if (mounted) setState(() => _reviewing = false);
    }
  }

  Future<void> _finish() {
    final s = context.l10n;
    return _accountPrompt(
      title: s.cloudFinish,
      hint: s.cloudFinishHint,
      action: s.continueAction,
      fields: [
        PromptField('oauth-callback-input', s.cloudCallback, secret: true),
        PromptField('google-client-secret-input', s.cloudSecret, secret: true),
      ],
      submit: (store, revision, values) =>
          store.exchange(revision, values.first, clientSecret: values.last),
    );
  }

  Future<void> _saveToken() {
    final s = context.l10n;
    return _accountPrompt(
      title: s.cloudUseToken,
      hint: s.cloudTokenHint,
      action: s.connect,
      fields: [
        PromptField(
          'google-access-token-input',
          s.cloudAccessToken,
          secret: true,
        ),
        PromptField(
          'google-refresh-token-input',
          s.cloudRefreshInput,
          secret: true,
        ),
      ],
      submit: (store, revision, values) =>
          store.saveToken(revision, values.first, refreshToken: values.last),
    );
  }

  Future<void> _refresh() {
    final s = context.l10n;
    return _accountPrompt(
      title: s.cloudRefreshToken,
      action: s.refresh,
      fields: [
        PromptField('google-client-secret-input', s.cloudSecret, secret: true),
      ],
      submit: (store, revision, values) =>
          store.refresh(revision, clientSecret: values.first),
    );
  }

  Future<void> _disconnect() async {
    if (!mounted || widget.busy || _reviewing) return;
    final current = _accountSession();
    if (!current()) return;
    final s = context.l10n;
    final scope = _scope;
    final store = widget.store;
    final revision = _revision;
    setState(() => _reviewing = true);
    try {
      final approved = await _confirm(
        context,
        s.disconnect,
        s.cloudForgetDrive,
        s.disconnect,
        onRoute: (route) => _watch(route, scope, account: true),
      );
      if (!approved || !current() || widget.busy) return;
      await widget.submit(() => store.disconnect(revision));
    } finally {
      _reviewDialog = null;
      if (mounted) setState(() => _reviewing = false);
    }
  }

  void _listed(List<_DriveCopy> files) {
    _files = List<_DriveCopy>.unmodifiable(files);
    if (!files.contains(_selected)) _selected = null;
    _previews.removeWhere((file, _) => !files.contains(file));
    _listIssue = null;
  }

  Future<List<_DriveCopy>?> _copies(
    CloudSyncStore store,
    bool Function() current, {
    bool legacy = false,
  }) async {
    final Object provider = store;
    // Repeated filenames are normal. A repeated file ID makes the target
    // ambiguous and can also make the last copy look like two backups.
    final seen = <String>{};
    bool invalid(DriveFile file) => file.id.isEmpty || !seen.add(file.id);
    if (!legacy && provider is ReviewedDriveBackups) {
      final choices = await provider.backupChoices();
      if (!current()) return null;
      if (choices != null) {
        _requireRevision = true;
        if (choices.any(
          (choice) => choice.revision.isEmpty || invalid(choice.file),
        )) {
          throw const CloudException(CloudIssue.stale);
        }
        return [
          for (final choice in choices) (file: choice.file, choice: choice),
        ];
      }
    }
    // A provider that has supplied a reviewed listing may never silently
    // revert to actions authorized by file ID alone.
    if (_requireRevision) throw const CloudException(CloudIssue.stale);
    final files = await store.listBackups();
    if (files.any(invalid)) throw const CloudException(CloudIssue.stale);
    return [for (final file in files) (file: file, choice: null)];
  }

  void _staleCopies() => setState(() {
    _files = null;
    _selected = null;
    _previews.clear();
    _listIssue = CloudIssue.stale;
  });

  // The provider can switch accounts in another window without rebuilding
  // this page. Do not expose the new account's filenames under an old label.
  Future<CloudSyncState?> _changedDrive(
    CloudSyncStore store,
    bool Function() current,
  ) async {
    final latest = await store.load();
    if (!mounted || !current() || _sameDrive(latest)) return null;
    setState(_forgetCopies);
    notify(context, context.l10n.cloudStale);
    return latest;
  }

  Future<void> _list() => widget.submit(() async {
    final revision = _revision;
    final store = widget.store;
    final scope = _scope;
    bool current() => _current(store, revision, scope);
    if (!current() || _reviewing) return null;
    try {
      final before = await _changedDrive(store, current);
      if (before != null || !current()) return before;
      final files = await _copies(store, current);
      if (files != null && current()) {
        final after = await _changedDrive(store, current);
        if (after != null || !current()) return after;
        final previous = _selected;
        setState(() {
          _listed(files);
          if (previous != null && _selected == null) {
            _listIssue = CloudIssue.stale;
          }
        });
      }
    } on CloudException catch (error) {
      if (!current()) return null;
      if (error.issue == CloudIssue.stale) {
        _staleCopies();
        return null;
      }
      if (error.issue != CloudIssue.network &&
          error.issue != CloudIssue.remote &&
          error.issue != CloudIssue.busy) {
        rethrow;
      }
      setState(() => _listIssue = error.issue);
    }
    return null;
  });

  String _copyLabel(_DriveCopy copy, int index, int count) {
    final s = context.l10n;
    final file = copy.file;
    return [
      s.providersDrive,
      if (_drive.accountLabel.isNotEmpty) '\u2068${_drive.accountLabel}\u2069',
      '\u2066${s.formatNumber(index + 1)} / ${s.formatNumber(count)}\u2069',
      '\u2068${file.name}\u2069',
      ..._driveMetadata(context, copy),
      s.backupDriveId('\u2066${file.id}\u2069'),
    ].join('\n');
  }

  Future<void> _choose(
    List<_DriveCopy> listed,
    int index, {
    required bool delete,
  }) async {
    if (widget.busy || _reviewing || !identical(listed, _files)) return;
    final copy = listed[index];
    final choice = copy.choice;
    if (choice == null && _requireRevision) return;
    final revision = _revision;
    final store = widget.store;
    final scope = _scope;
    if (!_current(store, revision, scope) || !delete && !widget.hasLibrary) {
      return;
    }
    final s = context.l10n;
    final previous = _selected;
    setState(() => _reviewing = true);
    try {
      final label = _copyLabel(copy, index, listed.length);
      final confirmed = await _confirm(
        context,
        delete ? s.backupDeleteDrive : s.cloudBackups,
        delete
            ? [
                s.cloudDeleteBackup(label),
                if (listed.length == 1) s.libraryCareDriveOnlyCopy,
                s.libraryCareDriveSafety,
              ].join('\n\n')
            : label,
        delete ? s.delete : s.backupPreview,
        onRoute: (route) => _watch(route, scope),
      );
      _reviewDialog = null;
      bool sameListing() =>
          _current(store, revision, scope) &&
          identical(listed, _files) &&
          listed[index] == copy;
      if (!confirmed ||
          !sameListing() ||
          widget.busy ||
          previous != _selected) {
        return;
      }
      // Only a confirmed preview changes the candidate. A delete targets
      // its own reviewed copy, even when another backup is selected.
      if (!delete) setState(() => _selected = copy);
      bool current() =>
          sameListing() && _selected == (delete ? previous : copy);
      await widget.submit(() async {
        // A filename alone cannot identify a copy. Recheck both the account
        // snapshot and the selected record before acting on a remote listing.
        final before = await _changedDrive(store, current);
        if (before != null || !current()) return before;
        try {
          final refreshed = await _copies(
            store,
            current,
            legacy: choice == null,
          );
          if (!mounted || refreshed == null || !current()) return null;
          final after = await _changedDrive(store, current);
          if (!mounted || after != null || !current()) return after;
          if (!refreshed.contains(copy) ||
              delete && listed.length > 1 && refreshed.length == 1) {
            setState(() => _listed(refreshed));
            notify(context, context.l10n.cloudStale);
            return null;
          }
          if (!delete) {
            if (!widget.hasLibrary) return null;
            return await _restore(copy, current);
          }
          if (choice != null) {
            await (store as ReviewedDriveBackups).deleteChoice(choice);
          } else {
            await store.deleteBackup(copy.file);
          }
          if (current()) {
            setState(
              () => _listed(
                refreshed
                    .where((item) => item.file.id != copy.file.id)
                    .toList(),
              ),
            );
          }
        } on CloudException catch (error) {
          if (error.issue != CloudIssue.stale) rethrow;
          if (current()) _staleCopies();
          return null;
        }
        return null;
      });
    } finally {
      _reviewDialog = null;
      if (mounted) setState(() => _reviewing = false);
    }
  }

  void _watch(ModalRoute<dynamic> route, int scope, {bool account = false}) {
    if (!mounted ||
        scope != _scope ||
        _owner?.sealed == true ||
        (_private && !account)) {
      scheduleMicrotask(() {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
    } else if (route.isCurrent) {
      _reviewDialog = route;
    }
  }

  // Only request another sample after the previous one has completed.
  // A missed progress sample never changes the outcome of a transfer.
  void _poll(String id) {
    final scope = _scope;
    _timer = Timer(const Duration(milliseconds: 400), () async {
      try {
        final value = await widget.store.progress(id);
        if (mounted && scope == _scope && id == _transfer && value != null) {
          setState(() => _progress = value);
        }
      } catch (_) {
        // The upload or preview RPC reports the authoritative failure.
      } finally {
        if (mounted && scope == _scope && id == _transfer) _poll(id);
      }
    });
  }

  void _endTransfer() {
    _timer?.cancel();
    if (!mounted) return;
    setState(() {
      _transfer = null;
      _progress = null;
      _cancelling = false;
    });
  }

  Future<CloudSyncState?> _runTransfer(
    Future<CloudSyncState?> Function(String id) operation,
  ) async {
    final id =
        '${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(this)}-${_sequence++}';
    setState(() => _transfer = id);
    _poll(id);
    try {
      return await operation(id);
    } finally {
      if (_transfer == id) _endTransfer();
    }
  }

  Future<void> _cancel(String id) async {
    if (!mounted || _transfer != id || _cancelling) return;
    setState(() => _cancelling = true);
    try {
      await widget.store.cancel(id);
    } catch (error) {
      if (!mounted || _transfer != id) return;
      setState(() => _cancelling = false);
      notify(
        context,
        _message(
          context.l10n,
          error is CloudException ? error.issue : CloudIssue.unknown,
        ),
      );
    }
  }

  Future<void> _upload() async {
    final s = context.l10n;
    final revision = _revision;
    final store = widget.store;
    final scope = _scope;
    if (!_current(store, revision, scope) || widget.busy || _reviewing) return;
    final approved = await _confirm(
      context,
      s.cloudUploadBackup,
      [
        s.providersDrive,
        if (_drive.accountLabel.isNotEmpty) _drive.accountLabel,
        s.cloudUploadConsent,
      ].join('\n\n'),
      s.cloudUpload,
      onRoute: (route) => _watch(route, scope),
    );
    _reviewDialog = null;
    if (!approved || !_current(store, revision, scope) || widget.busy) return;
    await widget.submit(() async {
      // Another window may have changed the Drive account during approval.
      bool current() => _current(store, revision, scope) && widget.hasLibrary;
      final changed = await _changedDrive(store, current);
      if (changed != null || !current()) return changed;
      return _runTransfer((id) async {
        final file = await store.upload(id, revision: revision);
        if (!mounted || !_current(store, revision, scope)) return null;
        if (_files case final listed?) {
          setState(() {
            // Upload returns a receipt, not a revision. The user can request
            // a fresh listing before previewing or deleting this new copy.
            final _DriveCopy receipt = (file: file, choice: null);
            _listed([receipt, ...listed.where((f) => f.file.id != file.id)]);
            if (!_requireRevision) _selected = receipt;
          });
        }
        notify(context, context.l10n.cloudUploaded(file.name));
        return null;
      });
    });
  }

  Future<CloudSyncState?> _restore(
    _DriveCopy copy,
    bool Function() current,
  ) => _runTransfer((id) async {
    final store = widget.store;
    final scope = _scope;
    final choice = copy.choice;
    CloudSyncState? changedAccount;
    Future<bool> approve(BackupReport report) async {
      if (!current() || _cancelling || id != _transfer) {
        return false;
      }
      _endTransfer();
      final downloaded = await store.load();
      if (!mounted || !current() || !widget.hasLibrary) return false;
      if (!_sameDrive(downloaded)) {
        changedAccount = downloaded;
        return false;
      }
      final approved = await showBackupPreview(
        context,
        report,
        fromDrive: true,
        onRoute: (route) => _watch(route, scope),
      );
      _reviewDialog = null;
      if (!current() || !widget.hasLibrary) return false;
      // Comparison reports on a declined restore also belong to this
      // account. Recheck before retaining one or approving the apply.
      final latest = await store.load();
      if (!current() || !widget.hasLibrary) return false;
      if (!_sameDrive(latest)) {
        changedAccount = latest;
        return false;
      }
      if (!approved) {
        // Keep only the two most recent reports for local comparison. The
        // store discards the preview token and every restore needs new review.
        setState(() {
          _previews.remove(copy);
          _previews[copy] = report;
          if (_previews.length > 2) _previews.remove(_previews.keys.first);
        });
        return false;
      }
      return true;
    }

    if (choice == null && _requireRevision) {
      throw const CloudException(CloudIssue.stale);
    }
    final result = choice == null
        ? await store.restore(copy.file, id, approve)
        : await (store as ReviewedDriveBackups).restoreChoice(
            choice,
            id,
            approve,
          );
    if (mounted && changedAccount != null && current()) {
      setState(_forgetCopies);
      notify(context, context.l10n.cloudStale);
      return changedAccount;
    }
    if (result == null || !mounted || !current()) return null;
    _previews.clear();
    notify(
      context,
      backupRestoreMessage(context, result, driveFile: copy.file.name),
    );
    widget.onChanged?.call();
    return store.load();
  });

  Widget _transferStatus() {
    final s = context.l10n;
    final id = _transfer;
    final bytes = _progress?.bytes ?? 0;
    final total = _progress?.total;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: Space.sm),
        LinearProgressIndicator(
          value: total == null || total <= 0
              ? null
              : (bytes / total).clamp(0.0, 1.0),
        ),
        Text(
          total == null || total <= 0
              ? s.cloudTransfer(bytes)
              : s.cloudTransferOf(bytes, total),
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            key: const ValueKey('drive-transfer-cancel'),
            onPressed: _cancelling || id == null ? null : () => _cancel(id),
            child: Text(s.cancel),
          ),
        ),
      ],
    );
  }

  Widget _file(List<_DriveCopy> listed, int index) {
    final s = context.l10n;
    final copy = listed[index];
    final file = copy.file;
    final candidate = _selected;
    final selected = candidate == copy;
    final selectable =
        widget.hasLibrary &&
        listed.length > 1 &&
        (!_requireRevision || copy.choice != null);
    final busy = widget.busy || _reviewing;
    final theme = Theme.of(context);
    return Semantics(
      key: ValueKey(file.id),
      container: true,
      selected: selected,
      child: Card.filled(
        color: selected ? theme.colorScheme.secondaryContainer : null,
        margin: const EdgeInsets.only(top: Space.sm),
        child: Padding(
          padding: const EdgeInsets.all(Space.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: Space.sm,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (selected && !selectable)
                    const Icon(Icons.check_circle_outline),
                  Text(
                    '${s.formatNumber(index + 1)} / ${s.formatNumber(listed.length)}',
                    textDirection: TextDirection.ltr,
                    style: theme.textTheme.labelLarge,
                  ),
                  if (selectable)
                    Semantics(
                      label: s.libraryCarePreviewNumber(index + 1),
                      child: ChoiceChip(
                        label: Text(selected ? s.selected : s.select),
                        selected: selected,
                        onSelected: busy
                            ? null
                            : (value) {
                                if (!mounted ||
                                    widget.busy ||
                                    _reviewing ||
                                    !widget.hasLibrary ||
                                    !identical(listed, _files) ||
                                    candidate != _selected ||
                                    !_current(
                                      widget.store,
                                      _revision,
                                      _scope,
                                    )) {
                                  return;
                                }
                                setState(() => _selected = value ? copy : null);
                              },
                      ),
                    ),
                ],
              ),
              MetadataLabel(file.name, maxLines: selected ? 6 : 2),
              for (final line in _driveMetadata(context, copy))
                Text(line, style: theme.textTheme.bodyMedium),
              Text(
                s.backupDriveId('\u2066${file.id}\u2069'),
                maxLines: selected ? null : 1,
                overflow: selected ? null : TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
              if (_requireRevision && copy.choice == null)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    onPressed: busy ? null : _list,
                    icon: const Icon(Icons.refresh_rounded),
                    label: Text(s.cloudList),
                  ),
                )
              else
                _Actions([
                  if (widget.hasLibrary)
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => _choose(listed, index, delete: false),
                      child: Text(s.backupPreview),
                    ),
                  IconButton(
                    tooltip: s.backupDeleteDrive,
                    onPressed: busy
                        ? null
                        : () => _choose(listed, index, delete: true),
                    icon: const Icon(Icons.delete_outline_rounded),
                  ),
                ]),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final browser = widget.store.supportsBrowserAuthorization;
    final busy = widget.busy || _reviewing;
    final files = _files;
    final selected = _selected;
    final accountCurrent = _accountSession();
    return _Section(s.cloudDriveTitle, [
      Text(
        _drive.connected
            ? s.cloudDriveConnected
            : browser
            ? s.cloudDriveHint
            : s.cloudTokenHint,
      ),
      if (!_private && _drive.accountLabel.isNotEmpty)
        MetadataLabel(_drive.accountLabel),
      const SizedBox(height: Space.sm),
      TextField(
        key: const ValueKey('google-client-id'),
        controller: _client,
        enabled: !busy && !_drive.pending,
        autocorrect: false,
        enableSuggestions: false,
        textDirection: TextDirection.ltr,
        decoration: InputDecoration(labelText: s.cloudClientId),
      ),
      const SizedBox(height: Space.sm),
      _Actions([
        if (!_drive.pending) ...[
          OutlinedButton(
            onPressed: busy
                ? null
                : () => widget.submit(() async {
                    final state = await widget.store.configureDrive(
                      _revision,
                      _client.text,
                      _drive.accountLabel,
                    );
                    if (context.mounted) {
                      notify(context, context.l10n.cloudSettingsSaved);
                    }
                    return state;
                  }),
            child: Text(s.cloudSaveClient),
          ),
          if (browser)
            FilledButton(
              onPressed: busy ? null : _start,
              child: Text(s.cloudStart),
            ),
          OutlinedButton(
            key: const ValueKey('google-connect-token-btn'),
            onPressed: busy ? null : _saveToken,
            child: Text(s.cloudUseToken),
          ),
        ] else ...[
          if (_authorization case final url?)
            OutlinedButton.icon(
              onPressed: busy
                  ? null
                  : () {
                      if (accountCurrent() && url == _authorization) {
                        unawaited(copyText(context, url.toString()));
                      }
                    },
              icon: const Icon(Icons.copy_rounded),
              label: Text(s.cloudCopyUrl),
            ),
          FilledButton(
            onPressed: busy ? null : _finish,
            child: Text(s.cloudFinish),
          ),
          TextButton(
            onPressed: busy
                ? null
                : () {
                    if (accountCurrent() && _drive.pending) {
                      unawaited(
                        widget.submit(
                          () => widget.store.cancelAuthorization(_revision),
                        ),
                      );
                    }
                  },
            child: Text(s.cancel),
          ),
        ],
        if (_drive.hasRefreshToken && !_drive.pending)
          OutlinedButton.icon(
            onPressed: busy ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
            label: Text(s.cloudRefreshToken),
          ),
        if (_drive.connected)
          TextButton(
            onPressed: busy ? null : _disconnect,
            child: Text(s.disconnect),
          ),
        if (trackingSupported)
          TextButton.icon(
            onPressed: () => showTrackingSettings(context),
            icon: const Icon(Icons.sync_outlined),
            label: Text(s.cloudTracker),
          ),
      ]),
      if (_drive.hasAccessToken && _private)
        Text(s.libraryCareDrivePrivate)
      else if (_drive.hasAccessToken && !_drive.pending) ...[
        const Divider(height: Space.xl),
        Text(s.cloudBackups, style: Theme.of(context).textTheme.labelLarge),
        _Actions([
          if (widget.hasLibrary)
            FilledButton.icon(
              key: const ValueKey('drive-upload-nrb-btn'),
              onPressed: busy ? null : _upload,
              icon: const Icon(Icons.cloud_upload_outlined),
              label: Text(s.cloudUploadBackup),
            ),
          OutlinedButton.icon(
            key: const ValueKey('drive-list-nrb-btn'),
            onPressed: busy ? null : _list,
            icon: const Icon(Icons.cloud_download_outlined),
            label: Text(s.cloudList),
          ),
        ]),
        if (files != null &&
            selected != null &&
            (_transfer == null || _reviewing))
          Semantics(
            liveRegion: true,
            child: Text(
              [
                s.selected,
                _copyLabel(selected, files.indexOf(selected), files.length),
              ].join('\n'),
            ),
          ),
        if (_transfer != null) ...[
          if (!_reviewing) Text(s.cloudUploadBackup),
          _transferStatus(),
        ],
        if (_listIssue case final issue?)
          Semantics(
            liveRegion: true,
            child: Text(
              _message(s, issue),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        if (files != null)
          if (files.isEmpty)
            Text(s.cloudNoBackups)
          else
            _RemoteBackupPicker(
              key: ValueKey(_scope),
              files: files,
              previews: _previews,
              selected: selected,
              busy: busy,
              row: (index) => _file(files, index),
            ),
      ],
    ], icon: Icons.cloud_outlined);
  }
}
