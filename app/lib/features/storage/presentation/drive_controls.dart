part of 'sync_backup_page.dart';

class _DriveControls extends StatefulWidget {
  const _DriveControls({
    required this.state,
    required this.store,
    required this.busy,
    required this.submit,
    required this.hasLibrary,
    required this.onChanged,
  });
  final CloudSyncState state;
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
  List<DriveFile>? _files;
  Timer? _timer;
  String? _transfer;
  DriveProgress? _progress;
  bool _cancelling = false;
  static int _sequence = 0;

  int get _revision => widget.state.revision;
  CloudDrive get _drive => widget.state.drive;

  @override
  void didUpdateWidget(_DriveControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.state.drive;
    final changedAccount = oldWidget.store != widget.store ||
        before.accountLabel != _drive.accountLabel;
    final changedClient = before.clientId != _drive.clientId;
    if (changedAccount ||
        (changedClient && (_client.text == before.clientId ||
            _client.text.trim() == _drive.clientId || _drive.pending))) {
      _client.text = _drive.clientId;
    }
    if (!_drive.pending || changedAccount) _authorization = null;
    if (!_drive.hasAccessToken || changedAccount || changedClient) {
      _files = null;
    }
  }

  bool _current(CloudSyncStore store, int revision) =>
      mounted && widget.store == store && _revision == revision &&
      ModalRoute.isCurrentOf(context) == true;

  @override
  void dispose() {
    _client.dispose();
    _timer?.cancel();
    final id = _transfer;
    if (id != null && !_cancelling) {
      unawaited(widget.store.cancel(id).catchError((Object _) {}));
    }
    super.dispose();
  }

  Future<void> _start() async {
    final reply = context.l10n.cloudReply;
    await widget.submit(() async {
      final store = widget.store;
      final config = _client.text.trim() == _drive.clientId
          ? widget.state
          : await store.configureDrive(
              _revision,
              _client.text,
              _drive.accountLabel,
            );
      if (!mounted) return config;
      final auth = await store.beginAuthorization(config.revision, reply);
      if (!mounted) return auth.state;
      _authorization = auth.url;
      if (!await store.openAuthorization(auth.url) && mounted) {
        notify(context, context.l10n.cloudBrowserFailed);
      }
      return auth.state;
    });
  }

  Future<void> _finish() async {
    final s = context.l10n;
    final revision = _revision;
    final values = await showInputPrompt(
      context,
      title: s.cloudFinish,
      hint: s.cloudFinishHint,
      action: s.continueAction,
      fields: [
        PromptField('oauth-callback-input', s.cloudCallback, secret: true),
        PromptField('google-client-secret-input', s.cloudSecret, secret: true),
      ],
    );
    if (values == null || !mounted) return;
    await widget.submit(() async {
      final state = await widget.store.exchange(
        revision,
        values.first,
        clientSecret: values.last,
      );
      _files = null;
      return state;
    });
  }

  Future<void> _saveToken() async {
    final s = context.l10n;
    final revision = _revision;
    final values = await showInputPrompt(
      context,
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
    );
    if (values == null || !mounted) return;
    await widget.submit(() async {
      final state = await widget.store.saveToken(
        revision,
        values.first,
        refreshToken: values.last,
      );
      _files = null;
      return state;
    });
  }

  Future<void> _refresh() async {
    final s = context.l10n;
    final revision = _revision;
    final values = await showInputPrompt(
      context,
      title: s.cloudRefreshToken,
      action: s.refresh,
      fields: [
        PromptField('google-client-secret-input', s.cloudSecret, secret: true),
      ],
    );
    if (values == null || !mounted) return;
    await widget.submit(
      () => widget.store.refresh(revision, clientSecret: values.first),
    );
  }

  Future<void> _disconnect() async {
    final s = context.l10n;
    final revision = _revision;
    if (await _confirm(
          context,
          s.disconnect,
          s.cloudForgetDrive,
          s.disconnect,
        ) &&
        mounted) {
      await widget.submit(() => widget.store.disconnect(revision));
    }
  }

  Future<void> _list() => widget.submit(() async {
    final revision = _revision;
    final store = widget.store;
    final files = await store.listBackups();
    if (_current(store, revision)) setState(() => _files = files);
    return null;
  });

  Future<void> _delete(DriveFile file) async {
    final s = context.l10n;
    final revision = _revision;
    final store = widget.store;
    if (!await _confirm(
          context,
          s.backupDeleteDrive,
          s.cloudDeleteBackup(file.name),
          s.delete,
        ) ||
        !_current(store, revision)) {
      return;
    }
    await widget.submit(() async {
      await store.deleteBackup(file);
      if (_current(store, revision)) {
        setState(() => _files = _files?.where((f) => f.id != file.id).toList());
      }
      return null;
    });
  }

  // Only request another sample after the previous one has completed.
  // A missed progress sample never changes the outcome of a transfer.
  void _poll(String id) {
    _timer = Timer(const Duration(milliseconds: 400), () async {
      try {
        final value = await widget.store.progress(id);
        if (mounted && id == _transfer && value != null) {
          setState(() => _progress = value);
        }
      } catch (_) {
        // The upload or preview RPC reports the authoritative failure.
      } finally {
        if (mounted && id == _transfer) _poll(id);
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

  Future<void> _runTransfer(
    Future<CloudSyncState?> Function(String id) operation,
  ) => widget.submit(() async {
    final id =
        '${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(this)}-${_sequence++}';
    setState(() => _transfer = id);
    _poll(id);
    try {
      return await operation(id);
    } finally {
      if (_transfer == id) _endTransfer();
    }
  });

  Future<void> _cancel() async {
    final id = _transfer;
    if (id == null || _cancelling) return;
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
    if (!await _confirm(
          context,
          s.cloudUploadBackup,
          s.cloudUploadConsent,
          s.cloudUpload,
        ) ||
        !_current(store, revision)) {
      return;
    }
    await _runTransfer((id) async {
      final file = await store.upload(id);
      if (!_current(store, revision)) return null;
      if (_files case final listed?) {
        setState(
          () => _files = [file, ...listed.where((f) => f.id != file.id)],
        );
      }
      notify(context, context.l10n.cloudUploaded(file.name));
      return null;
    });
  }

  Future<void> _restore(DriveFile file) => _runTransfer((id) async {
    final revision = _revision;
    final store = widget.store;
    final result = await store.restore(file, id, (report) async {
      if (!_current(store, revision) || _cancelling || id != _transfer) {
        return false;
      }
      _endTransfer();
      final approved = await showBackupPreview(
        context,
        report,
        fromDrive: true,
      );
      return approved && _current(store, revision);
    });
    if (result == null || !mounted) return null;
    notify(
      context,
      backupRestoreMessage(context, result, driveFile: file.name),
    );
    widget.onChanged?.call();
    return widget.store.load();
  });

  Widget _transferStatus() {
    final s = context.l10n;
    final bytes = _progress?.bytes ?? 0;
    final total = _progress?.total;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: Space.sm),
        LinearProgressIndicator(
          value: total == null || total == 0
              ? null
              : (bytes / total).clamp(0.0, 1.0),
        ),
        Text(
          total == null
              ? s.cloudTransfer(bytes)
              : s.cloudTransferOf(bytes, total),
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            key: const ValueKey('drive-transfer-cancel'),
            onPressed: _cancelling ? null : _cancel,
            child: Text(s.cancel),
          ),
        ),
      ],
    );
  }

  Widget _file(DriveFile file) {
    final s = context.l10n;
    return Padding(
      padding: const EdgeInsets.only(top: Space.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MetadataLabel(file.name, maxLines: 2),
          _Actions([
            if (widget.hasLibrary)
              TextButton(
                onPressed: widget.busy ? null : () => _restore(file),
                child: Text(s.restore),
              ),
            IconButton(
              tooltip: s.backupDeleteDrive,
              onPressed: widget.busy ? null : () => _delete(file),
              icon: const Icon(Icons.delete_outline_rounded),
            ),
          ]),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final browser = widget.store.supportsBrowserAuthorization;
    final busy = widget.busy;
    final files = _files;
    return _Section(s.cloudDriveTitle, [
      Text(
        _drive.connected
            ? s.cloudDriveConnected
            : browser
            ? s.cloudDriveHint
            : s.cloudTokenHint,
      ),
      if (_drive.accountLabel.isNotEmpty) MetadataLabel(_drive.accountLabel),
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
              onPressed: busy ? null : () => copyText(context, url.toString()),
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
                : () => widget.submit(
                    () => widget.store.cancelAuthorization(_revision),
                  ),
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
      if (_drive.hasAccessToken) ...[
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
        if (_transfer != null) _transferStatus(),
        if (files != null)
          if (files.isEmpty)
            Text(s.cloudNoBackups)
          else
            _Rows(count: files.length, row: (index) => _file(files[index])),
      ],
    ], icon: Icons.cloud_outlined);
  }
}
