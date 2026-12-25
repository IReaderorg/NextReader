part of 'app_strings.dart';

extension ReadingBreakStrings on AppStrings {
  String get readingBreakTitle =>
      _text('readingBreak.title', 'Reading break reminder');
  String get readingBreakEnable =>
      _text('readingBreak.enable', 'Enable reminders');
  String get readingBreakHint => _text(
    'readingBreak.hint',
    'Get a reminder to rest your eyes while reading.',
  );
  String get readingBreakInterval =>
      _text('readingBreak.interval', 'Reminder interval');
  String readingBreakMinutes(int value) =>
      _text('readingBreak.minutes', '{0} minutes', [formatNumber(value)]);
  String get readingBreakActive => _text(
    'readingBreak.active',
    'Only time spent in the open reader counts toward the next reminder.',
  );
  String get readingBreakPrompt =>
      _text('readingBreak.prompt', 'Time for a break');
  String readingBreakElapsed(int value) => _text(
    'readingBreak.elapsed',
    'You’ve been reading for {0} minutes.',
    [formatNumber(value)],
  );
  String get readingBreakRest =>
      _text('readingBreak.rest', 'Stretch a little and rest your eyes.');
  String readingBreakCountdown(int value) => _text(
    'readingBreak.countdown',
    'Continuing in {0} s',
    [formatNumber(value)],
  );
  String get readingBreakTake => _text('readingBreak.take', 'Take a break');
  String get readingBreakSnooze => _text('readingBreak.snooze', 'Snooze');
  String get readingBreakLater =>
      _text('readingBreak.later', 'Snooze reminder');
  String get readingBreakAgain =>
      _text('readingBreak.again', 'Remind me again in');
  String get readingBreakPaused =>
      _text('readingBreak.paused', 'Reading paused');
}
