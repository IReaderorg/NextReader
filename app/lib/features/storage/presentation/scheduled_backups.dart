part of 'sync_backup_page.dart';

class _ScheduledBackups extends StatefulWidget {
  const _ScheduledBackups(this.security, this.config);
  final SecurityController security;
  final SyncConfig? config;
  @override
  State<_ScheduledBackups> createState() => _ScheduledBackupsState();
}

class _ScheduledBackupsState extends State<_ScheduledBackups>
    with WidgetsBindingObserver {
  DeviceBackupStatus? _status;
  bool _ready = false;
  bool _busy = false;
  bool _failed = false;
  int _revision = 0;
  _ScheduleApproval? _draft;

  @override
  void didUpdateWidget(_ScheduledBackups oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.security != widget.security ||
        oldWidget.config?.revision != widget.config?.revision) {
      _draft = null;
      ++_revision;
      _refresh();
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    platformBackupSchedule.addListener(_refresh);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    platformBackupSchedule.removeListener(_refresh);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
    } else {
      ++_revision;
    }
  }

  Future<void> _refresh() async {
    final revision = ++_revision;
    try {
      final status = await platformBackupSchedule.status();
      if (!mounted || revision != _revision) return;
      setState(() {
        if (status != _status) _draft = null;
        _status = status;
        _ready = true;
        _failed = false;
      });
    } catch (_) {
      if (mounted && revision == _revision) setState(() => _failed = true);
    }
  }

  Future<void> _change(bool enabled) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (enabled) {
        final config = widget.config;
        final status = _status;
        if (config == null || status == null || _failed) return;
        final revision = _revision;
        final owner = widget.security;
        final session = owner.coverSession;
        final reading = ReadingScope.maybeOf(context);
        bool current() =>
            mounted &&
            revision == _revision &&
            config.revision == widget.config?.revision &&
            WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed &&
            ModalRoute.isCurrentOf(context) == true &&
            identical(owner, widget.security) &&
            identical(owner, SecurityScope.maybeOf(context)) &&
            owner.coverSession == session &&
            !owner.sealed &&
            !owner.profile.protected &&
            identical(ReadingScope.maybeOf(context), reading) &&
            reading?.incognito != true;
        if (!current()) return;
        final plan = await _approval(
          context,
          config,
          retentionSupported: status.retentionSupported,
          draft: _draft,
        );
        if (!mounted) return;
        if (plan == null) {
          _draft = null;
          return;
        }
        final DeviceBackupStatus? latest;
        try {
          latest = await platformBackupSchedule.status();
        } catch (_) {
          // This read can fail before the enrollment request. Retain only
          // this session's options. The next dialog starts without consent.
          if (current()) _draft = plan;
          rethrow;
        }
        if (!mounted) return;
        if (!current() || latest != status) {
          _draft = null;
          notify(context, context.l10n.libraryCareScheduleReview);
          return;
        }
        // A failed platform request can be retried with the same options.
        // Consent itself is never part of the restored form.
        _draft = plan;
        await owner.session.ifUnprotected(() async {
          // The device lock lookup awaits storage. A restore, route change
          // or private session during that wait retires this approval.
          if (!current()) {
            if (mounted && ModalRoute.isCurrentOf(context) == true) {
              notify(context, context.l10n.libraryCareScheduleReview);
            }
            return;
          }
          await platformBackupSchedule.approve(
            plan.schedule,
            retention: plan.retention,
          );
        });
        _draft = null;
      } else {
        _draft = null;
        await platformBackupSchedule.stop();
      }
    } catch (_) {
      if (mounted) notify(context, context.l10n.cloudScheduleError);
    } finally {
      if (mounted) {
        await _refresh();
        if (mounted) setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    if (_failed) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Retry(s.cloudScheduleError, _refresh),
          TextButton(
            onPressed: _busy ? null : () => _change(false),
            child: Text(s.cloudScheduleStop),
          ),
        ],
      );
    }
    if (!_ready) {
      return LinearProgressIndicator(semanticsLabel: s.cloudSchedule);
    }
    final status = _status;
    if (status == null) return Text(s.cloudManualBackup);
    final active = status.state == DeviceBackupState.active;
    final interrupted = status.state == DeviceBackupState.interrupted;
    final owner = widget.security;
    final private = ReadingScope.maybeOf(context)?.incognito == true;
    final locked = owner.sealed || owner.profile.protected || private;
    final canEnable = !locked && widget.config != null && !interrupted;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile.adaptive(
          key: const ValueKey('backup-schedule'),
          contentPadding: EdgeInsets.zero,
          title: Text(s.cloudSchedule),
          value: active,
          onChanged: _busy || (!active && !canEnable) ? null : _change,
        ),
        // Keep the switch locked during review without animating behind it.
        if (_busy && ModalRoute.isCurrentOf(context) == true)
          LinearProgressIndicator(semanticsLabel: s.cloudSchedule),
        if (_draft != null && !_busy && canEnable)
          TextButton.icon(
            onPressed: () => _change(true),
            icon: const Icon(Icons.refresh_rounded),
            label: Text(s.retry),
          ),
        Text(
          private
              ? s.backupPrivate
              : locked
              ? s.cloudScheduleLocked
              : status.retention != null
              ? s.backupRollingHint
              : s.cloudScheduleHint,
        ),
        if (status.plan case final current?) ...[
          const SizedBox(height: Space.sm),
          Text(s.backupUnlockedOnly),
          Text(
            status.retention == null
                ? s.cloudScheduleProgress(
                    status.saved,
                    current.maximum,
                    current.hours,
                  )
                : s.libraryCareScheduleInterval(current.hours),
          ),
          Text(
            current.covers ? s.cloudScheduleCovers : s.cloudScheduleNoCovers,
          ),
          if (status.retention case final policy?) ...[
            const SizedBox(height: Space.md),
            Text(
              s.backupRetention,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(s.backupRollingCount),
              subtitle: Text(s.formatNumber(current.maximum)),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(s.backupRollingAgeLabel),
              subtitle: Text(
                policy.days == 0
                    ? s.backupNoLimit
                    : s.backupRollingDays(policy.days),
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(s.backupRollingSizeLabel),
              subtitle: Text(
                [
                  if (status.trackedBytes case final bytes?)
                    s.backupTracked(bytes),
                  policy.mib == 0
                      ? s.backupNoLimit
                      : s.backupRollingSize(policy.mib),
                ].join('\n'),
              ),
            ),
            Text(s.backupRollingScope),
          ],
        ],
        if (status.state == DeviceBackupState.full) Text(s.cloudScheduleFull),
        if (interrupted) Text(s.cloudScheduleInterrupted),
        if (active || interrupted || status.state == DeviceBackupState.full)
          _Actions([
            if (interrupted)
              TextButton(
                onPressed: _busy ? null : () => _change(false),
                child: Text(s.cloudScheduleStop),
              ),
            TextButton(
              key: const ValueKey('backup-schedule-refresh'),
              onPressed: _busy ? null : _refresh,
              child: Text(s.refresh),
            ),
          ]),
      ],
    );
  }
}

typedef _ScheduleApproval = ({
  DeviceBackupPlan schedule,
  DeviceBackupRetention? retention,
});

Future<_ScheduleApproval?> _approval(
  BuildContext context,
  SyncConfig config, {
  required bool retentionSupported,
  _ScheduleApproval? draft,
}) {
  var hours = draft?.schedule.hours ?? config.backupIntervalHours;
  var maximum = draft?.schedule.maximum ?? config.maxLocalBackups;
  var covers = draft?.schedule.covers ?? config.includeCovers;
  var rolling = retentionSupported && draft?.retention != null;
  var days = draft?.retention?.days ?? 0;
  var mib = draft?.retention?.mib ?? 0;
  var consent = false;
  return showDialog<_ScheduleApproval>(
    context: context,
    barrierDismissible: false,
    builder: (context) => StatefulBuilder(
      builder: (context, update) {
        final s = context.l10n;
        return AlertDialog(
          insetPadding: const EdgeInsets.all(Space.md),
          title: Text(s.cloudSchedule),
          scrollable: true,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(rolling ? s.backupRollingHint : s.cloudScheduleHint),
              const SizedBox(height: Space.sm),
              Text(s.cloudScheduleConsent),
              Text(s.backupUnlockedOnly),
              const SizedBox(height: Space.md),
              Text(s.cloudScheduleHours),
              _Actions([
                for (final interval in {
                  6,
                  12,
                  24,
                  48,
                  72,
                  168,
                  config.backupIntervalHours,
                })
                  ChoiceChip(
                    label: Text(s.formatNumber(interval)),
                    selected: hours == interval,
                    onSelected: (_) => update(() {
                      hours = interval;
                      consent = false;
                    }),
                  ),
              ]),
              const SizedBox(height: Space.sm),
              if (retentionSupported) ...[
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: Text(s.backupRetention),
                  value: rolling,
                  onChanged: (v) => update(() {
                    rolling = v;
                    consent = false;
                  }),
                ),
                Text(s.backupRollingOption),
                const SizedBox(height: Space.md),
              ],
              Text(rolling ? s.backupRollingCount : s.cloudScheduleMaximum),
              _Actions([
                for (final count in {
                  1,
                  3,
                  5,
                  10,
                  15,
                  20,
                  30,
                  config.maxLocalBackups,
                })
                  ChoiceChip(
                    label: Text(s.formatNumber(count)),
                    selected: maximum == count,
                    onSelected: (_) => update(() {
                      maximum = count;
                      consent = false;
                    }),
                  ),
              ]),
              if (rolling) ...[
                const SizedBox(height: Space.sm),
                Text(s.backupRollingAgeLabel),
                _Actions([
                  for (final age in const [0, 7, 30, 90, 180, 365])
                    ChoiceChip(
                      label: Text(
                        age == 0 ? s.backupNoLimit : s.formatNumber(age),
                      ),
                      selected: days == age,
                      onSelected: (_) => update(() {
                        days = age;
                        consent = false;
                      }),
                    ),
                ]),
                const SizedBox(height: Space.sm),
                Text(s.backupRollingSizeLabel),
                _Actions([
                  for (final budget in const [0, 128, 256, 512, 1024, 2048])
                    ChoiceChip(
                      label: Text(
                        budget == 0 ? s.backupNoLimit : s.formatNumber(budget),
                      ),
                      selected: mib == budget,
                      onSelected: (_) => update(() {
                        mib = budget;
                        consent = false;
                      }),
                    ),
                ]),
              ],
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(s.cloudCovers),
                value: covers,
                onChanged: (value) => update(() {
                  covers = value ?? false;
                  consent = false;
                }),
              ),
              if (rolling) ...[
                const Divider(),
                Text(s.backupRollingScope),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(s.backupRollingConsent),
                  value: consent,
                  onChanged: (v) => update(() => consent = v == true),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                if (ModalRoute.isCurrentOf(context) == true) {
                  Navigator.pop(context);
                }
              },
              child: Text(s.cancel),
            ),
            FilledButton(
              key: const ValueKey('backup-schedule-approve'),
              onPressed: rolling && !consent
                  ? null
                  : () {
                      if (ModalRoute.isCurrentOf(context) != true ||
                          (rolling && !consent)) {
                        return;
                      }
                      final _ScheduleApproval plan = (
                        schedule: (
                          hours: hours,
                          maximum: maximum,
                          covers: covers,
                        ),
                        retention: rolling ? (days: days, mib: mib) : null,
                      );
                      Navigator.pop(context, plan);
                    },
              child: Text(s.cloudScheduleStart),
            ),
          ],
        );
      },
    ),
  );
}
