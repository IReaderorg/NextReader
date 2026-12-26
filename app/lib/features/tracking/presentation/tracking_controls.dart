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

  bool get active => ModalRoute.of(context)?.isCurrent == true;
  bool get expired => issue == TrackIssue.stale;
  bool get blocked => busy || expired;
  bool get reloadOnConflict => true;
  GlobalKey? get conflictSummary => null;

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
      if (mounted) {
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
