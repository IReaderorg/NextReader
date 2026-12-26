part of 'tracking_page.dart';

const _progressLimit = 25;

typedef _ProgressReport = ({
  int confirmed,
  int total,
  TrackIssue? issue,
  String? unconfirmed,
});

class _ProgressApproval extends StatelessWidget {
  const _ProgressApproval(this.account, this.items, this.eligible);

  final TrackerInfo account;
  final List<TrackerProgressItem> items;
  final int eligible;

  String _reason(AppStrings s, TrackerProgressState state) => switch (state) {
    TrackerProgressState.missing => s.trackingExtraMissing,
    TrackerProgressState.inactive => s.trackingExtraInactive,
    TrackerProgressState.notAhead => s.trackingExtraNotAhead,
    TrackerProgressState.beyondTotal => s.trackingExtraBeyondTotal,
    TrackerProgressState.shared => s.trackingExtraShared,
    TrackerProgressState.ready => s.trackerSend,
  };

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final style = Theme.of(context).textTheme;
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.all(Space.lg),
      title: Text(s.trackingExtraReviewProgress),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            s.trackerAccount(account.name, account.tracker.display(s)),
            style: style.titleMedium,
          ),
          if (account.host case final host? when host.isNotEmpty)
            Text(host, textDirection: TextDirection.ltr),
          const SizedBox(height: Space.md),
          Text(s.trackingExtraEligible(eligible, items.length)),
          Text(s.trackingExtraProgressHint),
          for (final item in items) ...[
            const Divider(),
            Text(item.book.title, style: style.titleSmall),
            Text(s.trackerAccount(item.title.title, item.title.details(s))),
            if (item.state == TrackerProgressState.ready)
              Text(
                s.trackingExtraAdvance(
                  item.previous!.chapter,
                  item.book.chapter,
                ),
              )
            else ...[
              if (item.previous case final previous?)
                Text(
                  s.trackerAccount(
                    s.libraryCareTrackerLastKnown,
                    previous.label(s),
                  ),
                ),
              Text(
                s.trackerLocalProgress(
                  item.book.chapter,
                  item.book.chapterCount,
                ),
              ),
              Text(_reason(s, item.state), style: style.labelLarge),
            ],
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(eligible == 0 ? s.done : s.cancel),
        ),
        if (eligible > 0)
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(s.trackerSend),
          ),
      ],
    );
  }
}

String _progressSummary(AppStrings s, _ProgressReport result) => [
  if (result.total != 0)
    s.trackingExtraConfirmed(result.confirmed, result.total),
  if (result.issue case final issue?)
    result.total == 0 && issue == TrackIssue.unavailable
        ? s.trackingExtraUpgrade
        : _message(s, issue),
  if (result.unconfirmed case final title?)
    s.trackingExtraUnconfirmed(title)
  else if (result.confirmed < result.total)
    s.trackingExtraStopped,
].join('\n');
