import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../platform/library_schedule.dart';
import '../../security/security_controller.dart';

class LibraryScheduleControls extends StatefulWidget {
  const LibraryScheduleControls({super.key});

  static bool get supported => LibrarySchedule.supported;

  @override
  State<LibraryScheduleControls> createState() =>
      _LibraryScheduleControlsState();
}

String _interval(AppStrings labels, int hours) => switch (hours) {
  24 => labels.daily,
  48 => labels.scheduleTwoDays,
  168 => labels.weekly,
  _ => labels.optionsInterval(hours),
};

class _LibraryScheduleControlsState extends State<LibraryScheduleControls>
    with WidgetsBindingObserver, AutomaticKeepAliveClientMixin {
  LibrarySchedule? _saved;
  bool _busy = false;
  bool _failed = false;
  int _revision = 0;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_busy) _load();
  }

  Future<void> _load() async {
    final revision = ++_revision;
    try {
      final current = await LibrarySchedule.load();
      if (!mounted || revision != _revision) return;
      setState(() {
        _saved = current;
        _failed = false;
      });
    } catch (_) {
      if (mounted && revision == _revision) setState(() => _failed = true);
    }
  }

  bool _allowed(SecurityController owner) =>
      mounted &&
      ModalRoute.isCurrentOf(context) == true &&
      SecurityScope.maybeOf(context) == owner &&
      !owner.sealed &&
      !owner.profile.protected &&
      ReadingScope.maybeOf(context)?.incognito != true;

  Future<void> _change(bool enable) async {
    if (_busy) return;
    _revision++;
    setState(() => _busy = true);
    try {
      if (!enable) {
        await LibrarySchedule.disable();
        return;
      }
      final owner = SecurityScope.maybeOf(context);
      if (owner == null || !_allowed(owner)) return;
      final policy = await sheet<LibrarySchedule>(
        context,
        _ScheduleEditor(initial: _saved ?? const LibrarySchedule()),
      );
      if (!mounted || policy == null || !_allowed(owner)) return;
      final draft = await policy.prepare();
      if (!mounted || !_allowed(owner)) return;
      final s = context.l10n;
      final approved = await confirmReaderAction(
        context,
        s.scheduleLibrary,
        [
          s.scheduleConsent(draft.sourceCount),
          if (!policy.wifiOnly) s.scheduleMobile,
          if (policy.queueNew) s.scheduleQueueHint,
          if (policy.notifications) s.scheduleAlerts,
        ].join('\n\n'),
        action: s.approve,
      );
      if (!mounted || !approved || !_allowed(owner)) return;
      await owner.session.ifUnprotected(() async {
        if (!_allowed(owner)) return;
        await draft.save(
          approved: true,
          channelLabel: s.downloads,
          doneLabel: s.scheduleDone,
        );
      });
    } catch (error) {
      if (!mounted) return;
      final s = context.l10n;
      notify(context, switch (error) {
        PlatformException(code: 'permission') => s.optionsBlockedAlerts,
        PlatformException(code: 'unavailable') => s.scheduleUnavailable,
        PlatformException(code: 'changed') => s.scheduleChanged,
        _ => s.scheduleFailure,
      });
    } finally {
      if (mounted) await _load();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final s = context.l10n;
    final owner = SecurityScope.maybeOf(context);
    final blocked =
        owner == null ||
        owner.sealed ||
        owner.profile.protected ||
        ReadingScope.maybeOf(context)?.incognito == true;
    final current = _saved;
    final active = current?.enabled == true;
    return SettingsGroup(
      children: [
        if (_failed) ...[
          ActionTile(
            icon: Icons.refresh_rounded,
            title: s.retry,
            subtitle: s.scheduleFailure,
            onTap: _busy ? null : _load,
          ),
          TextButton(
            onPressed: _busy ? null : () => _change(false),
            child: Text(s.disable),
          ),
        ] else if (current == null)
          Text(s.loading)
        else ...[
          SwitchListTile.adaptive(
            title: Text(s.scheduleLibrary),
            subtitle: Text(blocked ? s.schedulePrivacy : s.scheduleHint),
            value: active,
            onChanged: _busy || blocked && !active ? null : _change,
          ),
          if (active)
            ActionTile(
              icon: Icons.schedule_rounded,
              title: _interval(s, current.intervalHours),
              subtitle: [
                [s.all, s.completed, s.ongoing][current.completed.clamp(0, 2)],
                if (current.wifiOnly) s.trackingExtraWifi,
                if (current.charging) s.optionsCharging,
                if (current.skipEmpty) s.scheduleSkip,
                if (current.queueNew) s.scheduleQueue,
                if (current.notifications) s.scheduleAlerts,
              ].join('\n'),
              onTap: _busy || blocked ? null : () => _change(true),
            ),
        ],
      ],
    );
  }
}

class _ScheduleEditor extends StatefulWidget {
  const _ScheduleEditor({required this.initial});
  final LibrarySchedule initial;

  @override
  State<_ScheduleEditor> createState() => _ScheduleEditorState();
}

class _ScheduleEditorState extends State<_ScheduleEditor> {
  late int interval = widget.initial.intervalHours;
  late int completed = widget.initial.completed;
  late bool wifi = widget.initial.wifiOnly;
  late bool charging = widget.initial.charging;
  late bool skipEmpty = widget.initial.skipEmpty;
  late bool queue = widget.initial.enabled && widget.initial.queueNew;
  late bool alerts = widget.initial.enabled && widget.initial.notifications;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final heading = Theme.of(context).textTheme.titleMedium;
    Widget toggle(
      String label,
      bool value,
      ValueChanged<bool> change, {
      String? hint,
    }) => SwitchListTile.adaptive(
      contentPadding: EdgeInsets.zero,
      title: Text(label),
      subtitle: hint == null ? null : Text(hint),
      value: value,
      onChanged: (next) => setState(() => change(next)),
    );
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.all(Space.lg),
      children: [
        Text(s.scheduleInterval, style: heading),
        Wrap(
          spacing: Space.sm,
          children: [
            for (final hours in const [1, 2, 3, 6, 12, 24, 48, 168])
              ChoiceChip(
                label: Text(_interval(s, hours)),
                selected: interval == hours,
                onSelected: (_) => setState(() => interval = hours),
              ),
          ],
        ),
        toggle(s.trackingExtraWifi, wifi, (v) => wifi = v),
        toggle(s.optionsCharging, charging, (v) => charging = v),
        Text(s.filters, style: heading),
        Wrap(
          spacing: Space.sm,
          children: [
            for (final entry in [s.all, s.completed, s.ongoing].indexed)
              ChoiceChip(
                label: Text(entry.$2),
                selected: completed == entry.$1,
                onSelected: (_) => setState(() => completed = entry.$1),
              ),
          ],
        ),
        toggle(s.scheduleSkip, skipEmpty, (v) => skipEmpty = v),
        toggle(
          s.scheduleQueue,
          queue,
          (v) => queue = v,
          hint: s.scheduleQueueHint,
        ),
        toggle(s.scheduleAlerts, alerts, (v) => alerts = v),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            LibrarySchedule(
              enabled: true,
              intervalHours: interval,
              completed: completed,
              wifiOnly: wifi,
              charging: charging,
              skipEmpty: skipEmpty,
              queueNew: queue,
              notifications: alerts,
            ),
          ),
          child: Text(s.continueAction),
        ),
      ],
    );
  }
}
