part of 'info_pages.dart';

bool _canInstall(InstallTarget target) =>
    target == InstallTarget.android || target == InstallTarget.windows;

enum _InstallStep { review, downloading, verified, installing, complete }

class _UpdateReview extends StatefulWidget {
  const _UpdateReview({
    required this.release,
    required this.issue,
    required this.installed,
    required this.installer,
    required this.preferences,
  });

  final StableRelease? release;
  final ReleaseIssue? issue;
  final String installed;
  final AppInstaller installer;
  final ReadingPreferences? preferences;

  @override
  State<_UpdateReview> createState() => _UpdateReviewState();
}

class _UpdateReviewState extends State<_UpdateReview> {
  _InstallStep _step = _InstallStep.review;
  UpdateTransfer? _transfer;
  PackageIssue? _failure;
  String? _folder;
  bool _closed = false;
  bool _eligible = true;

  bool get _busy =>
      _step == _InstallStep.downloading || _step == _InstallStep.installing;

  bool get _autoAllowed {
    final owner = widget.preferences;
    return owner == null || _automaticChecksAllowed(owner);
  }

  bool get _current =>
      mounted &&
      _autoAllowed &&
      !_closed &&
      _eligible &&
      ModalRoute.isCurrentOf(context) == true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      context
              .getInheritedWidgetOfExactType<SecurityScope>()
              ?.notifier
              ?.sealed !=
          true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final secure = SecurityScope.maybeOf(context);
    final owner = widget.preferences;
    final preferences = ReadingScope.maybeOf(context);
    _eligible =
        secure?.sealed != true &&
        _autoAllowed &&
        (owner == null || identical(owner, preferences));
    if (!_eligible && _transfer != null) {
      _retire();
      _step = _InstallStep.review;
      _failure = PackageIssue.cancelled;
    }
  }

  void _retire() {
    final transfer = _transfer;
    _transfer = null;
    if (transfer != null) unawaited(transfer.discard());
  }

  void _close() {
    _closed = true;
    _retire();
  }

  @override
  void dispose() {
    _close();
    super.dispose();
  }

  Future<void> _download() async {
    final release = widget.release;
    if (!_current ||
        _busy ||
        _transfer != null ||
        release == null ||
        !release.updateAvailable ||
        !_canInstall(widget.installer.target)) {
      return;
    }
    setState(() {
      _step = _InstallStep.downloading;
      _failure = null;
    });
    UpdateTransfer? transfer;
    try {
      transfer = widget.installer.start(
        installed: widget.installed,
        version: release.version,
      );
      _transfer = transfer;
      await transfer.verified;
      if (!mounted || _closed || _transfer != transfer) return;
      setState(() => _step = _InstallStep.verified);
    } on PackageIssue catch (issue) {
      if (!mounted || _closed || _transfer != transfer) return;
      _retire();
      setState(() {
        _step = _InstallStep.review;
        _failure = issue;
      });
    }
  }

  Future<void> _install() async {
    final transfer = _transfer;
    if (!_current || _step != _InstallStep.verified || transfer == null) return;
    setState(() {
      _step = _InstallStep.installing;
      _failure = null;
    });
    try {
      final folder = await transfer.install(
        isCurrent: () => _current && _transfer == transfer,
      );
      if (!mounted || _closed || _transfer != transfer) return;
      _retire();
      setState(() {
        _step = _InstallStep.complete;
        _folder = folder;
      });
    } on PackageIssue catch (issue) {
      if (!mounted || _closed || _transfer != transfer) return;
      if (issue == PackageIssue.cancelled ||
          issue == PackageIssue.signature ||
          issue == PackageIssue.incompatible ||
          issue == PackageIssue.unsupported) {
        _retire();
      }
      setState(() {
        _step = _transfer == null ? _InstallStep.review : _InstallStep.verified;
        _failure = issue == PackageIssue.dismissed ? null : issue;
      });
    }
  }

  Future<void> _settings() async {
    if (!_current || _busy || _failure != PackageIssue.permission) return;
    try {
      await widget.installer.openSettings();
    } on PackageIssue catch (issue) {
      if (_current && _failure == PackageIssue.permission) {
        setState(() => _failure = issue);
      }
    }
  }

  String? _message(AppStrings s) {
    final releaseFailure = switch (widget.issue) {
      ReleaseIssue.consent => s.appUpdateConsent,
      ReleaseIssue.version => s.appUpdateUnknownBuild,
      ReleaseIssue.missing => s.appUpdateMissing,
      ReleaseIssue.limited => s.appUpdateLimited,
      ReleaseIssue.network => s.appUpdateOffline,
      ReleaseIssue.response => s.appUpdateInvalid,
      null => null,
    };
    if (releaseFailure != null || widget.release?.updateAvailable != true) {
      return releaseFailure;
    }
    final error = switch (_failure) {
      PackageIssue.signature => s.updaterUntrusted,
      PackageIssue.incompatible => s.updaterIncompatible,
      PackageIssue.storage => s.updaterStorage,
      PackageIssue.exists => s.updaterExists,
      PackageIssue.permission => s.updaterPermission,
      PackageIssue.busy => s.updaterBusy,
      PackageIssue.cancelled => _eligible ? s.updaterCancelled : s.cancelled,
      PackageIssue.network => s.appUpdateOffline,
      PackageIssue.missing => s.updaterMissingPackage,
      PackageIssue.limited => s.appUpdateLimited,
      PackageIssue.unsupported => s.updaterManual,
      PackageIssue.installer => s.updaterInstallerFailed,
      PackageIssue.dismissed || null => null,
    };
    if (error != null) return error;
    if (!_eligible &&
        _step == _InstallStep.review &&
        _canInstall(widget.installer.target)) {
      return null;
    }
    return switch (_step) {
      _InstallStep.review => switch (widget.installer.target) {
        InstallTarget.android => s.updaterDownloadAndroid,
        InstallTarget.windows => s.updaterDownloadWindows,
        InstallTarget.ios => s.updaterIos,
        InstallTarget.external => s.updaterManual,
      },
      _InstallStep.downloading => s.updaterCheckingPackage,
      _InstallStep.verified =>
        widget.installer.target == InstallTarget.windows
            ? s.updaterInstallWindows
            : s.updaterVerified,
      _InstallStep.installing => s.updaterPreparing,
      _InstallStep.complete =>
        _folder == null ? s.updaterConfirmAndroid : s.updaterPortableReady,
    };
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final release = widget.release;
    final message = _message(s);
    final complete = _step == _InstallStep.complete;
    final ready = _step == _InstallStep.verified;
    final offer =
        release?.updateAvailable == true &&
        _canInstall(widget.installer.target) &&
        _failure != PackageIssue.unsupported &&
        _failure != PackageIssue.incompatible &&
        _eligible &&
        !_busy &&
        !complete;
    return PopScope<_ReleaseDecision>(
      onPopInvokedWithResult: (popped, _) {
        if (popped) _close();
      },
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.all(Space.md),
        title: Text(
          release == null
              ? s.checkForUpdates
              : release.updateAvailable
              ? s.appUpdateAvailable(release.version)
              : s.appUpdateCurrent,
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (release != null)
              Text(s.appUpdateVersions(widget.installed, release.version)),
            if (message != null) ...[
              const SizedBox(height: Space.md),
              Semantics(liveRegion: true, child: Text(message)),
            ],
            if (_busy) ...[
              const SizedBox(height: Space.md),
              LinearProgressIndicator(semanticsLabel: message),
            ],
            if (_folder case final folder?) SelectableText(folder),
            if (_failure == PackageIssue.permission && _eligible)
              TextButton.icon(
                onPressed: _settings,
                icon: const Icon(Icons.settings_outlined),
                label: Text(s.settings),
              ),
            if (!_busy && !complete) ...[
              if (release != null) ...[
                const SizedBox(height: Space.lg),
                Text(
                  s.updaterNotes,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                SelectableText(
                  release.notes.isEmpty ? s.appUpdateNoNotes : release.notes,
                ),
              ],
              const SizedBox(height: Space.sm),
              Wrap(
                children: [
                  TextButton(
                    onPressed: () =>
                        Navigator.pop(context, _ReleaseDecision.open),
                    child: Text(s.aboutReleases),
                  ),
                  if (widget.preferences != null &&
                      release != null &&
                      _eligible) ...[
                    TextButton(
                      onPressed: () =>
                          Navigator.pop(context, _ReleaseDecision.skip),
                      child: Text(s.updaterSkip),
                    ),
                    TextButton(
                      onPressed: () =>
                          Navigator.pop(context, _ReleaseDecision.later),
                      child: Text(s.updaterLater),
                    ),
                  ],
                ],
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(_busy ? s.cancel : s.close),
          ),
          if (offer)
            FilledButton(
              onPressed: ready ? _install : _download,
              child: Text(
                ready
                    ? s.install
                    : _failure == null
                    ? s.download
                    : s.retry,
              ),
            ),
        ],
      ),
    );
  }
}
