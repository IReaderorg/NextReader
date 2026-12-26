part of 'sync_backup_page.dart';

String _message(AppStrings s, CloudIssue issue) => switch (issue) {
  CloudIssue.invalid => s.cloudInvalid,
  CloudIssue.empty => s.cloudEmpty,
  CloudIssue.limit => s.cloudLimit,
  CloudIssue.stale => s.cloudStale,
  CloudIssue.storage => s.cloudStorage,
  CloudIssue.config => s.cloudConfigError,
  CloudIssue.account => s.cloudAccount,
  CloudIssue.requeue => s.cloudRequeue,
  CloudIssue.network => s.cloudNetwork,
  CloudIssue.rejected => s.cloudRejected,
  CloudIssue.remote => s.cloudRemote,
  CloudIssue.manifest => s.syncManifestConflict,
  CloudIssue.device => s.cloudDevice,
  CloudIssue.currentDevice => s.cloudCurrentDevice,
  CloudIssue.busy => s.cloudBusy,
  CloudIssue.authorization => s.cloudAuthorization,
  CloudIssue.expired => s.cloudExpired,
  CloudIssue.denied => s.cloudDenied,
  CloudIssue.callback => s.cloudBadCallback,
  CloudIssue.pending => s.cloudPending,
  CloudIssue.unavailable => s.cloudUnavailable,
  CloudIssue.chapterUnavailable => s.cloudChapterUnavailable,
  CloudIssue.preview => s.cloudPreview,
  CloudIssue.cancelled => s.cancelled,
  CloudIssue.disconnect => s.cloudDisconnectFirst,
  CloudIssue.unknown => s.cloudUnknown,
};

class _CloudPanel extends StatefulWidget {
  const _CloudPanel({
    required this.backupBusy,
    required this.runExclusive,
    required this.localRestores,
    required this.store,
    required this.config,
    required this.hasLibrary,
    required this.onChanged,
  });
  final CloudSyncStore store;
  final bool backupBusy;
  final Future<void> Function(Future<void> Function()) runExclusive;
  final int localRestores;
  final SyncConfig config;
  final bool hasLibrary;
  final VoidCallback? onChanged;

  @override
  State<_CloudPanel> createState() => _CloudPanelState();
}

typedef _CloudCommand = Future<CloudSyncState?> Function();
typedef _SubmitCloud = Future<void> Function(_CloudCommand command);

class _CloudPanelState extends State<_CloudPanel> {
  CloudSyncState? _snapshot;
  int? _recoveryRevision;
  CloudIssue? _failure;
  bool _running = false;
  bool get _busy => _running || widget.backupBusy;
  bool _reloadPending = false;

  @override
  void initState() {
    super.initState();
    _execute(widget.store.load);
  }

  @override
  void didUpdateWidget(_CloudPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.localRestores != oldWidget.localRestores) {
      // A local backup can restore a conflict policy. Preserve the current
      // transfer if the restore finishes while this page is behind a route.
      if (_running) {
        _reloadPending = true;
      } else {
        _execute(widget.store.load);
      }
    }
  }

  Future<void> _run(_CloudCommand command) =>
      widget.runExclusive(() => _execute(command));

  // Read-only loads can also run during initialization and after a restore.
  Future<void> _execute(_CloudCommand command) async {
    if (_running || !mounted) return;
    setState(() {
      _running = true;
      _failure = null;
    });
    try {
      final next = await command();
      if (!mounted) return;
      if (next != null) {
        _snapshot = next;
        _recoveryRevision = null;
      }
    } catch (error) {
      if (!mounted) return;
      final issue = error is CloudException ? error.issue : CloudIssue.unknown;
      // A stale revision or denied authorization can leave a different
      // account active. Read fresh flags without replaying the user's action.
      if (_snapshot != null &&
          (issue == CloudIssue.stale ||
              _snapshot!.drive.pending ||
              issue == CloudIssue.expired ||
              issue == CloudIssue.authorization ||
              issue == CloudIssue.denied)) {
        try {
          _snapshot = await widget.store.load();
        } catch (_) {
          _snapshot = null;
        }
      }
      if (!mounted) return;
      if (_snapshot == null) {
        _recoveryRevision = null;
        if (issue == CloudIssue.storage) {
          try {
            _recoveryRevision = await widget.store.recoveryRevision();
          } catch (_) {
            // A failed revision read allows retry only. Recovery must be
            // approved for a known revision and must never bypass it.
          }
        }
        _failure = issue;
      } else if (issue == CloudIssue.requeue) {
        _recoveryRevision = _snapshot!.revision;
      } else {
        notify(context, _message(context.l10n, issue));
      }
    } finally {
      if (mounted) {
        setState(() => _running = false);
        if (_reloadPending) {
          _reloadPending = false;
          unawaited(_execute(widget.store.load));
        }
      }
    }
  }

  // A dialog can outlive a restore, a provider change or a vault lock.
  bool Function() _reviewSession() {
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final snapshot = _snapshot;
    final config = widget.config;
    final restores = widget.localRestores;
    final store = widget.store;
    return () =>
        mounted &&
        !_busy &&
        ModalRoute.isCurrentOf(context) == true &&
        SecurityScope.maybeOf(context) == security &&
        security?.sealed != true &&
        security?.coverSession == session &&
        widget.store == store &&
        widget.localRestores == restores &&
        widget.config == config &&
        identical(_snapshot, snapshot);
  }

  Future<void> _reset(int revision) async {
    final s = context.l10n;
    final current = _reviewSession();
    if (await _confirm(
          context,
          s.cloudReset,
          s.cloudResetConsent,
          s.cloudReset,
        ) &&
        current() &&
        _recoveryRevision == revision) {
      await _run(() => widget.store.reset(revision));
    }
  }

  Widget _recovery(int revision) => TextButton(
    onPressed: _busy ? null : () => _reset(revision),
    child: Text(context.l10n.cloudReset),
  );

  Future<void> _sync(CloudSyncState current, {required bool library}) async {
    final config = widget.config;
    final endpoint = library ? config.libraryUrl : config.readingUrl;
    final host = Uri.tryParse(endpoint ?? '')?.authority ?? '';
    final s = context.l10n;
    if (host.isEmpty) {
      notify(context, s.cloudConfigError);
      return;
    }
    var manifest = false;
    final action = library ? s.cloudSyncLibrary : s.syncNow;
    final valid = _reviewSession();
    final consent = await _confirm(
      context,
      action,
      library ? s.cloudLibraryConsent(host) : s.cloudQueueConsent(host),
      action,
      option: library ? s.cloudManifest : null,
      onOption: (value) => manifest = value,
    );
    if (!consent || !valid()) return;
    await _run(() async {
      final next = library
          ? await widget.store.syncLibrary(
              current.revision,
              config,
              includeManifest: manifest,
            )
          : await widget.store.syncQueue(current.revision, config);
      if (!library && mounted) widget.onChanged?.call();
      return next;
    });
  }

  String _strategy(AppStrings s, CloudStrategy strategy) => switch (strategy) {
    CloudStrategy.keepLocal => s.cloudLocal,
    CloudStrategy.keepRemote => s.cloudRemoteChoice,
    CloudStrategy.mergeLatest => s.cloudLatest,
  };

  String _report(AppStrings s, CloudReport report) =>
      switch (report.operation) {
        CloudOperation.queue => s.cloudSummary(
          report.pushed,
          report.pulled,
          report.failed,
        ),
        CloudOperation.library => s.cloudLibrarySummary(
          report.pushed,
          report.failed,
        ),
        CloudOperation.keptLocal => s.cloudLocalChosen,
        CloudOperation.keptRemote => s.cloudRemoteChosen,
      };

  String _stamp(int timestamp) {
    final date = DateTime.fromMillisecondsSinceEpoch(timestamp);
    final labels = MaterialLocalizations.of(context);
    return context.l10n.cloudStamp(
      labels.formatMediumDate(date),
      labels.formatTimeOfDay(
        TimeOfDay.fromDateTime(date),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      ),
    );
  }

  String _position(AppStrings s, CloudPosition row) {
    if (row.chapter == null || row.progress == null) {
      return _stamp(row.updatedAtMs);
    }
    return s.cloudPosition(row.chapter! + 1, (row.progress! * 100).round());
  }

  Widget _pending(CloudMutation item) {
    final s = context.l10n;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: MetadataLabel(
        item.kind == CloudEntity.librarySnapshot
            ? (item.bookCount == null
                  ? s.cloudSnapshot
                  : s.cloudSnapshotCount(item.bookCount!))
            : (item.title.isEmpty ? s.cloudLegacyBook : item.title),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (item.chapter != null && item.progress != null)
            Text(
              s.cloudPosition(
                item.chapter! + 1,
                (item.progress! * 100).round(),
              ),
            ),
          if (item.failure case final failure?)
            Text(
              s.cloudAttempts(
                item.attempts,
                failure == CloudFailure.network
                    ? s.cloudNetwork
                    : s.cloudRejected,
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _resolve(
    CloudSyncState state,
    CloudConflict conflict,
    CloudChoice choice,
  ) async {
    final s = context.l10n;
    final valid = _reviewSession();
    final action = choice == CloudChoice.local
        ? s.cloudLocal
        : s.cloudRemoteChoice;
    final approved = await _confirm(
      context,
      action,
      [
        s.cloudLocalPosition(_position(s, conflict.local)),
        s.cloudRemotePosition(_position(s, conflict.remote)),
        conflict.remote.chapter == null
            ? s.cloudLegacyConflict
            : s.cloudConflictNote,
      ].join('\n\n'),
      action,
      subject: _conflictTitle(s, conflict),
    );
    if (!approved || !valid()) return;
    await _run(() async {
      final next = await widget.store.resolve(
        state.revision,
        conflict.id,
        choice,
      );
      if (mounted &&
          choice == CloudChoice.remote &&
          conflict.remote.chapter != null) {
        widget.onChanged?.call();
      }
      return next;
    });
  }

  String _conflictTitle(AppStrings s, CloudConflict conflict) =>
      conflict.kind == CloudEntity.librarySnapshot
          ? s.cloudSnapshot
          : conflict.title.isEmpty
          ? s.cloudLegacyBook
          : conflict.title;

  Widget _conflict(CloudSyncState state, CloudConflict conflict) {
    final s = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: Space.xl),
        MetadataLabel(
          _conflictTitle(s, conflict),
          style: Theme.of(context).textTheme.titleSmall,
        ),
        Text(s.cloudLocalPosition(_position(s, conflict.local))),
        Text(s.cloudRemotePosition(_position(s, conflict.remote))),
        Text(
          conflict.remote.chapter == null
              ? s.cloudLegacyConflict
              : s.cloudConflictNote,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        _Actions([
          for (final choice in CloudChoice.values)
            TextButton(
              onPressed: _busy
                  ? null
                  : () => _resolve(state, conflict, choice),
              child: Text(
                choice == CloudChoice.local
                    ? s.cloudLocal
                    : s.cloudRemoteChoice,
              ),
            ),
        ]),
      ],
    );
  }

  Widget _queue(CloudSyncState state) {
    final s = context.l10n;
    return _Section(
      s.cloudQueueTitle,
      [
        Text(s.cloudPolicy, style: Theme.of(context).textTheme.labelLarge),
        _Actions([
          for (final strategy in CloudStrategy.values)
            ChoiceChip(
              label: Text(_strategy(s, strategy)),
              selected: state.strategy == strategy,
              onSelected: _busy
                  ? null
                  : (_) => _run(
                      () => widget.store.setStrategy(state.revision, strategy),
                    ),
            ),
        ]),
        const SizedBox(height: Space.md),
        Text(s.cloudQueueTotals(state.queue.length, state.conflicts.length)),
        if (_recoveryRevision case final revision?) ...[
          Text(s.cloudRequeue),
          _recovery(revision),
        ],
        if (state.report case final report?) Text(_report(s, report)),
        if (state.lastSyncedAtMs > 0)
          Text(s.cloudLastSync(_stamp(state.lastSyncedAtMs))),
        const SizedBox(height: Space.sm),
        Text(s.cloudEnqueueHint, style: Theme.of(context).textTheme.bodySmall),
        _Actions([
          OutlinedButton.icon(
            onPressed: _busy
                ? null
                : () =>
                      _run(() => widget.store.enqueueSnapshot(state.revision)),
            icon: const Icon(Icons.add_rounded),
            label: Text(s.cloudEnqueue),
          ),
          FilledButton.icon(
            key: const ValueKey('cloud-sync-queue'),
            onPressed: _busy ? null : () => _sync(state, library: false),
            icon: const Icon(Icons.sync_rounded),
            label: Text(s.syncNow),
          ),
          if (widget.hasLibrary)
            OutlinedButton.icon(
              onPressed: _busy ? null : () => _sync(state, library: true),
              icon: const Icon(Icons.cloud_upload_outlined),
              label: Text(s.cloudSyncLibrary),
            ),
        ]),
        if (state.queue.isNotEmpty)
          _Rows(
            count: state.queue.length,
            row: (index) => _pending(state.queue[index]),
          ),
        if (state.conflicts.isNotEmpty)
          _Rows(
            count: state.conflicts.length,
            row: (index) => _conflict(state, state.conflicts[index]),
          ),
      ],
      icon: Icons.sync_problem_outlined,
      count: state.queue.length,
    );
  }

  Future<void> _editDevice(CloudSyncState state, [CloudDevice? device]) async {
    final s = context.l10n;
    final valid = _reviewSession();
    final values = await showInputPrompt(
      context,
      title: device == null ? s.cloudAddDevice : s.cloudRename,
      action: device == null ? s.add : s.save,
      fields: [
        PromptField(
          'device-name-input',
          s.cloudDeviceName,
          initial: device?.name ?? '',
        ),
        if (device == null)
          PromptField('device-platform-input', s.cloudPlatform),
      ],
    );
    if (values == null || !valid()) return;
    await _run(
      () => device == null
          ? widget.store.registerDevice(
              state.revision,
              values.first,
              values.last,
            )
          : widget.store.renameDevice(state.revision, device.id, values.first),
    );
  }

  Widget _device(CloudSyncState state, CloudDevice device) {
    final s = context.l10n;
    final platform = device.platform.isEmpty
        ? s.cloudCompanion
        : device.platform;
    final name = device.isCurrent
        ? (device.name.isEmpty
              ? s.cloudThisDevice
              : s.cloudCurrentName(device.name))
        : device.name;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        device.revoked
            ? Icons.block_rounded
            : device.isCurrent
            ? Icons.verified_user_rounded
            : Icons.devices_rounded,
      ),
      title: MetadataLabel(name),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            device.revoked
                ? s.cloudRevoked(platform, device.fingerprint)
                : s.cloudTrusted(platform, device.fingerprint),
          ),
          if (!device.revoked)
            _Actions([
              TextButton(
                onPressed: _busy ? null : () => _editDevice(state, device),
                child: Text(s.cloudRename),
              ),
              if (!device.isCurrent)
                TextButton(
                  onPressed: _busy
                      ? null
                      : () async {
                          final valid = _reviewSession();
                          if (await _confirm(
                                context,
                                s.revoke,
                                s.cloudRevoke(name),
                                s.revoke,
                              ) &&
                              valid()) {
                            await _run(
                              () => widget.store.revokeDevice(
                                state.revision,
                                device.id,
                              ),
                            );
                          }
                        },
                  child: Text(s.revoke),
                ),
            ]),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final state = _snapshot;
    if (state == null) {
      return _failure == null
          ? const LinearProgressIndicator()
          : Column(
              children: [
                _Retry(_message(s, _failure!), () => _run(widget.store.load)),
                if (_recoveryRevision case final revision?) _recovery(revision),
              ],
            );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _running
            ? Semantics(liveRegion: true, child: Text(s.loading))
            : const SizedBox.shrink(),
        _DriveControls(
          state: state,
          store: widget.store,
          busy: _busy,
          submit: _run,
          hasLibrary: widget.hasLibrary,
          onChanged: widget.onChanged,
        ),
        _queue(state),
        _Section(
          s.cloudDevices,
          [
            if (state.devices.isNotEmpty)
              _Rows(
                count: state.devices.length,
                row: (index) => _device(state, state.devices[index]),
              ),
            ActionTile(
              icon: Icons.add_to_home_screen_rounded,
              title: s.cloudAddDevice,
              onTap: _busy ? null : () => _editDevice(state),
            ),
          ],
          icon: Icons.devices_other_rounded,
          count: state.devices.where((device) => !device.revoked).length,
        ),
      ],
    );
  }
}

/// Small sections keep their natural height. Large queues build visible
/// rows only, independently of the other settings on the page.
class _Rows extends StatelessWidget {
  const _Rows({required this.count, required this.row});
  final int count;
  final Widget Function(int index) row;
  @override
  Widget build(BuildContext context) {
    if (count <= 3) {
      return Column(children: [for (var i = 0; i < count; i++) row(i)]);
    }
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * .45,
      child: ListView.builder(
        primary: false,
        itemCount: count,
        itemBuilder: (_, index) => row(index),
      ),
    );
  }
}
