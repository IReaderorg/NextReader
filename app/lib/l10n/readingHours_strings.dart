part of 'app_strings.dart';

extension ReadingHoursStrings on AppStrings {
  String get readingHoursTitle =>
      _text('readingHours.title', 'Activity by start hour');
  String get readingHoursHint => _text(
    'readingHours.hint',
    'Each session counts in full under the local hour it started, even if it continued into later hours.',
  );
  String get readingHoursUnavailable => _text(
    'readingHours.unavailable',
    'This version of the library can’t show activity by hour.',
  );
  String get readingHoursUnknown =>
      _text('readingHours.unknown', 'Start hour unknown');
  String readingHoursSessions(int count) => _plural(
    'readingHours.sessions',
    count,
    const {'one': '{0} session', 'other': '{0} sessions'},
  );

  String _hoursDuration(int seconds) {
    final rest = seconds % 60;
    final duration = ReadingInsightsStrings(this).insightDuration(seconds);
    if (seconds < 60 || rest == 0) return duration;
    return _text('readingHours.duration', '{0} {1}', [
      duration,
      ReadingInsightsStrings(this).insightSeconds(rest),
    ]);
  }

  String _hoursTime(int ms) => ms > 0 && ms < Duration.millisecondsPerSecond
      ? _text('readingHours.brief', 'under a second')
      : _hoursDuration(ms ~/ Duration.millisecondsPerSecond);

  String readingHoursTimes(int readingMs, int listeningMs) => _text(
    'readingHours.times',
    'Reading {0} · Listening {1}',
    [_hoursTime(readingMs), _hoursTime(listeningMs)],
  );

  String readingHoursResetReview(int sessions, int days, int seconds) => _text(
    'readingHours.resetReview',
    'Sessions · {0}\nActive days · {1}\nTotal time · {2}\n\n{3}',
    [
      formatNumber(sessions),
      formatNumber(days),
      _hoursDuration(seconds),
      ReadingInsightsStrings(this).insightResetDetail,
    ],
  );
  String get readingHoursResetChanged => _text(
    'readingHours.resetChanged',
    'Your activity changed. Nothing was cleared. Review the latest totals before resetting.',
  );
}
