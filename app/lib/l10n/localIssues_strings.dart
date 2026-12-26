part of 'app_strings.dart';

extension LocalIssueStrings on AppStrings {
  String get localIssuesTitle =>
      _text('localIssues.title', 'Local issue counts');
  String get localIssuesHint => _text(
    'localIssues.hint',
    'Count app errors and memory warnings in this profile. Some crashes go undetected. Exits caused by the operating system are excluded.',
  );
  String get localIssuesPrivacy => _text(
    'localIssues.privacy',
    'Only totals are stored in this profile. No messages, stack traces, times, identifiers or site addresses are recorded. Nothing is uploaded.',
  );
  String get localIssuesFramework =>
      _text('localIssues.framework', 'UI framework errors');
  String get localIssuesAsync =>
      _text('localIssues.async', 'Uncaught asynchronous errors');
  String get localIssuesMemory =>
      _text('localIssues.memory', 'Memory warnings');
  String get localIssuesEnable =>
      _text('localIssues.enable', 'Enable local issue counts?');
  String get localIssuesDisable =>
      _text('localIssues.disable', 'Stop counting and clear all issue counts?');
  String get localIssuesClear =>
      _text('localIssues.clear', 'Reset issue counts');
  String get localIssuesClearHint => _text(
    'localIssues.clearHint',
    'Reset all three counts to zero? Counting will stay on.',
  );
  String get localIssuesInclude =>
      _text('localIssues.include', 'Include issue counts in this report');
  String get localIssuesUnavailable => _text(
    'localIssues.unavailable',
    'Local issue counts are unavailable. Refresh to try again.',
  );
  String get localIssuesStale => _text(
    'localIssues.stale',
    'The counts or settings changed. Review the latest values and try again.',
  );
}
