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
  CloudIssue.upgrade => s.cloudDriveUpgrade,
  CloudIssue.chapterUnavailable => s.cloudChapterUnavailable,
  CloudIssue.preview => s.cloudPreview,
  CloudIssue.cancelled => s.cancelled,
  CloudIssue.disconnect => s.cloudDisconnectFirst,
  CloudIssue.unknown => s.cloudUnknown,
};

class _CloudPanel extends StatefulWidget {
  const _CloudPanel({
    super.key,
    required this.queueAnchor,
    required this.backupBusy,
    required this.runExclusive,
    required this.localRestores,
    required this.store,
    required this.config,
    required this.library,
    required this.onChanged,
  });
  final CloudSyncStore store;
  final GlobalKey queueAnchor;
  final bool backupBusy;
  final Future<void> Function(Future<void> Function()) runExclusive;
  final int localRestores;
  final SyncConfig config;
  final LibraryRepository? library;
  bool get hasLibrary => library != null;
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
  bool _queuePrivate = false;
  bool _queueStale = false;
  int _queueScope = 0;
  Object? _queueOwner;
  Object? _queueReading;
  int? _queueSession;
  final _choices = <CloudConflict, CloudChoice>{};
  ModalRoute<dynamic>? _reviewRoute;

  void _invalidateChoices() {
    _choices.clear();
    final route = _reviewRoute;
    _reviewRoute = null;
    if (route != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
    }
  }

  @override
  void dispose() {
    _invalidateChoices();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    final hidden =
        security?.sealed == true ||
        security?.session.adultLocked == true ||
        reading?.incognito == true;
    if (!identical(_queueOwner, security) ||
        !identical(_queueReading, reading) ||
        _queueSession != security?.coverSession ||
        _queuePrivate != hidden) {
      _queueScope++;
      _invalidateChoices();
      _queuePrivate = hidden;
      _queueOwner = security;
      _queueReading = reading;
      _queueSession = security?.coverSession;
    }
  }

  @override
  void initState() {
    super.initState();
    _execute(widget.store.load);
  }

  @override
  void didUpdateWidget(_CloudPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.store, oldWidget.store) ||
        !identical(widget.library, oldWidget.library) ||
        widget.config.revision != oldWidget.config.revision ||
        widget.config.configured != oldWidget.config.configured ||
        widget.config.requiresReview != oldWidget.config.requiresReview ||
        widget.config.authUrl != oldWidget.config.authUrl ||
        widget.config.readingUrl != oldWidget.config.readingUrl ||
        widget.config.libraryUrl != oldWidget.config.libraryUrl ||
        widget.localRestores != oldWidget.localRestores) {
      _queueScope++;
      _invalidateChoices();
      if (!identical(widget.store, oldWidget.store)) _queueStale = true;
    }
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
        if (_snapshot?.revision != next.revision) _invalidateChoices();
        _snapshot = next;
        _recoveryRevision = null;
      }
    } catch (error) {
      if (!mounted) return;
      final issue = error is CloudException ? error.issue : CloudIssue.unknown;
      if (issue == CloudIssue.stale ||
          issue == CloudIssue.account ||
          issue == CloudIssue.config ||
          issue == CloudIssue.requeue ||
          issue == CloudIssue.expired ||
          issue == CloudIssue.denied ||
          issue == CloudIssue.authorization) {
        // Expired credentials can still produce the same persisted revision.
        // Retire file reviews even if the next snapshot looks unchanged.
        _queueScope++;
        _invalidateChoices();
      }
      // A stale revision or denied authorization can leave a different
      // account active. Read fresh flags without replaying the user's action.
      if (_snapshot != null &&
          (issue == CloudIssue.stale ||
              issue == CloudIssue.account ||
              issue == CloudIssue.config ||
              _snapshot!.drive.pending ||
              issue == CloudIssue.expired ||
              issue == CloudIssue.authorization ||
              issue == CloudIssue.denied)) {
        try {
          final fresh = await widget.store.load();
          if (!mounted) return;
          if (_snapshot?.revision != fresh.revision) _invalidateChoices();
          _recoveryRevision = null;
          _snapshot = fresh;
        } catch (_) {
          if (!mounted) return;
          _invalidateChoices();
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

  ValueChanged<ModalRoute<dynamic>> _trackReview() {
    final scope = _queueScope;
    final snapshot = _snapshot;
    return (route) {
      if (!mounted || scope != _queueScope || !identical(snapshot, _snapshot)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (route.isActive) route.navigator?.removeRoute(route);
        });
      } else if (route.isCurrent) {
        _reviewRoute = route;
      }
    };
  }

  // A dialog can outlive a restore, a provider change or a vault lock.
  bool Function() _reviewSession() {
    final scope = _queueScope;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final snapshot = _snapshot;
    final config = widget.config;
    final restores = widget.localRestores;
    final store = widget.store;
    return () =>
        mounted &&
        scope == _queueScope &&
        !_busy &&
        ModalRoute.isCurrentOf(context) == true &&
        SecurityScope.maybeOf(context) == security &&
        security?.sealed != true &&
        security?.coverSession == session &&
        identical(widget.store, store) &&
        widget.localRestores == restores &&
        widget.config == config &&
        identical(_snapshot, snapshot);
  }

  Future<void> _reset(int revision) async {
    if (_queuePrivate || _busy) return;
    final scope = _queueScope;
    final s = context.l10n;
    final current = _reviewSession();
    if (!current() || _recoveryRevision != revision) return;
    final approved = await _confirm(
      context,
      s.cloudReset,
      s.cloudResetConsent,
      s.cloudReset,
      onRoute: _trackReview(),
    );
    _reviewRoute = null;
    if (approved &&
        current() &&
        scope == _queueScope &&
        !_queuePrivate &&
        _recoveryRevision == revision) {
      await _run(() => widget.store.reset(revision));
    }
  }

  Widget _recovery(int revision) => TextButton(
    onPressed: _busy || _queuePrivate ? null : () => _reset(revision),
    child: Text(context.l10n.cloudReset),
  );

  // The parent sets backupBusy while this command owns the exclusive slot.
  // Recheck identity and privacy independently of that busy flag.
  bool Function() _queueSessionFor(CloudSyncState state) {
    final scope = _queueScope;
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    final session = security?.coverSession;
    final config = widget.config;
    final store = widget.store;
    return () =>
        mounted &&
        scope == _queueScope &&
        !_queuePrivate &&
        identical(state, _snapshot) &&
        identical(store, widget.store) &&
        identical(config, widget.config) &&
        identical(security, SecurityScope.maybeOf(context)) &&
        security?.coverSession == session &&
        security?.sealed != true &&
        security?.session.adultLocked != true &&
        identical(reading, ReadingScope.maybeOf(context)) &&
        reading?.incognito != true &&
        ModalRoute.isCurrentOf(context) == true;
  }

  Future<void> _runQueue(
    CloudSyncState state,
    Future<CloudSyncState> Function() command, {
    bool changesLibrary = false,
    bool refresh = false,
  }) async {
    final current = _queueSessionFor(state);
    if (_busy || !current() || (_queueStale && !refresh)) return;
    await _run(() async {
      if (!current()) return null;
      try {
        final next = await command();
        if (!current()) {
          if (mounted) {
            _invalidateChoices();
            _queueStale = true;
          }
          return null;
        }
        _queueStale = false;
        if (changesLibrary) widget.onChanged?.call();
        return next;
      } catch (_) {
        if (current()) rethrow;
        if (mounted) {
          _invalidateChoices();
          _queueStale = true;
        }
        return null;
      }
    });
  }

  Future<void> _sync(CloudSyncState current, {required bool library}) async {
    final valid = _queueSessionFor(current);
    if (_busy || !valid() || _queueStale) return;
    final config = widget.config;
    final endpoint = library ? config.libraryUrl : config.readingUrl;
    final uri = Uri.tryParse(endpoint ?? '');
    final host = uri == null || uri.userInfo.isNotEmpty ? '' : uri.authority;
    final s = context.l10n;
    if (config.requiresReview) {
      notify(context, s.syncConfigReview);
      return;
    }
    if (host.isEmpty) {
      notify(context, s.cloudConfigError);
      return;
    }
    var manifest = false;
    final action = library ? s.cloudSyncLibrary : s.syncNow;
    final consent = await _confirm(
      context,
      action,
      library
          ? s.cloudLibraryConsent(host)
          : [
              s.cloudQueueConsent(host),
              s.cloudQueueTotals(
                current.queue.length,
                current.conflicts.length,
              ),
              s.libraryCareQueueScope,
              s.cloudPolicy,
              _strategy(s, current.strategy),
            ].join('\n\n'),
      action,
      option: library ? s.cloudManifest : null,
      onOption: (value) => manifest = value,
      onRoute: _trackReview(),
    );
    _reviewRoute = null;
    if (!consent || !valid()) return;
    await _runQueue(
      current,
      () => library
          ? widget.store.syncLibrary(
              current.revision,
              config,
              includeManifest: manifest,
            )
          : widget.store.syncQueue(current.revision, config),
      changesLibrary: !library,
    );
  }

  Future<void> _enqueue(CloudSyncState state) async {
    final valid = _queueSessionFor(state);
    if (_busy || !valid() || _queueStale) return;
    if (state.queue.isNotEmpty || _recoveryRevision != null) {
      final s = context.l10n;
      final approved = await _confirm(
        context,
        s.cloudEnqueue,
        [
          s.cloudQueueTotals(state.queue.length, state.conflicts.length),
          s.libraryCareReplaceQueue,
        ].join('\n\n'),
        s.cloudEnqueue,
        onRoute: _trackReview(),
      );
      _reviewRoute = null;
      if (!approved || !valid()) return;
    }
    await _runQueue(state, () => widget.store.enqueueSnapshot(state.revision));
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
        CloudOperation.keptLocal ||
        CloudOperation.keptRemote => s.libraryCareConflictResolved,
      };

  String _stamp(int timestamp) {
    final date = DateTime.fromMillisecondsSinceEpoch(timestamp);
    final labels = MaterialLocalizations.of(context);
    return context.l10n.cloudStamp(
      labels.formatShortDate(date),
      labels.formatTimeOfDay(
        TimeOfDay.fromDateTime(date),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      ),
    );
  }

  String _position(AppStrings s, CloudPosition row) {
    return [
      if (row.chapter != null && row.progress != null)
        s.cloudPosition(row.chapter! + 1, (row.progress! * 100).round())
      else
        s.libraryCareNoPosition,
      if (row.updatedAtMs > 0 && row.updatedAtMs <= 8640000000000000)
        _stamp(row.updatedAtMs),
    ].join('\n');
  }

  String _remotePosition(AppStrings s, CloudConflict conflict) {
    final local = conflict.local;
    final remote = conflict.remote;
    final label = s.cloudRemotePosition(_position(s, remote));
    final here = local.chapter;
    final there = remote.chapter;
    final from = local.progress;
    final to = remote.progress;
    if (conflict.kind != CloudEntity.book ||
        here == null ||
        there == null ||
        from == null ||
        to == null) {
      return label;
    }

    // Compare the saved coordinates before rounding. A newer timestamp
    // doesn't necessarily mean a later position in the book.
    if (here == there && from == to) return label;
    final earlier = there < here || (there == here && to < from);
    return [
      label,
      earlier ? s.libraryCareServerBehind : s.libraryCareServerAhead,
      if (here == there && (from * 100).round() == (to * 100).round())
        s.libraryCarePeerRounded,
    ].join('\n');
  }

  String _pendingTitle(AppStrings s, CloudMutation item) =>
      item.kind == CloudEntity.librarySnapshot
      ? (item.bookCount == null
            ? s.cloudSnapshot
            : s.cloudSnapshotCount(item.bookCount!))
      : (item.title.isEmpty ? s.cloudLegacyBook : item.title);

  Widget _pending(CloudMutation item) {
    final s = context.l10n;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(_pendingTitle(s, item)),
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

  String _choiceLabel(AppStrings s, CloudConflict row, CloudChoice choice) =>
      choice == CloudChoice.local
      ? s.cloudLocal
      : row.remote.chapter == null
      ? s.libraryCareDismissConflict
      : s.cloudRemoteChoice;

  bool get _readingConfigured =>
      !widget.config.requiresReview &&
      (widget.config.readingUrl?.isNotEmpty ?? false);

  bool _canChoose(CloudConflict row, CloudChoice choice) =>
      choice == CloudChoice.local ||
      row.remote.chapter == null ||
      _readingConfigured;

  String _effect(AppStrings s, CloudConflict row, CloudChoice choice) {
    if (row.remote.chapter == null) {
      return choice == CloudChoice.local
          ? s.libraryCareLegacyQueue
          : s.libraryCareLegacyDismiss;
    }
    return choice == CloudChoice.local
        ? s.libraryCareApplyLocal
        : s.libraryCareApplyRemote;
  }

  Future<void> _resolve(
    CloudSyncState state,
    CloudConflict conflict,
    CloudChoice choice,
  ) async {
    final s = context.l10n;
    final valid = _queueSessionFor(state);
    if (_busy ||
        !valid() ||
        _queueStale ||
        !_canChoose(conflict, choice) ||
        _choices[conflict] != choice) {
      return;
    }
    final index = state.conflicts.indexOf(conflict);
    if (index < 0) return;
    final otherChoices = _choices.length <= 1
        ? 0
        : state.conflicts.where(_choices.containsKey).length - 1;
    final action = _choiceLabel(s, conflict, choice);
    final approved = await _confirm(
      context,
      s.libraryCareReviewDecision,
      [
        s.cloudLocalPosition(_position(s, conflict.local)),
        _remotePosition(s, conflict),
        _effect(s, conflict, choice),
        if (otherChoices > 0) s.libraryCareOtherConflictChoices(otherChoices),
      ].join('\n\n'),
      action,
      subject: _conflictTitle(s, conflict),
      onRoute: _trackReview(),
    );
    _reviewRoute = null;
    if (!approved ||
        !valid() ||
        _choices[conflict] != choice ||
        index >= state.conflicts.length ||
        state.conflicts[index] != conflict) {
      return;
    }
    await _runQueue(
      state,
      () => widget.store.resolve(state.revision, conflict.id, choice),
      changesLibrary:
          choice == CloudChoice.remote && conflict.remote.chapter != null,
    );
  }

  String _conflictTitle(AppStrings s, CloudConflict conflict) =>
      conflict.kind == CloudEntity.librarySnapshot
      ? s.cloudSnapshot
      : conflict.title.isEmpty
      ? s.cloudLegacyBook
      : conflict.title;

  Widget _conflict(CloudSyncState state, CloudConflict conflict) {
    final s = context.l10n;
    final selected = _choices[conflict];
    final current = _queueSessionFor(state);
    bool editable() =>
        current() && !_busy && !_queueStale && _choices[conflict] == selected;
    return Column(
      key: ValueKey(conflict.id),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: Space.xl),
        Semantics(
          header: true,
          child: Text(
            _conflictTitle(s, conflict),
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        RadioGroup<CloudChoice>(
          groupValue: selected,
          onChanged: (choice) {
            if (choice == null ||
                !editable() ||
                !_canChoose(conflict, choice)) {
              return;
            }
            setState(() => _choices[conflict] = choice);
          },
          child: Column(
            children: [
              for (final choice in CloudChoice.values)
                RadioListTile<CloudChoice>(
                  contentPadding: EdgeInsets.zero,
                  value: choice,
                  enabled: !_busy && _canChoose(conflict, choice),
                  title: Text(_choiceLabel(s, conflict, choice)),
                  subtitle: Text(
                    choice == CloudChoice.local
                        ? s.cloudLocalPosition(_position(s, conflict.local))
                        : _remotePosition(s, conflict),
                  ),
                ),
            ],
          ),
        ),
        if (selected != null) ...[
          Semantics(
            liveRegion: true,
            child: Text(_effect(s, conflict, selected)),
          ),
          const SizedBox(height: Space.sm),
          _Actions([
            FilledButton(
              onPressed: _busy
                  ? null
                  : () {
                      if (editable()) {
                        unawaited(_resolve(state, conflict, selected));
                      }
                    },
              child: Text(s.libraryCareReviewDecision),
            ),
            TextButton(
              onPressed: _busy
                  ? null
                  : () {
                      if (editable()) setState(() => _choices.remove(conflict));
                    },
              child: Text(s.cancel),
            ),
          ]),
        ],
      ],
    );
  }

  Widget _queue(CloudSyncState state) {
    final s = context.l10n;
    final config = widget.config;
    final ready = !config.requiresReview;
    final reading = _readingConfigured;
    final library = ready && (config.libraryUrl?.isNotEmpty ?? false);
    if (_queuePrivate) {
      return _Section(s.cloudQueueTitle, [Text(s.libraryCareQueuePrivate)]);
    }
    if (_queueStale) {
      return _Section(s.cloudQueueTitle, [
        Text(s.cloudStale),
        OutlinedButton(
          onPressed: _busy
              ? null
              : () => _runQueue(state, widget.store.load, refresh: true),
          child: Text(s.refresh),
        ),
      ]);
    }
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
                  : (selected) {
                      if (selected && state.strategy != strategy) {
                        _runQueue(
                          state,
                          () => widget.store.setStrategy(
                            state.revision,
                            strategy,
                          ),
                        );
                      }
                    },
            ),
        ]),
        const SizedBox(height: Space.md),
        Semantics(
          liveRegion: true,
          child: Text(
            s.cloudQueueTotals(state.queue.length, state.conflicts.length),
          ),
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            onPressed: _busy
                ? null
                : () => _runQueue(state, widget.store.load, refresh: true),
            icon: const Icon(Icons.refresh_rounded),
            label: Text(s.refresh),
          ),
        ),
        if (_recoveryRevision case final revision?) ...[
          Text(s.cloudRequeue),
          _recovery(revision),
        ],
        if (state.report case final report?) Text(_report(s, report)),
        if (state.lastSyncedAtMs > 0)
          Text(s.cloudLastSync(_stamp(state.lastSyncedAtMs))),
        const SizedBox(height: Space.sm),
        Text(s.cloudEnqueueHint, style: Theme.of(context).textTheme.bodySmall),
        if (!reading || (widget.hasLibrary && !library))
          Text(config.requiresReview ? s.syncConfigReview : s.cloudConfigError),
        _Actions([
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _enqueue(state),
            icon: const Icon(Icons.add_rounded),
            label: Text(s.cloudEnqueue),
          ),
          FilledButton.icon(
            key: const ValueKey('cloud-sync-queue'),
            onPressed: _busy || !reading || state.queue.isEmpty
                ? null
                : () => _sync(state, library: false),
            icon: const Icon(Icons.sync_rounded),
            label: Text(s.syncNow),
          ),
          if (widget.hasLibrary)
            OutlinedButton.icon(
              onPressed: _busy || !library
                  ? null
                  : () => _sync(state, library: true),
              icon: const Icon(Icons.cloud_upload_outlined),
              label: Text(s.cloudSyncLibrary),
            ),
        ]),
        if (state.queue.isNotEmpty || state.conflicts.isNotEmpty)
          _QueueReview(
            key: ValueKey(_queueScope),
            state: state,
            pendingTitle: _pendingTitle,
            conflictTitle: _conflictTitle,
            pending: _pending,
            conflict: (item) => _conflict(state, item),
          ),
      ],
      icon: Icons.sync_problem_outlined,
      count: state.queue.length,
    );
  }

  Future<void> _editDevice(CloudSyncState state, [CloudDevice? device]) async {
    if (_busy || !identical(state, _snapshot)) return;
    final s = context.l10n;
    final valid = _reviewSession();
    if (!valid()) return;
    final values = await showInputPrompt(
      context,
      onRoute: _trackReview(),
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
    _reviewRoute = null;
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
                          if (!valid() || !identical(state, _snapshot)) return;
                          final approved = await _confirm(
                            context,
                            s.revoke,
                            s.cloudRevoke(name),
                            s.revoke,
                            onRoute: _trackReview(),
                          );
                          _reviewRoute = null;
                          if (approved && valid()) {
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
          reviewScope: _queueScope,
          store: widget.store,
          busy: _busy,
          submit: _run,
          hasLibrary: widget.hasLibrary,
          onChanged: widget.onChanged,
        ),
        KeyedSubtree(key: widget.queueAnchor, child: _queue(state)),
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

/// Filters are local to the review. The sync action above always reviews
/// the full queue and never receives filtered rows.
class _QueueReview extends StatefulWidget {
  const _QueueReview({
    super.key,
    required this.state,
    required this.pendingTitle,
    required this.conflictTitle,
    required this.pending,
    required this.conflict,
  });

  final CloudSyncState state;
  final String Function(AppStrings, CloudMutation) pendingTitle;
  final String Function(AppStrings, CloudConflict) conflictTitle;
  final Widget Function(CloudMutation) pending;
  final Widget Function(CloudConflict) conflict;

  @override
  State<_QueueReview> createState() => _QueueReviewState();
}

class _QueueReviewState extends State<_QueueReview> {
  final _query = TextEditingController();
  bool _failedOnly = false;
  CloudEntity? _kind;

  bool get _mixed {
    final kinds = {
      for (final item in widget.state.conflicts) item.kind,
      for (final item in widget.state.queue) item.kind,
    };
    return kinds.length > 1;
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_QueueReview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_failedOnly && !widget.state.queue.any((row) => row.failure != null)) {
      _failedOnly = false;
    }
    if (_kind != null && !_mixed) _kind = null;
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final state = widget.state;
    final needle = _query.text.trim().toLowerCase();
    final filtered = needle.isNotEmpty || _kind != null;
    final queued = !filtered && !_failedOnly
        ? state.queue
        : state.queue
              .where(
                (row) =>
                    (!_failedOnly || row.failure != null) &&
                    (_kind == null || row.kind == _kind) &&
                    (needle.isEmpty ||
                        widget
                            .pendingTitle(s, row)
                            .toLowerCase()
                            .contains(needle)),
              )
              .toList(growable: false);
    final conflicts = !filtered
        ? state.conflicts
        : state.conflicts
              .where(
                (row) =>
                    (_kind == null || row.kind == _kind) &&
                    (needle.isEmpty ||
                        widget
                            .conflictTitle(s, row)
                            .toLowerCase()
                            .contains(needle)),
              )
              .toList(growable: false);
    Widget heading(String label, int shown, int total) => Padding(
      padding: const EdgeInsets.only(top: Space.md),
      child: Wrap(
        spacing: Space.sm,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Semantics(
            header: true,
            child: Text(label, style: Theme.of(context).textTheme.titleMedium),
          ),
          Semantics(
            liveRegion: true,
            child: Text(
              shown == total
                  ? s.formatNumber(total)
                  : s.libraryCareReviewCount(
                      s.formatNumber(shown),
                      s.formatNumber(total),
                    ),
            ),
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (state.queue.length + state.conflicts.length > 1 ||
            _query.text.isNotEmpty) ...[
          const SizedBox(height: Space.md),
          TextField(
            controller: _query,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            textInputAction: TextInputAction.search,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: s.search,
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _query.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: s.clearSearch,
                      icon: const Icon(Icons.clear_rounded),
                      onPressed: () => setState(_query.clear),
                    ),
            ),
          ),
        ],
        if (_mixed)
          Wrap(
            spacing: Space.sm,
            children: [
              for (final kind in CloudEntity.values)
                FilterChip(
                  label: Text(
                    kind == CloudEntity.librarySnapshot
                        ? s.cloudSnapshot
                        : s.personalProgress,
                  ),
                  selected: _kind == kind,
                  onSelected: (value) =>
                      setState(() => _kind = value ? kind : null),
                ),
            ],
          ),
        if (state.conflicts.isNotEmpty) ...[
          heading(
            s.libraryCareConflicts,
            conflicts.length,
            state.conflicts.length,
          ),
          _ReviewWindow(
            key: const ValueKey('cloud-conflicts'),
            filter: (needle, _kind, false),
            conflicts: conflicts,
            count: conflicts.length,
            row: (index) => widget.conflict(conflicts[index]),
          ),
        ],
        if (state.queue.isNotEmpty) ...[
          heading(s.libraryCareQueuedEdits, queued.length, state.queue.length),
          if (state.queue.any((row) => row.failure != null))
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilterChip(
                label: Text(s.libraryCareQueueFailed),
                selected: _failedOnly,
                onSelected: (value) => setState(() => _failedOnly = value),
              ),
            ),
          _ReviewWindow(
            key: const ValueKey('cloud-pending'),
            filter: (needle, _kind, _failedOnly),
            count: queued.length,
            row: (index) => widget.pending(queued[index]),
          ),
        ],
      ],
    );
  }
}

/// Keep full conflict decisions in the parent scroll view. A filter has its
/// own cursor so clearing it returns to the original review location.
class _ReviewWindow extends StatefulWidget {
  const _ReviewWindow({
    super.key,
    required this.filter,
    required this.count,
    required this.row,
    this.conflicts,
  });

  final (String, CloudEntity?, bool) filter;
  final int count;
  final List<CloudConflict>? conflicts;
  final Widget Function(int) row;

  @override
  State<_ReviewWindow> createState() => _ReviewWindowState();
}

class _ReviewWindowState extends State<_ReviewWindow> {
  int _start = 0;
  int _returnTo = 0;
  String? _returnId;

  int get _size => widget.conflicts == null
      ? 10
      : widget.count <= 3
      ? 3
      : 1;

  @override
  void didUpdateWidget(_ReviewWindow oldWidget) {
    super.didUpdateWidget(oldWidget);
    final id = oldWidget.count == 0 ? null : oldWidget.conflicts?[_start].id;
    String? anchor = id;
    const unfiltered = ('', null, false);
    if (widget.filter != oldWidget.filter) {
      if (oldWidget.filter == unfiltered) {
        _returnTo = _start;
        _returnId = id;
      }
      final restoring = widget.filter == unfiltered;
      _start = restoring ? _returnTo : 0;
      anchor = restoring ? _returnId : null;
    }
    if (anchor != null && widget.conflicts != null) {
      final index = widget.conflicts!.indexWhere((row) => row.id == anchor);
      if (index >= 0) _start = index;
    }
    if (widget.count <= _size) {
      _start = 0;
    } else if (_start >= widget.count) {
      _start = (widget.count - 1) ~/ _size * _size;
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    if (widget.count == 0) return Text(s.noResultsFound);
    final end = (_start + _size).clamp(0, widget.count);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.count > _size)
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Space.sm,
            children: [
              TextButton(
                onPressed: _start == 0
                    ? null
                    : () => setState(() => _start -= _size),
                child: Text(s.optionsPrevious),
              ),
              Semantics(
                liveRegion: true,
                child: Text(
                  _start + 1 == end
                      ? s.libraryCareReviewPosition(
                          s.formatNumber(end),
                          s.formatNumber(widget.count),
                        )
                      : s.libraryCareReviewRange(
                          s.formatNumber(_start + 1),
                          s.formatNumber(end),
                          s.formatNumber(widget.count),
                        ),
                ),
              ),
              TextButton(
                onPressed: end == widget.count
                    ? null
                    : () => setState(() => _start = end),
                child: Text(s.next),
              ),
            ],
          ),
        KeyedSubtree(
          key: ValueKey((_start, widget.filter)),
          child: _Rows(
            count: end - _start,
            row: (index) => widget.row(_start + index),
          ),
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
