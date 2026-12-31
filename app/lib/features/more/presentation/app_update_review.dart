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

class _UpdateReviewState extends State<_UpdateReview>
    with WidgetsBindingObserver {
  _InstallStep _step = _InstallStep.review;
  UpdateTransfer? _transfer;
  StreamSubscription<UpdateProgress>? _progressSub;
  UpdateProgress? _progress;
  DateTime? _lastProgressAt;
  Duration? _lastFrameStamp;
  int _lastProgressBytes = 0;
  double? _bytesPerSecond;
  Timer? _resumeInstallTimer;
  PackageIssue? _failure;
  String? _folder;
  bool _closed = false;
  bool _eligible = true;
  bool _openedSettings = false;
  bool _canInstallNow = true;
  bool _confirmingCancel = false;

  bool get _busy =>
      _step == _InstallStep.downloading || _step == _InstallStep.installing;

  bool get _confirmBackCancel =>
      _step == _InstallStep.downloading && (_progress?.receivedBytes ?? 0) > 0;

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
      WidgetsBinding.instance.lifecycleState != AppLifecycleState.detached &&
      context
              .getInheritedWidgetOfExactType<SecurityScope>()
              ?.notifier
              ?.sealed !=
          true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.installer.target == InstallTarget.android) {
      unawaited(_refreshPermission());
    }
  }

  Future<bool> _refreshPermission() async {
    if (widget.installer.target != InstallTarget.android) return true;
    final allowed = await widget.installer.canInstallPackages();
    if (mounted && !_closed && _canInstallNow != allowed) {
      setState(() => _canInstallNow = allowed);
    }
    return allowed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _openedSettings &&
        _step == _InstallStep.verified &&
        mounted &&
        !_closed) {
      _openedSettings = false;
      unawaited(_handleSettingsReturn());
    }
  }

  Future<void> _handleSettingsReturn() async {
    final allowed = await _refreshPermission();
    if (!mounted || _closed || _step != _InstallStep.verified) return;
    if (!allowed) {
      if (_failure != PackageIssue.permission) {
        setState(() => _failure = PackageIssue.permission);
      }
      return;
    }
    if (_failure == PackageIssue.permission) {
      setState(() => _failure = null);
    }
    if (_transfer == null) return;
    // Give Android a brief beat after onResume so window focus settles before
    // PackageInstaller checks foreground focus.
    _resumeInstallTimer?.cancel();
    _resumeInstallTimer = Timer(const Duration(milliseconds: 250), () {
      if (_current &&
          _step == _InstallStep.verified &&
          _transfer != null &&
          _failure == null) {
        unawaited(_install());
      }
    });
  }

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
    _resumeInstallTimer?.cancel();
    _resumeInstallTimer = null;
    final sub = _progressSub;
    _progressSub = null;
    if (sub != null) unawaited(sub.cancel());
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
    WidgetsBinding.instance.removeObserver(this);
    _close();
    super.dispose();
  }

  void _onProgress(UpdateProgress update) {
    final now = DateTime.now();
    final frame = WidgetsBinding.instance.currentSystemFrameTimeStamp;
    if (!update.cached && update.receivedBytes > _lastProgressBytes) {
      if (_lastProgressAt != null && _lastFrameStamp != null) {
        final wallMs = now.difference(_lastProgressAt!).inMilliseconds;
        final frameMs = (frame - _lastFrameStamp!).inMilliseconds;
        final elapsedMs = wallMs > frameMs ? wallMs : frameMs;
        if (elapsedMs >= 100) {
          final instant =
              (update.receivedBytes - _lastProgressBytes) * 1000.0 / elapsedMs;
          _bytesPerSecond = _bytesPerSecond == null
              ? instant
              : (_bytesPerSecond! * 0.65) + (instant * 0.35);
          _lastProgressAt = now;
          _lastFrameStamp = frame;
          _lastProgressBytes = update.receivedBytes;
        }
      } else {
        _lastProgressAt = now;
        _lastFrameStamp = frame;
        _lastProgressBytes = update.receivedBytes;
      }
    }
    setState(() => _progress = update);
  }

  Future<void> _requestCancel() async {
    if (_confirmingCancel || !mounted || _closed) return;
    if (_step != _InstallStep.downloading) {
      Navigator.pop(context);
      return;
    }
    _confirmingCancel = true;
    try {
      final s = context.l10n;
      final stop = await confirmReaderAction(
        context,
        s.updaterCancelTitle,
        s.updaterCancelPrompt,
        action: s.updaterCancelAction,
      );
      if (stop && mounted && !_closed) {
        _close();
        Navigator.pop(context);
      }
    } finally {
      _confirmingCancel = false;
    }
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
    _lastProgressAt = DateTime.now();
    _lastFrameStamp = WidgetsBinding.instance.currentSystemFrameTimeStamp;
    _lastProgressBytes = 0;
    _bytesPerSecond = null;
    setState(() {
      _step = _InstallStep.downloading;
      _failure = null;
      _progress = null;
    });
    UpdateTransfer? transfer;
    try {
      transfer = widget.installer.start(
        installed: widget.installed,
        version: release.version,
      );
      _transfer = transfer;
      _progress = transfer.latestProgress;
      _progressSub = transfer.progress.listen((update) {
        if (!mounted || _closed || _transfer != transfer) return;
        _onProgress(update);
      });
      await transfer.verified;
      if (!mounted || _closed || _transfer != transfer) return;
      final latest = transfer.latestProgress ?? _progress;
      final allowed = await _refreshPermission();
      if (!mounted || _closed || _transfer != transfer) return;
      _bytesPerSecond = null;
      setState(() {
        _progress = latest;
        _step = _InstallStep.verified;
        _canInstallNow = allowed;
        if (!allowed) _failure = PackageIssue.permission;
      });
    } on PackageIssue catch (issue) {
      if (!mounted || _closed || _transfer != transfer) return;
      _bytesPerSecond = null;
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
    _resumeInstallTimer?.cancel();
    setState(() {
      _step = _InstallStep.installing;
      _failure = null;
    });
    try {
      final folder = await transfer.install(
        isCurrent: () => _current && _transfer == transfer,
      );
      if (!mounted || _closed || _transfer != transfer) return;
      if (widget.preferences case final prefs?) {
        clearDetectedAppUpdate(prefs);
      }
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
        if (issue == PackageIssue.permission) _canInstallNow = false;
        _step = _transfer == null ? _InstallStep.review : _InstallStep.verified;
        _failure = issue == PackageIssue.dismissed ? null : issue;
      });
    }
  }

  Future<void> _settings() async {
    if (!_current || _busy || _failure != PackageIssue.permission) return;
    _openedSettings = true;
    try {
      await widget.installer.openSettings();
    } on PackageIssue catch (issue) {
      _openedSettings = false;
      if (_current && _failure == PackageIssue.permission) {
        setState(() => _failure = issue);
      }
    }
  }

  String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).ceil()} KB';
  }

  String _formatSpeed(double bytesPerSecond) {
    if (bytesPerSecond >= 1024 * 1024) {
      return '${(bytesPerSecond / (1024 * 1024)).toStringAsFixed(1)} MB/s';
    }
    return '${(bytesPerSecond / 1024).ceil()} KB/s';
  }

  double? get _downloadFraction {
    if (_step != _InstallStep.downloading) return null;
    final progress = _progress;
    final total = progress?.totalBytes;
    if (progress == null || total == null || total <= 0) return null;
    return (progress.receivedBytes / total).clamp(0.0, 1.0);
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
      _InstallStep.downloading => () {
        final progress = _progress;
        if (progress == null || progress.receivedBytes <= 0) {
          return s.updaterCheckingPackage;
        }
        final speed = _bytesPerSecond;
        final speedLabel = speed != null && speed > 0
            ? _formatSpeed(speed)
            : null;
        final total = progress.totalBytes;
        if (total != null && total > 0) {
          final pct = ((progress.receivedBytes * 100) / total)
              .clamp(0, 100)
              .round();
          return speedLabel != null
              ? s.updaterDownloadingProgressSpeed(
                  '$pct',
                  _formatBytes(progress.receivedBytes),
                  _formatBytes(total),
                  speedLabel,
                )
              : s.updaterDownloadingProgress(
                  '$pct',
                  _formatBytes(progress.receivedBytes),
                  _formatBytes(total),
                );
        }
        return speedLabel != null
            ? s.updaterDownloadingBytesSpeed(
                _formatBytes(progress.receivedBytes),
                speedLabel,
              )
            : s.updaterDownloadingBytes(_formatBytes(progress.receivedBytes));
      }(),
      _InstallStep.verified =>
        _progress?.cached == true
            ? s.updaterCachedVerified
            : widget.installer.target == InstallTarget.windows
            ? s.updaterInstallWindows
            : s.updaterVerified,
      _InstallStep.installing => s.updaterPreparing,
      _InstallStep.complete =>
        _folder == null ? s.updaterConfirmAndroid : s.updaterPortableReady,
    };
  }

  Widget _stepChip(
    BuildContext context, {
    required String label,
    required bool done,
    required bool active,
  }) {
    final colors = Theme.of(context).colorScheme;
    final bg = done
        ? colors.primaryContainer
        : active
        ? colors.secondaryContainer
        : colors.surfaceContainerHighest;
    final fg = done
        ? colors.onPrimaryContainer
        : active
        ? colors.onSecondaryContainer
        : colors.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            done
                ? Icons.check_circle_rounded
                : active
                ? Icons.radio_button_checked_rounded
                : Icons.radio_button_unchecked_rounded,
            size: 16,
            color: fg,
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(color: fg),
          ),
        ],
      ),
    );
  }

  Widget _statusCard(
    BuildContext context,
    String message, {
    required bool needsPermission,
    required bool ready,
    required bool complete,
    required bool hasError,
  }) {
    final colors = Theme.of(context).colorScheme;
    final (bg, fg, icon) = switch ((
      needsPermission,
      hasError,
      complete || ready,
    )) {
      (true, _, _) => (
        colors.secondaryContainer,
        colors.onSecondaryContainer,
        Icons.admin_panel_settings_outlined,
      ),
      (_, true, _) => (
        colors.errorContainer,
        colors.onErrorContainer,
        Icons.error_outline_rounded,
      ),
      (_, _, true) => (
        colors.primaryContainer,
        colors.onPrimaryContainer,
        Icons.verified_rounded,
      ),
      _ => (
        colors.surfaceContainerHighest,
        colors.onSurfaceVariant,
        Icons.system_update_rounded,
      ),
    };
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(Space.md),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(Space.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 20, color: fg),
              const SizedBox(width: Space.sm),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    message,
                    style: Theme.of(
                      context,
                    ).textTheme.bodyMedium?.copyWith(color: fg),
                  ),
                ),
              ),
            ],
          ),
          if (_busy) ...[
            const SizedBox(height: Space.sm),
            LinearProgressIndicator(
              value: _downloadFraction,
              semanticsLabel: message,
            ),
          ],
          if (needsPermission && _eligible) ...[
            const SizedBox(height: Space.sm),
            FilledButton.tonalIcon(
              onPressed: _settings,
              icon: const Icon(Icons.settings_outlined),
              label: Text(context.l10n.settings),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final release = widget.release;
    final message = _message(s);
    final complete = _step == _InstallStep.complete;
    final ready = _step == _InstallStep.verified;
    final needsPermission = _failure == PackageIssue.permission;
    final showAllowStep =
        widget.installer.target == InstallTarget.android &&
        (!_canInstallNow || needsPermission);
    final hasError =
        widget.issue != null ||
        (_failure != null &&
            _failure != PackageIssue.permission &&
            _failure != PackageIssue.dismissed);
    final showSteps =
        release?.updateAvailable == true &&
        _canInstall(widget.installer.target) &&
        _eligible;
    final offer =
        release?.updateAvailable == true &&
        _canInstall(widget.installer.target) &&
        _failure != PackageIssue.unsupported &&
        _failure != PackageIssue.incompatible &&
        _eligible &&
        !_busy &&
        !complete;
    return PopScope<_ReleaseDecision>(
      canPop: !_confirmBackCancel,
      onPopInvokedWithResult: (popped, _) {
        if (popped) {
          _close();
        } else if (_confirmBackCancel) {
          unawaited(_requestCancel());
        }
      },
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.all(Space.md),
        icon: Icon(
          complete
              ? Icons.check_circle_outline_rounded
              : ready
              ? Icons.install_mobile_rounded
              : Icons.system_update_rounded,
          color: colors.primary,
        ),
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
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: Space.sm,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(Space.sm),
                ),
                child: Text(
                  s.appUpdateVersions(widget.installed, release.version),
                  style: theme.textTheme.labelMedium,
                ),
              ),
            if (showSteps) ...[
              const SizedBox(height: Space.md),
              Wrap(
                spacing: Space.xs,
                runSpacing: Space.xs,
                children: [
                  _stepChip(
                    context,
                    label: '1. ${s.download}',
                    done: ready || _step == _InstallStep.installing || complete,
                    active:
                        _step == _InstallStep.review ||
                        _step == _InstallStep.downloading,
                  ),
                  if (showAllowStep) ...[
                    _stepChip(
                      context,
                      label: '2. ${s.updaterStepAllow}',
                      done: _canInstallNow && !needsPermission,
                      active: ready && needsPermission,
                    ),
                    _stepChip(
                      context,
                      label: '3. ${s.install}',
                      done: complete,
                      active:
                          (ready && !needsPermission) ||
                          _step == _InstallStep.installing,
                    ),
                  ] else
                    _stepChip(
                      context,
                      label: '2. ${s.install}',
                      done: complete,
                      active: ready || _step == _InstallStep.installing,
                    ),
                ],
              ),
            ],
            if (message != null) ...[
              const SizedBox(height: Space.md),
              _statusCard(
                context,
                message,
                needsPermission: needsPermission,
                ready: ready,
                complete: complete,
                hasError: hasError,
              ),
            ] else if (_busy) ...[
              const SizedBox(height: Space.md),
              LinearProgressIndicator(value: _downloadFraction),
            ],
            if (_folder case final folder?) ...[
              const SizedBox(height: Space.sm),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(Space.sm),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(Space.sm),
                ),
                child: SelectableText(folder, style: theme.textTheme.bodySmall),
              ),
            ],
            if (!_busy && !complete) ...[
              if (release != null) ...[
                const SizedBox(height: Space.md),
                Text(s.updaterNotes, style: theme.textTheme.titleSmall),
                const SizedBox(height: Space.xs),
                Container(
                  width: double.infinity,
                  constraints: const BoxConstraints(maxHeight: 180),
                  padding: const EdgeInsets.all(Space.sm),
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerLow,
                    border: Border.all(color: colors.outlineVariant),
                    borderRadius: BorderRadius.circular(Space.sm),
                  ),
                  child: SingleChildScrollView(
                    child: _ReleaseNotesMarkdown(
                      notes: release.notes,
                      emptyLabel: s.appUpdateNoNotes,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: Space.md),
              Wrap(
                spacing: Space.xs,
                runSpacing: Space.xs,
                children: [
                  OutlinedButton.icon(
                    onPressed: () =>
                        Navigator.pop(context, _ReleaseDecision.open),
                    icon: const Icon(Icons.open_in_new_rounded, size: 16),
                    label: Text(s.aboutReleases),
                  ),
                  if (widget.preferences != null &&
                      release != null &&
                      _eligible) ...[
                    OutlinedButton.icon(
                      onPressed: () =>
                          Navigator.pop(context, _ReleaseDecision.later),
                      icon: const Icon(Icons.schedule_rounded, size: 16),
                      label: Text(s.updaterLater),
                    ),
                    OutlinedButton.icon(
                      onPressed: () =>
                          Navigator.pop(context, _ReleaseDecision.skip),
                      icon: const Icon(Icons.skip_next_rounded, size: 16),
                      label: Text(s.updaterSkip),
                    ),
                  ],
                ],
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: _step == _InstallStep.downloading
                ? _requestCancel
                : () => Navigator.pop(context),
            child: Text(_busy ? s.cancel : s.close),
          ),
          if (offer)
            FilledButton.icon(
              onPressed: ready ? _install : _download,
              icon: Icon(
                ready
                    ? Icons.install_mobile_rounded
                    : _failure == null
                    ? Icons.download_rounded
                    : Icons.refresh_rounded,
              ),
              label: Text(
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

/// Renders GitHub Release notes Markdown (headings, bullets, numbered items,
/// blockquotes, horizontal rules, and inline bold/italic/code/link text)
/// safely without launching arbitrary links from the release body.
class _ReleaseNotesMarkdown extends StatelessWidget {
  const _ReleaseNotesMarkdown({required this.notes, required this.emptyLabel});

  final String notes;
  final String emptyLabel;

  static final _headingRe = RegExp(r'^(#{1,4})\s+(.+?)\s*#*$');
  static final _bulletRe = RegExp(r'^(\s*)[-*+]\s+(.+)$');
  static final _orderedRe = RegExp(r'^(\s*)(\d+)\.\s+(.+)$');
  static final _ruleRe = RegExp(r'^\s*(?:[-*_]\s*){3,}$');
  static final _inlineRe = RegExp(
    r'(\*\*[^*]+\*\*|__[^_]+__|`[^`]+`|\[[^\]]+\]\([^)]+\)|\*[^*\n]+\*)',
  );

  List<InlineSpan> _parseInline(
    String text,
    TextStyle base,
    ColorScheme colors,
  ) {
    final spans = <InlineSpan>[];
    var cursor = 0;
    for (final match in _inlineRe.allMatches(text)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, match.start)));
      }
      final token = match.group(0)!;
      if ((token.startsWith('**') && token.endsWith('**')) ||
          (token.startsWith('__') && token.endsWith('__'))) {
        spans.add(
          TextSpan(
            text: token.substring(2, token.length - 2),
            style: base.copyWith(fontWeight: FontWeight.w600),
          ),
        );
      } else if (token.startsWith('`') && token.endsWith('`')) {
        spans.add(
          TextSpan(
            text: token.substring(1, token.length - 1),
            style: base.copyWith(
              fontFamily: 'monospace',
              backgroundColor: colors.surfaceContainerHighest,
            ),
          ),
        );
      } else if (token.startsWith('[')) {
        final closeBracket = token.indexOf(']');
        final label = closeBracket > 1 ? token.substring(1, closeBracket) : token;
        spans.add(
          TextSpan(
            text: label,
            style: base.copyWith(
              color: colors.primary,
              decoration: TextDecoration.underline,
            ),
          ),
        );
      } else if (token.startsWith('*') && token.endsWith('*')) {
        spans.add(
          TextSpan(
            text: token.substring(1, token.length - 1),
            style: base.copyWith(fontStyle: FontStyle.italic),
          ),
        );
      } else {
        spans.add(TextSpan(text: token));
      }
      cursor = match.end;
    }
    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final bodyStyle =
        theme.textTheme.bodySmall ?? const TextStyle(fontSize: 12);
    final trimmed = notes.trim();
    if (trimmed.isEmpty) {
      return SelectableText(emptyLabel, style: bodyStyle);
    }

    final blocks = <Widget>[];
    final paragraph = <String>[];

    void flushParagraph() {
      if (paragraph.isEmpty) return;
      final joined = paragraph.join(' ');
      paragraph.clear();
      blocks.add(
        Padding(
          padding: const EdgeInsets.only(bottom: Space.xs),
          child: Text.rich(
            TextSpan(
              style: bodyStyle,
              children: _parseInline(joined, bodyStyle, colors),
            ),
          ),
        ),
      );
    }

    for (final raw in trimmed.split('\n')) {
      final line = raw.trimRight();
      if (line.trim().isEmpty) {
        flushParagraph();
        continue;
      }
      if (_ruleRe.hasMatch(line)) {
        flushParagraph();
        blocks.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.xs),
            child: Divider(height: 1, color: colors.outlineVariant),
          ),
        );
        continue;
      }
      if (_headingRe.firstMatch(line) case final heading?) {
        flushParagraph();
        final level = heading.group(1)!.length;
        final headingStyle = (level <= 2
                ? theme.textTheme.titleSmall
                : theme.textTheme.labelLarge)
            ?.copyWith(fontWeight: FontWeight.w700) ??
            bodyStyle.copyWith(fontWeight: FontWeight.w700);
        blocks.add(
          Padding(
            padding: EdgeInsets.only(
              top: blocks.isEmpty ? 0 : Space.xs,
              bottom: 4,
            ),
            child: Text.rich(
              TextSpan(
                style: headingStyle,
                children: _parseInline(heading.group(2)!, headingStyle, colors),
              ),
            ),
          ),
        );
        continue;
      }
      if (_bulletRe.firstMatch(line) case final bullet?) {
        flushParagraph();
        final indent = ((bullet.group(1)?.length ?? 0) ~/ 2) * 12.0;
        blocks.add(
          Padding(
            padding: EdgeInsetsDirectional.only(
              start: indent,
              bottom: 4,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 6),
                  child: Text('•', style: bodyStyle),
                ),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      style: bodyStyle,
                      children: _parseInline(
                        bullet.group(2)!,
                        bodyStyle,
                        colors,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        continue;
      }
      if (_orderedRe.firstMatch(line) case final ordered?) {
        flushParagraph();
        final indent = ((ordered.group(1)?.length ?? 0) ~/ 2) * 12.0;
        blocks.add(
          Padding(
            padding: EdgeInsetsDirectional.only(
              start: indent,
              bottom: 4,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 6),
                  child: Text('${ordered.group(2)!}.', style: bodyStyle),
                ),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      style: bodyStyle,
                      children: _parseInline(
                        ordered.group(3)!,
                        bodyStyle,
                        colors,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        continue;
      }
      if (line.trimLeft().startsWith('>')) {
        flushParagraph();
        final quote = line.trimLeft().substring(1).trimLeft();
        final quoteStyle = bodyStyle.copyWith(color: colors.onSurfaceVariant);
        blocks.add(
          Container(
            margin: const EdgeInsets.only(bottom: Space.xs),
            padding: const EdgeInsetsDirectional.only(start: Space.sm),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(color: colors.outline, width: 2),
              ),
            ),
            child: Text.rich(
              TextSpan(
                style: quoteStyle,
                children: _parseInline(quote, quoteStyle, colors),
              ),
            ),
          ),
        );
        continue;
      }
      paragraph.add(line.trim());
    }
    flushParagraph();

    return SelectionArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: blocks,
      ),
    );
  }
}
