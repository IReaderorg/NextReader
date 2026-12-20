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
        final plan = await _approval(context, config);
        if (!mounted || plan == null) return;
        if (revision != _revision || owner != widget.security || owner.sealed) {
          notify(context, context.l10n.cloudScheduleError);
          return;
        }
        await owner.session.ifUnprotected(
          () => platformBackupSchedule.approve(plan),
        );
      } else {
        await platformBackupSchedule.revoke();
      }
    } catch (_) {
      if (mounted) notify(context, context.l10n.cloudScheduleError);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        await _refresh();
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
    final locked = owner.sealed || owner.profile.protected;
    final canEnable = !locked && widget.config != null && !interrupted;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile.adaptive(
          key: const ValueKey('backup-schedule'),
          contentPadding: EdgeInsets.zero,
          title: Text(s.cloudSchedule),
          subtitle: Text(locked ? s.cloudScheduleLocked : s.cloudScheduleHint),
          value: active,
          onChanged: _busy || (!active && !canEnable) ? null : _change,
        ),
        if (status.plan case final current?) ...[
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

Future<DeviceBackupPlan?> _approval(BuildContext context, SyncConfig config) {
  var hours = config.backupIntervalHours;
  var maximum = config.maxLocalBackups;
  var covers = config.includeCovers;
  return showDialog<DeviceBackupPlan>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) {
        final s = context.l10n;
        return AlertDialog(
          title: Text(s.cloudSchedule),
          scrollable: true,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(s.cloudScheduleHint),
              const SizedBox(height: Space.sm),
              Text(s.cloudScheduleConsent),
              const SizedBox(height: Space.md),
              Text(s.cloudScheduleHours),
              _Actions([
                for (final interval in {
                  24,
                  72,
                  168,
                  config.backupIntervalHours,
                })
                  ChoiceChip(
                    label: Text(s.formatNumber(interval)),
                    selected: hours == interval,
                    onSelected: (_) => update(() => hours = interval),
                  ),
              ]),
              const SizedBox(height: Space.sm),
              Text(s.cloudScheduleMaximum),
              _Actions([
                for (final count in {1, 3, 5, 10, config.maxLocalBackups})
                  ChoiceChip(
                    label: Text(s.formatNumber(count)),
                    selected: maximum == count,
                    onSelected: (_) => update(() => maximum = count),
                  ),
              ]),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(s.cloudCovers),
                value: covers,
                onChanged: (value) => update(() => covers = value ?? false),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s.cancel),
            ),
            FilledButton(
              key: const ValueKey('backup-schedule-approve'),
              onPressed: () => Navigator.pop(context, (
                hours: hours,
                maximum: maximum,
                covers: covers,
              )),
              child: Text(s.cloudScheduleStart),
            ),
          ],
        );
      },
    ),
  );
}
