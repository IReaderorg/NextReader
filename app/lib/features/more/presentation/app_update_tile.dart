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
    final open = await showDialog<bool>(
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
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(labels.close),
            ),
            FilledButton.tonal(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(labels.aboutReleases),
            ),
          ],
        );
      },
    );
    if (mounted && open == true) {
      await showProjectLink(context, ProjectLink.releases);
    }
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
