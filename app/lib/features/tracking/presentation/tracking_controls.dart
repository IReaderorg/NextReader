part of 'tracking_page.dart';

extension _TrackerText on Tracker {
  String display(AppStrings strings) => switch (this) {
    Tracker.aniList => strings.trackerAniList,
    Tracker.myAnimeList => strings.trackerMyAnimeList,
    Tracker.kitsu => strings.trackerKitsu,
    Tracker.mangaUpdates => strings.trackerMangaUpdates,
    Tracker.myNovelList => strings.trackerMyNovelList,
  };
}

extension _AccountText on TrackerInfo {
  String destination(AppStrings strings) => host ?? tracker.display(strings);
  String identity(AppStrings strings) => [
    tracker.display(strings),
    if (host case final address? when address.isNotEmpty)
      '\u2068$address\u2069',
    if (name.isNotEmpty) strings.trackerConnectedAs(name),
  ].join('\n');
  bool get supportsRefresh =>
      !unreadable &&
      (tracker == Tracker.myAnimeList || tracker == Tracker.kitsu);
}

extension _MatchText on TrackerTitle {
  String details(AppStrings strings) => chapters > 0
      ? strings.trackerResult(strings.trackerChapters(chapters), id)
      : strings.trackerResultId(id);
}

extension _StatusText on ReadingStatus {
  String label(AppStrings strings) => switch (this) {
    ReadingStatus.reading => strings.reading,
    ReadingStatus.complete => strings.completed,
    ReadingStatus.hold => strings.trackerHold,
    ReadingStatus.dropped => strings.trackerDropped,
    ReadingStatus.planned => strings.trackerPlanned,
    ReadingStatus.repeating => strings.trackerRepeating,
  };
}

extension _ReadingText on Reading {
  String label(AppStrings strings) => score == null
      ? strings.trackerReading(status.label(strings), chapter)
      : strings.trackerReadingScore(status.label(strings), chapter, score!);
}

TrackIssue _failure(Object? error) =>
    error is TrackingFailure ? error.issue : TrackIssue.unavailable;

String _message(AppStrings strings, TrackIssue issue) => switch (issue) {
  TrackIssue.unavailable => strings.trackerUnavailable,
  TrackIssue.credentials => strings.trackerCredentials,
  TrackIssue.busy => strings.trackerBusy,
  TrackIssue.rejected => strings.trackerRejected,
  TrackIssue.invalidResponse => strings.trackerInvalidResponse,
  TrackIssue.storage => strings.trackerStorage,
  TrackIssue.stale => strings.trackerStale,
  TrackIssue.conflict => strings.trackerConflict,
  TrackIssue.pending => strings.trackerPending,
};

String _take(TextEditingController field) {
  final value = field.text;
  field.clear();
  return value;
}

Widget _credentialField(
  String key,
  String label,
  TextEditingController controller, {
  required bool busy,
  bool obscure = true,
  TextInputType? keyboardType,
}) => TextField(
  key: Key(key),
  controller: controller,
  enabled: !busy,
  obscureText: obscure,
  autocorrect: false,
  enableSuggestions: false,
  enableIMEPersonalizedLearning: false,
  autofillHints: null,
  textDirection: TextDirection.ltr,
  keyboardType: keyboardType,
  decoration: InputDecoration(labelText: label),
);

/// Keep submission guards, scroll behavior and error rendering consistent.
/// A provider failure never surfaces its private cause in the sheet.
abstract class _TrackerSheet<T extends StatefulWidget> extends State<T> {
  bool busy = false;
  TrackIssue? issue;
  final _error = GlobalKey();

  bool _invalidated = false;
  bool _confirming = false;
  int _review = 0;
  ModalRoute<dynamic>? _approval;
  ModalRoute<bool>? _sheetRoute;
  Object? _owner;
  Listenable? _privacy;
  late VoidCallback _watchPrivacy;

  bool get involvesBook => false;
  bool get active =>
      !_invalidated &&
      ModalRoute.isCurrentOf(context) == true &&
      (!involvesBook || !_trackingPrivate(context));
  bool get expired => _invalidated || issue == TrackIssue.stale;
  bool get blocked => busy || expired;
  bool get reloadOnConflict => true;
  GlobalKey? get conflictSummary => null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sheetRoute = ModalRoute.of<bool>(context);
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    final owner = (security, reading);
    if (_owner == null) {
      _owner = owner;
      // Detect even a brief lock or private reading interval between frames.
      _watchPrivacy = () {
        if (security?.session.locked == true ||
            involvesBook &&
                (security?.sealed == true ||
                    security?.session.adultLocked == true ||
                    reading?.incognito == true)) {
          _expire();
        }
      };
      _privacy = Listenable.merge([security, reading])
        ..addListener(_watchPrivacy);
      _watchPrivacy();
    } else if (_owner != owner) {
      _expire();
    }
  }

  void _remove(ModalRoute<dynamic>? route) {
    if (route == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  void _retireReview() {
    // The owner may change before the dialog's first build or while its
    // affirmative pop is completing. Both invalidate the old decision.
    _review++;
    _remove(_approval);
    _approval = null;
  }

  void _expire() {
    if (_invalidated) return;
    _invalidated = true;
    _retireReview();
    _remove(_sheetRoute);
  }

  @override
  void dispose() {
    // A confirmation can still be a separate active route.
    _sheetRoute = null;
    _expire();
    _privacy?.removeListener(_watchPrivacy);
    super.dispose();
  }

  Future<bool> _confirm(String title, String detail, String action) async {
    if (!mounted || expired || !active || _confirming) return false;
    final session = SecurityScope.maybeOf(context)?.coverSession;
    final review = _review;
    _confirming = true;
    try {
      final approved = await confirmReaderAction(
        context,
        title,
        detail,
        action: action,
        onRoute: (route) {
          if (!mounted || review != _review) {
            _remove(route);
          } else {
            _approval = route;
          }
        },
      );
      return approved &&
          mounted &&
          review == _review &&
          active &&
          !expired &&
          SecurityScope.maybeOf(context)?.coverSession == session;
    } finally {
      _approval = null;
      _confirming = false;
    }
  }

  Future<void> runAndClose(Future<void> Function() operation) =>
      run(operation, close: true);

  Future<void> run(
    Future<void> Function() operation, {
    bool close = false,
  }) async {
    if (blocked || !mounted || !active) return;
    setState(() {
      busy = true;
      issue = null;
    });
    try {
      await operation();
      if (close && mounted && active) {
        Navigator.pop(context, true);
      }
    } catch (error) {
      if (mounted && !_invalidated) {
        setState(() => issue = _failure(error));
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final target = issue == TrackIssue.conflict
              ? conflictSummary?.currentContext ?? _error.currentContext
              : _error.currentContext;
          if (target != null && mounted && active) {
            Scrollable.ensureVisible(target);
          }
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget panel(String title, List<Widget> fields) {
    if (_invalidated) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: Space.sheet,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(title, style: theme.textTheme.titleLarge),
          ),
          if (!expired)
            for (final child in fields) ...[
              const SizedBox(height: Space.lg),
              child,
            ],
          if (busy && active)
            const Padding(
              padding: EdgeInsets.only(top: Space.lg),
              child: LinearProgressIndicator(),
            ),
          if (issue case final error?
              when error != TrackIssue.conflict || conflictSummary == null)
            Padding(
              key: _error,
              padding: const EdgeInsets.only(top: Space.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      _message(context.l10n, error),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                  if (expired ||
                      (reloadOnConflict && error == TrackIssue.conflict))
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(context.l10n.refresh),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
