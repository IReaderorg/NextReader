part of 'diagnostics_page.dart';

String _issueTotals(AppStrings s, LocalIssueCounts counts) => [
  s.diagnosticsLine(s.localIssuesFramework, s.formatNumber(counts.framework)),
  s.diagnosticsLine(s.localIssuesAsync, s.formatNumber(counts.asynchronous)),
  s.diagnosticsLine(s.localIssuesMemory, s.formatNumber(counts.memory)),
].join('\n');

Widget _reportActions(
  BuildContext context,
  VoidCallback? copy, {
  Widget? option,
}) {
  final s = context.l10n;
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(s.diagnosticsCopyHint, style: Theme.of(context).textTheme.bodySmall),
      ?option,
      const SizedBox(height: Space.sm),
      FilledButton.tonalIcon(
        onPressed: copy,
        icon: const Icon(Icons.copy_rounded),
        label: Text(s.diagnosticsCopy),
      ),
    ],
  );
}

enum _IssueAction { enable, clear, disable }

/// Mounted only for a public, unlocked profile. Retain the displayed review
/// while scrolling, and discard it when the profile or privacy session changes.
class _LocalIssueSection extends StatefulWidget {
  const _LocalIssueSection({
    required super.key,
    required this.store,
    required this.allowed,
    required this.refresh,
    required this.copy,
  });

  final LocalIssueStore store;
  final bool Function() allowed;
  final Future<LibraryDiagnostics> refresh;
  final Future<void> Function(LocalIssueCounts?)? copy;

  @override
  State<_LocalIssueSection> createState() => _LocalIssueSectionState();
}

class _LocalIssueSectionState extends State<_LocalIssueSection>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  LocalIssueCounts? _counts;
  LocalIssueProblem? _problem;
  ModalRoute<dynamic>? _review;
  int _generation = 0;
  bool _busy = false;
  bool _include = false;
  bool _foreground = true;

  @override
  bool get wantKeepAlive => true;
  bool get _active => mounted && _foreground && widget.allowed();
  bool get _visible => _active && ModalRoute.isCurrentOf(context) == true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    if (_foreground) unawaited(_request());
  }

  @override
  void didUpdateWidget(_LocalIssueSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.refresh != oldWidget.refresh && !_busy && _review == null) {
      unawaited(_request());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (_foreground == active) return;
    _foreground = active;
    if (active) {
      if (_active) unawaited(_request());
    } else {
      setState(_forget);
    }
  }

  void _forget() {
    _generation++;
    _busy = _include = false;
    _counts = null;
    _problem = null;
    final route = _review;
    _review = null;
    if (route != null) _dismiss(route);
  }

  void _dismiss(ModalRoute<dynamic> route) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _forget();
    super.dispose();
  }

  Future<bool> _request({
    _IssueAction? action,
    LocalIssueCounts? expected,
    LocalIssueCounts? copying,
  }) async {
    if (_busy || !_active) return false;
    if (action != null &&
        (expected == null || expected != _counts || !_visible)) {
      return false;
    }
    final request = ++_generation;
    bool current() => _active && request == _generation;
    setState(() {
      _busy = true;
      if (copying == null) _include = false;
      _problem = null;
    });
    try {
      LocalIssueCounts next;
      var stale = false;
      try {
        next = await widget.store.issueCounts(
          action: action?.name ?? 'load',
          expected: expected,
        );
      } on LocalIssueProblem catch (problem) {
        if (!current() ||
            action == null ||
            problem != LocalIssueProblem.stale) {
          rethrow;
        }
        // Never repeat a write using a newly loaded revision.
        stale = true;
        next = await widget.store.issueCounts();
      }
      if (!current()) return false;
      _counts = next;
      if (stale || copying != null && next != copying) {
        _include = false;
        _problem = LocalIssueProblem.stale;
        return false;
      }
      return true;
    } catch (_) {
      if (current()) {
        _counts = null;
        _include = false;
        _problem = LocalIssueProblem.unavailable;
      }
      return false;
    } finally {
      if (current()) setState(() => _busy = false);
    }
  }

  Future<void> _confirm(_IssueAction action, LocalIssueCounts shown) async {
    if (_busy || !_visible || shown != _counts || _review != null) return;
    final generation = _generation;
    final s = context.l10n;
    final (title, detail, button) = switch (action) {
      _IssueAction.enable => (
        s.localIssuesEnable,
        [
          s.localIssuesHint,
          [
            s.localIssuesFramework,
            s.localIssuesAsync,
            s.localIssuesMemory,
          ].join('\n'),
          s.localIssuesPrivacy,
        ].join('\n\n'),
        s.enable,
      ),
      _IssueAction.clear => (
        s.localIssuesClear,
        [s.localIssuesClearHint, _issueTotals(s, shown)].join('\n\n'),
        s.localIssuesClear,
      ),
      _IssueAction.disable => (
        s.localIssuesDisable,
        _issueTotals(s, shown),
        s.disable,
      ),
    };
    final confirmed = await confirmReaderAction(
      context,
      title,
      detail,
      action: button,
      onRoute: (route) {
        if (!_active || generation != _generation) {
          _dismiss(route);
        } else {
          _review = route;
        }
      },
    );
    if (!mounted || generation != _generation) return;
    _review = null;
    if (confirmed) await _request(action: action, expected: shown);
  }

  Future<void> _copy() async {
    if (_busy || !_visible || widget.copy == null) return;
    final refresh = widget.refresh;
    final shown = _include ? _counts : null;
    if (_include &&
        (shown == null || !shown.enabled || !await _request(copying: shown))) {
      return;
    }
    if (!_visible ||
        widget.refresh != refresh ||
        shown != null && (!_include || _counts != shown)) {
      return;
    }
    if (shown != null) setState(() => _include = false);
    await widget.copy?.call(shown);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (!_active) return const SizedBox.shrink();
    final s = context.l10n;
    final counts = _counts;
    final enabled = counts?.enabled == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_busy) const LoadingBar(),
        SettingsGroup(
          children: [
            if (counts == null)
              ActionTile(
                icon: Icons.refresh_rounded,
                title: s.localIssuesTitle,
                subtitle: _busy ? s.loading : s.localIssuesUnavailable,
                onTap: _busy ? null : () => _request(),
              )
            else ...[
              SwitchListTile.adaptive(
                title: Text(s.localIssuesTitle),
                subtitle: Text(s.localIssuesHint),
                value: enabled,
                onChanged: _busy
                    ? null
                    : (value) => _confirm(
                        value ? _IssueAction.enable : _IssueAction.disable,
                        counts,
                      ),
              ),
              if (enabled)
                Padding(
                  padding: const EdgeInsets.all(Space.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(_issueTotals(s, counts)),
                      const SizedBox(height: Space.sm),
                      Wrap(
                        spacing: Space.sm,
                        children: [
                          TextButton.icon(
                            icon: const Icon(Icons.refresh_rounded),
                            onPressed: _busy ? null : () => _request(),
                            label: Text(s.refresh),
                          ),
                          TextButton.icon(
                            icon: const Icon(Icons.delete_outline_rounded),
                            onPressed: _busy
                                ? null
                                : () => _confirm(_IssueAction.clear, counts),
                            label: Text(s.localIssuesClear),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              if (_problem == LocalIssueProblem.stale)
                Padding(
                  padding: const EdgeInsets.all(Space.md),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(s.localIssuesStale),
                  ),
                ),
            ],
          ],
        ),
        const SizedBox(height: Space.lg),
        _reportActions(
          context,
          _busy || widget.copy == null ? null : _copy,
          option: enabled
              ? CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(s.localIssuesInclude),
                  value: _include,
                  onChanged: _busy || widget.copy == null
                      ? null
                      : (value) => setState(() => _include = value == true),
                )
              : null,
        ),
      ],
    );
  }
}
