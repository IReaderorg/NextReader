part of 'info_pages.dart';

class _AppUpdateTile extends StatefulWidget {
  const _AppUpdateTile(this.updates);
  final AppUpdates updates;

  @override
  State<_AppUpdateTile> createState() => _AppUpdateTileState();
}

class _AppUpdateTileState extends State<_AppUpdateTile> {
  bool _busy = false;
  String? _latest;

  Future<void> _check() async {
    if (_busy) return;
    final s = context.l10n;
    final approved = await confirmReaderAction(
      context,
      s.checkForUpdates,
      s.appUpdateConsent,
      action: s.checkForUpdates,
    );
    if (!mounted || !approved || _busy) return;
    setState(() {
      _busy = true;
      _latest = null;
    });
    StableRelease? release;
    ReleaseIssue? issue;
    try {
      release = await widget.updates.check(AboutPage.appVersion, approved: approved);
    } on ReleaseIssue catch (failure) {
      issue = failure;
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _latest = release?.version;
        });
      }
    }
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    await _releaseDialog(context, release, issue);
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
          : s.appUpdateVersions(AboutPage.appVersion, _latest!),
      onTap: _busy ? null : _check,
    );
  }
}


enum _ReleaseDecision { open, skip, later }

Future<void> _releaseDialog(
  BuildContext context,
  StableRelease? release,
  ReleaseIssue? issue, {
  ReadingPreferences? preferences,
}) async {
    final open = await showDialog<_ReleaseDecision>(
      context: context,
      builder: (dialog) {
        final labels = dialog.l10n;
        final current = release;
        final message = switch (issue) {
          ReleaseIssue.consent => labels.appUpdateConsent,
          ReleaseIssue.version => labels.appUpdateUnknownBuild,
          ReleaseIssue.missing => labels.appUpdateMissing,
          ReleaseIssue.limited => labels.appUpdateLimited,
          ReleaseIssue.network => labels.appUpdateOffline,
          ReleaseIssue.response => labels.appUpdateInvalid,
          null => null,
        };
        return AlertDialog(
          scrollable: true,
          title: Text(
            current == null
                ? labels.checkForUpdates
                : current.updateAvailable
                ? labels.appUpdateAvailable(current.version)
                : labels.appUpdateCurrent,
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (message != null) Text(message),
              if (current != null) ...[
                Text(labels.appUpdateVersions(AboutPage.appVersion, current.version)),
                const SizedBox(height: Space.md),
                SelectableText(
                  current.notes.isEmpty ? labels.appUpdateNoNotes : current.notes,
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(labels.close),
            ),
            if (preferences != null && current != null) ...[
              TextButton(
                onPressed: () => Navigator.pop(dialog, _ReleaseDecision.skip),
                child: Text(labels.updaterSkip),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialog, _ReleaseDecision.later),
                child: Text(labels.updaterLater),
              ),
            ],
            FilledButton.tonal(
              onPressed: () => Navigator.pop(dialog, _ReleaseDecision.open),
              child: Text(labels.aboutReleases),
            ),
          ],
        );
      },
    );
    if (context.mounted && open == _ReleaseDecision.open) {
      await showProjectLink(context, ProjectLink.releases);
    }
    if (!context.mounted || preferences == null || release == null || open == null ||
        open == _ReleaseDecision.open) return;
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
