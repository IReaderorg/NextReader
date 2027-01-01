part of 'info_pages.dart';

class _AppUpdateTile extends StatefulWidget {
  const _AppUpdateTile(this.updates, this.installer);
  final AppUpdates updates;
  final AppInstaller installer;

  @override
  State<_AppUpdateTile> createState() => _AppUpdateTileState();
}

class _AppUpdateTileState extends State<_AppUpdateTile> {
  bool _busy = false;
  String? _latest;
  String _installed = AboutPage.appVersion;

  Future<void> _check() async {
    if (_busy) return;
    final prefs = ReadingScope.maybeOf(context);
    final askOnce = !_automaticChecksAllowed(prefs);
    bool current() =>
        mounted &&
        ModalRoute.of(context)?.isCurrent == true &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        SecurityScope.maybeOf(context)?.sealed != true &&
        identical(ReadingScope.maybeOf(context), prefs) &&
        (askOnce || _automaticChecksAllowed(prefs));
    if (!current()) return;
    setState(() {
      _busy = true;
      _latest = null;
    });
    StableRelease? release;
    ReleaseIssue? issue;
    try {
      if (askOnce) {
        final s = context.l10n;
        final approved = await confirmReaderAction(
          context,
          s.checkForUpdates,
          s.appUpdateConsent,
          action: s.continueAction,
        );
        if (!approved || !current()) return;
      }
      _installed = await widget.installer.installedVersion(
        AboutPage.appVersion,
      );
      unawaited(widget.installer.pruneStalePackages(_installed));
      if (!current()) return;
      final checked = await _approvedCheck(prefs, widget.updates, _installed);
      final hasUpdate =
          checked.updateAvailable &&
          isNewerAppVersion(installed: _installed, candidate: checked.version);
      release = hasUpdate == checked.updateAvailable
          ? checked
          : (
              version: checked.version,
              notes: checked.notes,
              updateAvailable: hasUpdate,
            );
      if (prefs != null && current()) {
        if (release.updateAvailable && prefs.acceptsRelease(release.version)) {
          recordDetectedAppUpdate(prefs, (
            release: release,
            installed: _installed,
            installer: widget.installer,
          ));
        } else {
          clearDetectedAppUpdate(prefs);
        }
      }
    } on ReleaseIssue catch (failure) {
      issue = failure;
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          if (current()) _latest = release?.version;
        });
      }
    }
    if (!mounted || !current()) return;
    await _releaseDialog(
      context,
      release,
      issue,
      installed: _installed,
      installer: widget.installer,
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return ActionTile(
      icon: Icons.update_rounded,
      title: s.checkForUpdates,
      subtitle: _busy
          ? s.loading
          : _latest == null
          ? s.appUpdateHint
          : s.appUpdateVersions(_installed, _latest!),
      onTap: _busy ? null : _check,
    );
  }
}

enum _ReleaseDecision { open, skip, later }

Future<void> _releaseDialog(
  BuildContext context,
  StableRelease? release,
  ReleaseIssue? issue, {
  required String installed,
  required AppInstaller installer,
  ReadingPreferences? preferences,
}) async {
  final open = await showDialog<_ReleaseDecision>(
    context: context,
    builder: (_) => _UpdateReview(
      release: release,
      issue: issue,
      installed: installed,
      installer: installer,
      preferences: preferences,
    ),
  );
  if (context.mounted && open == _ReleaseDecision.open) {
    await showProjectLink(context, ProjectLink.releases);
  }
  if (!context.mounted ||
      preferences == null ||
      release == null ||
      open == null ||
      open == _ReleaseDecision.open) {
    return;
  }
  clearDetectedAppUpdate(preferences);
  try {
    final saved = open == _ReleaseDecision.skip
        ? await preferences.skipRelease(release.version)
        : await preferences.reserveReleaseCheck(remindLater: true);
    if (saved) return;
  } catch (_) {
    // The preference remains active in this session.
  }
  if (context.mounted) notify(context, context.l10n.updaterSaveFailed);
}
