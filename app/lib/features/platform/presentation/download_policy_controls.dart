part of 'platform_settings_page.dart';

typedef _ScheduleView = ({
  PlatformAutomationSettings choices,
  bool notifications,
});

class _DownloadControls extends StatefulWidget {
  _DownloadControls({required this.store, required this.onDownloads})
    : super(key: ObjectKey(store));

  final PlatformSettingsStore? store;
  final VoidCallback? onDownloads;

  @override
  State<_DownloadControls> createState() => _DownloadControlsState();
}

class _DownloadControlsState extends State<_DownloadControls> {
  AppLifecycleListener? _lifecycle;
  Future<_ScheduleView?>? _read;
  bool _saving = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    if (widget.store != null) {
      _read = _probe();
      _lifecycle = AppLifecycleListener(onResume: _refresh);
    }
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    super.dispose();
  }

  Future<_ScheduleView?> _probe() async {
    final store = widget.store;
    if (store == null ||
        !await platformNotificationBridge.supportsDownloadScheduling()) {
      return null;
    }
    return (
      choices: await store.load(),
      notifications: await platformNotificationBridge
          .downloadNotificationsAllowed(),
    );
  }

  void _refresh() {
    if (!mounted || _saving) return;
    setState(() {
      _failed = false;
      _read = _probe();
    });
  }

  Future<void> _apply(
    PlatformAutomationSettings previous,
    PlatformAutomationSettings next, {
    bool requestPermission = false,
  }) async {
    if (!mounted || _saving) return;
    final store = widget.store;
    if (store == null) return;
    final s = context.l10n;
    setState(() => _saving = true);
    try {
      await platformNotificationBridge.applyDownloadSettings(
        store,
        previous,
        next,
        labels: (
          channel: s.downloads,
          running: s.optionsDownloadRunning,
          done: s.optionsDownloadDone,
          pause: s.downloadPauseAll,
        ),
        requestPermission: requestPermission,
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _failed = true;
      });
      return;
    }
    if (!mounted) return;
    setState(() {
      _saving = false;
      _read = _probe();
    });
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_ScheduleView?>(
    future: _read,
    builder: (context, snapshot) {
      final failed = _failed || snapshot.hasError;
      final busy =
          _saving || snapshot.connectionState == ConnectionState.waiting;
      final view = failed ? null : snapshot.data;
      final choices = view?.choices;
      final active =
          choices != null &&
          choices.backgroundSchedulingApproved &&
          choices.backgroundDownloadScheduling;
      final enabled = !busy && active;
      final alerts = view?.notifications == true;
      final s = context.l10n;
      final queueHint = active
          ? s.optionsScheduledTransfers
          : s.optionsManualTransfers;
      Widget restriction(
        String title,
        bool value,
        PlatformAutomationSettings Function(bool) change, {
        bool notification = false,
      }) => SwitchListTile.adaptive(
        title: Text(title),
        value: value,
        onChanged: choices != null && enabled && (!notification || alerts)
            ? (value) => _apply(choices, change(value))
            : null,
      );

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionHeader(s.optionsBackground, icon: Icons.download_outlined),
          SettingsGroup(
            children: [
              if (busy) LinearProgressIndicator(semanticsLabel: s.loading),
              if (failed)
                ListTile(
                  leading: const Icon(Icons.error_outline),
                  title: Text(s.optionsVerifySchedule),
                  subtitle: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      onPressed: busy ? null : _refresh,
                      child: Text(s.retry),
                    ),
                  ),
                ),
              if (choices != null)
                SwitchListTile.adaptive(
                  title: Text(s.optionsSchedule),
                  subtitle: Text(s.optionsScheduleHint),
                  value: active,
                  onChanged: busy
                      ? null
                      : (value) => _apply(
                          choices,
                          choices.copyWith(
                            backgroundDownloadScheduling: value,
                            backgroundSchedulingApproved: value,
                          ),
                        ),
                ),
              if (active)
                ListTile(
                  leading: const Icon(Icons.signal_cellular_alt),
                  title: Text(s.optionsScheduledData),
                )
              else if (!failed && (!busy || choices != null))
                ListTile(
                  leading: const Icon(Icons.signal_cellular_alt),
                  title: Text(s.optionsDownloadConnection),
                  subtitle: Text(
                    kIsWeb
                        ? s.optionsWebTransferLimits
                        : s.optionsTransferLimits,
                  ),
                ),
              if (choices != null) ...[
                restriction(
                  s.optionsWifi,
                  choices.wifiOnlyDownloads,
                  (value) => choices.copyWith(wifiOnlyDownloads: value),
                ),
                restriction(
                  s.optionsCharging,
                  choices.chargingOnlyBackground,
                  (value) => choices.copyWith(chargingOnlyBackground: value),
                ),
                restriction(
                  s.optionsBattery,
                  choices.pauseOnLowBattery,
                  (value) => choices.copyWith(pauseOnLowBattery: value),
                ),
              ],
              if (widget.onDownloads case final open?)
                ActionTile(
                  icon: Icons.download_outlined,
                  title: s.downloads,
                  subtitle: queueHint,
                  onTap: open,
                )
              else
                ListTile(
                  leading: const Icon(Icons.download_outlined),
                  title: Text(s.downloads),
                  subtitle: Text(queueHint),
                ),
            ],
          ),
          const SizedBox(height: Space.lg),
          SectionHeader(
            s.optionsNotificationSettings,
            icon: Icons.notifications_active_outlined,
          ),
          SettingsGroup(
            children: [
              if (choices != null) ...[
                ListTile(
                  leading: const Icon(Icons.notifications_outlined),
                  title: Text(s.optionsScheduledAlerts),
                  subtitle: active && !alerts
                      ? Text(s.optionsBlockedAlerts)
                      : null,
                ),
                if (active && !alerts)
                  TextButton(
                    onPressed: busy
                        ? null
                        : () =>
                              _apply(choices, choices, requestPermission: true),
                    child: Text(s.optionsRequestAlerts),
                  ),
                restriction(
                  s.optionsProgress,
                  choices.downloadProgressNotifications,
                  (value) =>
                      choices.copyWith(downloadProgressNotifications: value),
                  notification: true,
                ),
                restriction(
                  s.optionsComplete,
                  choices.downloadCompleteNotifications,
                  (value) =>
                      choices.copyWith(downloadCompleteNotifications: value),
                  notification: true,
                ),
              ] else if (!busy && !failed)
                ListTile(
                  leading: const Icon(Icons.notifications_off_outlined),
                  title: Text(s.optionsAlertLimits),
                ),
              if (widget.store != null)
                ActionTile(
                  icon: Icons.settings_applications_outlined,
                  title: s.optionsAndroid,
                  subtitle: s.optionsAndroidHint,
                  onTap: () async {
                    final ok = await platformNotificationBridge
                        .openOsNotificationSettings();
                    if (!ok && context.mounted) {
                      notify(context, context.l10n.optionsAndroidFallback);
                    }
                  },
                ),
            ],
          ),
        ],
      );
    },
  );
}
