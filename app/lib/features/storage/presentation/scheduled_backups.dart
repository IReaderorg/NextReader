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
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final revision = ++_revision;
    try {
      final status = await platformBackupSchedule.status();
      if (!mounted || revision != _revision) return;
      setState(() {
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
        if (config == null) return;
        final revision = _revision;
        final owner = widget.security;
        final plan = await _approval(
          context,
          config,
          retentionSupported: _status?.retentionSupported == true,
        );
        if (!mounted || plan == null) return;
        if (revision != _revision ||
            config.revision != widget.config?.revision ||
            ModalRoute.isCurrentOf(context) != true ||
            owner != widget.security ||
            owner.sealed ||
            ReadingScope.maybeOf(context)?.incognito == true) {
          notify(context, context.l10n.cloudScheduleError);
          return;
        }
        await owner.session.ifUnprotected(
          () => platformBackupSchedule.approve(
            plan.schedule,
            retention: plan.retention,
          ),
        );
      } else {
        await platformBackupSchedule.revoke();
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
    if (!_ready) return const SizedBox.shrink();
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
            s.cloudScheduleProgress(
              status.saved,
              current.maximum,
              current.hours,
            ),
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
        if (active || interrupted)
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
}) {
  var hours = config.backupIntervalHours;
  var maximum = config.maxLocalBackups;
  var covers = config.includeCovers;
  var rolling = false;
  var days = 0;
  var mib = 0;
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
              onPressed: () => Navigator.pop(context),
              child: Text(s.cancel),
            ),
            FilledButton(
              key: const ValueKey('backup-schedule-approve'),
              onPressed: rolling && !consent
                  ? null
                  : () {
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
