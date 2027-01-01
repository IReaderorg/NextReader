part of 'info_pages.dart';

bool _automaticChecksAllowed(ReadingPreferences? prefs) =>
    prefs != null &&
    prefs.appUpdater &&
    prefs.appUpdateNotices &&
    !prefs.incognito;

typedef PendingAppUpdate = ({
  StableRelease release,
  String installed,
  AppInstaller installer,
});

final _detectedUpdates = Expando<ValueNotifier<PendingAppUpdate?>>();

ValueNotifier<PendingAppUpdate?> _badgeNotifier(ReadingPreferences prefs) =>
    _detectedUpdates[prefs] ??= ValueNotifier<PendingAppUpdate?>(null);

/// Reactive badge state for an already-detected, non-skipped, non-snoozed
/// update tied to this [ReadingPreferences] owner.
ValueListenable<PendingAppUpdate?> appUpdateBadgeFor(
  ReadingPreferences prefs,
) => _badgeNotifier(prefs);

void recordDetectedAppUpdate(
  ReadingPreferences prefs,
  PendingAppUpdate? pending,
) {
  final notifier = _badgeNotifier(prefs);
  if (notifier.value != pending) notifier.value = pending;
}

void clearDetectedAppUpdate(ReadingPreferences prefs) {
  recordDetectedAppUpdate(prefs, null);
}

Future<void> openDetectedAppUpdate(
  BuildContext context,
  ReadingPreferences prefs,
) async {
  final pending = _badgeNotifier(prefs).value;
  if (pending == null ||
      !_automaticChecksAllowed(prefs) ||
      !prefs.acceptsRelease(pending.release.version)) {
    return;
  }
  await _releaseDialog(
    context,
    pending.release,
    null,
    installed: pending.installed,
    installer: pending.installer,
    preferences: prefs,
  );
}

// About is a separate route. Join only an in-flight request for the same
// settings owner, service and build. A later explicit retry must be fresh.
final _releaseChecks =
    Expando<
      ({AppUpdates service, String installed, Future<StableRelease> result})
    >();

Future<StableRelease> _approvedCheck(
  ReadingPreferences? prefs,
  AppUpdates service,
  String installed,
) async {
  if (prefs == null) return service.check(installed, approved: true);
  final pending = _releaseChecks[prefs];
  if (pending != null &&
      identical(pending.service, service) &&
      pending.installed == installed) {
    return pending.result;
  }
  final result = service.check(installed, approved: true);
  _releaseChecks[prefs] = (
    service: service,
    installed: installed,
    result: result,
  );
  try {
    return await result;
  } finally {
    if (identical(_releaseChecks[prefs]?.result, result)) {
      _releaseChecks[prefs] = null;
    }
  }
}

class AppUpdateSettings extends StatelessWidget {
  const AppUpdateSettings({super.key});

  @override
  Widget build(BuildContext context) {
    final preferences = ReadingScope.maybeOf(context);
    if (preferences == null) return const SizedBox.shrink();
    final labels = context.l10n;
    Future<void> change(bool enabled, {required bool notices}) async {
      try {
        await preferences.saveAppUpdater(enabled, notices: notices);
      } catch (_) {
        if (context.mounted) notify(context, context.l10n.updaterSaveFailed);
      }
    }

    return Column(
      children: [
        SwitchListTile(
          secondary: const Icon(Icons.update_rounded),
          title: Text(labels.updaterTitle),
          subtitle: Text(labels.updaterConsent),
          value: preferences.appUpdater,
          onChanged: preferences.savingAppUpdater
              ? null
              : (value) => change(value, notices: false),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.update_rounded),
          title: Text(labels.updaterNotifications),
          subtitle: preferences.appUpdater && !preferences.appUpdateNotices
              ? Text(labels.updaterHint)
              : null,
          value: preferences.appUpdater && preferences.appUpdateNotices,
          onChanged: preferences.savingAppUpdater || !preferences.appUpdater
              ? null
              : (value) => change(value, notices: true),
        ),
      ],
    );
  }
}

class AppUpdateNotice extends StatefulWidget {
  const AppUpdateNotice({
    super.key,
    required this.child,
    this.updates = appUpdates,
    this.installer = appInstaller,
  });
  final Widget child;
  final AppUpdates updates;
  final AppInstaller installer;

  @override
  State<AppUpdateNotice> createState() => _AppUpdateNoticeState();
}

class _AppUpdateNoticeState extends State<AppUpdateNotice>
    with WidgetsBindingObserver {
  ReadingPreferences? _owner;
  bool _visible = false;
  bool _eligible = false;
  int _revision = 0;
  StableRelease? _notice;
  String _installed = AboutPage.appVersion;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _visible =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final prefs = ReadingScope.maybeOf(context);
    final secure = SecurityScope.maybeOf(context);
    final current = ModalRoute.isCurrentOf(context) == true;
    final eligible =
        current && _automaticChecksAllowed(prefs) && secure?.sealed != true;
    if (identical(_owner, prefs) && _eligible == eligible) return;
    _owner = prefs;
    _eligible = eligible;
    _schedule();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = state == AppLifecycleState.resumed;
    if (_visible == visible) return;
    _visible = visible;
    setState(_schedule);
  }

  void _schedule() {
    final revision = ++_revision;
    _timer?.cancel();
    _notice = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;

      final prefs = _owner;
      if (prefs != null && _allowed(revision)) {
        unawaited(_check(prefs, revision));
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _allowed(int revision) {
    if (!mounted || revision != _revision || !_visible || !_eligible) {
      return false;
    }
    return _automaticChecksAllowed(_owner) &&
        context
                .getInheritedWidgetOfExactType<SecurityScope>()
                ?.notifier
                ?.sealed !=
            true;
  }

  Future<void> _check(ReadingPreferences prefs, int revision) async {
    final StableRelease release;
    final String installed;
    try {
      if (!await prefs.reserveReleaseCheck() || !_allowed(revision)) return;
      installed = await widget.installer.installedVersion(AboutPage.appVersion);
      unawaited(widget.installer.pruneStalePackages(installed));
      if (!_allowed(revision)) return;
      release = await _approvedCheck(prefs, widget.updates, installed);
    } catch (_) {
      // Automatic checks stay quiet offline. About offers a manual retry.
      return;
    }
    if (!mounted || !_allowed(revision)) return;
    final hasUpdate =
        release.updateAvailable &&
        isNewerAppVersion(installed: installed, candidate: release.version);
    if (!hasUpdate || !prefs.acceptsRelease(release.version)) {
      clearDetectedAppUpdate(prefs);
      return;
    }
    recordDetectedAppUpdate(prefs, (
      release: release,
      installed: installed,
      installer: widget.installer,
    ));
    setState(() {
      _installed = installed;
      _notice = release;
    });
    if (!MediaQuery.accessibleNavigationOf(context)) {
      _timer = Timer(const Duration(seconds: 12), _dismiss);
    }
  }

  void _dismiss() {
    _timer?.cancel();
    setState(() => _notice = null);
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final release = _notice;
    final labels = context.l10n;
    final revision = _revision;
    final colors = Theme.of(context).colorScheme;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (release != null)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              minimum: const EdgeInsets.all(Space.sm),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: Space.rail),
                  child: Material(
                    color: colors.inverseSurface,
                    borderRadius: Space.control,
                    elevation: 3,
                    child: Semantics(
                      liveRegion: true,
                      child: ListTile(
                        title: Text(
                          labels.appUpdateAvailable(release.version),
                          style: TextStyle(color: colors.onInverseSurface),
                        ),
                        subtitle: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: TextButton(
                            style: TextButton.styleFrom(
                              foregroundColor: colors.inversePrimary,
                            ),
                            onPressed: () {
                              if (!_allowed(revision)) return;
                              _dismiss();
                              unawaited(
                                _releaseDialog(
                                  context,
                                  release,
                                  null,
                                  installed: _installed,
                                  installer: widget.installer,
                                  preferences: _owner,
                                ),
                              );
                            },
                            child: Text(
                              _canInstall(widget.installer.target)
                                  ? labels.updaterReview
                                  : labels.updaterNotes,
                            ),
                          ),
                        ),
                        trailing: IconButton(
                          tooltip: labels.close,
                          onPressed: _dismiss,
                          icon: Icon(
                            Icons.close,
                            color: colors.onInverseSurface,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
