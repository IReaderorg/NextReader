part of 'tracking_page.dart';

extension _TrackerText on Tracker {
  String get display => switch (this) {
    Tracker.aniList => 'AniList',
    Tracker.myAnimeList => 'MyAnimeList',
    Tracker.kitsu => 'Kitsu',
    Tracker.mangaUpdates => 'MangaUpdates',
    Tracker.myNovelList => 'MyNovelList',
  };
  bool get browser => this == Tracker.aniList || this == Tracker.myAnimeList;
}

extension _StatusText on ReadingStatus {
  String label(BuildContext context) => switch (this) {
    ReadingStatus.reading => context.l10n.reading,
    ReadingStatus.complete => context.l10n.completed,
    ReadingStatus.hold => 'On hold',
    ReadingStatus.dropped => 'Dropped',
    ReadingStatus.planned => 'Plan to read',
    ReadingStatus.repeating => 'Rereading',
  };
}

String _message(TrackIssue issue) => switch (issue) {
  TrackIssue.unavailable =>
    'Unable to reach this service. Check your connection and try again.',
  TrackIssue.credentials =>
    'Authorization failed. Check your access token or sign in again.',
  TrackIssue.busy =>
    'The service is handling too many requests. Try again later.',
  TrackIssue.rejected => 'Check the values and try again. This service could not accept the request.',
  TrackIssue.invalidResponse => 'The service returned an unexpected response. Review your list before retrying.',
  TrackIssue.storage =>
    'Private storage is unavailable. Unlock your device and try again.',
  TrackIssue.stale => 'This action has expired. Reopen tracking to continue.',
  TrackIssue.conflict => 'The entry changed. Refresh it and review the latest details before sending.',
};

Future<bool> _confirm(
  BuildContext context,
  String title,
  String detail,
  String action,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Text(detail),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

/// All tracker editors use the same scroll area, submission guard, and
/// deliberately generic errors. Never display a transport exception.
abstract class _TrackerSheet<T extends StatefulWidget> extends State<T> {
  bool busy = false;
  TrackIssue? issue;

  Future<void> run(
    Future<void> Function() operation, {
    bool close = false,
  }) async {
    if (busy || !mounted) return;
    setState(() {
      busy = true;
      issue = null;
    });
    try {
      await operation();
      if (mounted && close && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, true);
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => issue = error is TrackIssue ? error : TrackIssue.unavailable,
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget panel(String title, List<Widget> fields) {
    final theme = Theme.of(context);
    return ListView(
      shrinkWrap: true,
      padding: Space.sheet,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        Text(title, style: theme.textTheme.titleLarge),
        for (final child in fields) ...[
          const SizedBox(height: Space.lg),
          child,
        ],
        if (busy)
          const Padding(
            padding: EdgeInsets.only(top: Space.lg),
            child: LinearProgressIndicator(),
          ),
        if (issue case final error?)
          Padding(
            padding: const EdgeInsets.only(top: Space.md),
            child: Semantics(
              liveRegion: true,
              child: Text(
                _message(error),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
          ),
      ],
    );
  }
}
