part of 'app_strings.dart';

extension LibraryCareStrings on AppStrings {
  String get subtitleReviewCost => _text(
    'libraryCare.subtitleReviewCost',
    'The provider may charge for each batch of subtitle text, including retries.',
  );

  String get subtitleReviewSettings => _text(
    'libraryCare.subtitleReviewSettings',
    'Change engine or languages',
  );

  String get libraryCarePreviousModels => _text(
    'libraryCare.libraryCarePreviousModels',
    'Showing the previous model list.',
  );

  String get libraryCareEngine => _text(
    'libraryCare.libraryCareEngine',
    'Translation engine',
  );

  String get libraryCareServer => _text(
    'libraryCare.libraryCareServer',
    'Translation server',
  );

  String get libraryCareStopFailed => _text(
    'libraryCare.libraryCareStopFailed',
    'Could not confirm that sharing stopped. Try again or wait for the code to expire.',
  );

  String get libraryCareForgetPeer => _text(
    'libraryCare.libraryCareForgetPeer',
    'Remove this saved address? This does not revoke a code already shared.',
  );

  String get libraryCareProjectDraft => _text(
    'libraryCare.libraryCareProjectDraft',
    'Save or discard your project edits before changing connections.',
  );

  String get profileReviewChanges => _text(
    'libraryCare.profileReviewChanges',
    'Review profile changes',
  );

  String get profileFieldVisibility => _text(
    'libraryCare.profileFieldVisibility',
    'Changed profile fields may be public. Only share details you want others to see.',
  );

  String get profileActivityEmpty => _text(
    'libraryCare.profileActivityEmpty',
    'No recent activity.',
  );

  String get libraryCareKeyCleared => _text(
    'libraryCare.libraryCareKeyCleared',
    'The address changed. Enter the key for this project.',
  );

  String get libraryCareScheduleReview => _text(
    'libraryCare.libraryCareScheduleReview',
    'Schedule settings changed. Review them again before starting backups.',
  );

  String libraryCareScheduleInterval(int hours) => _text(
    'libraryCare.libraryCareScheduleInterval',
    'Backup interval in hours: {0}',
    [formatNumber(hours)],
  );

  String get libraryCareStopFailed => _text(
    'libraryCare.libraryCareStopFailed',
    'Could not confirm that sharing stopped. Try again or wait for the code to expire.',
  );

  String get libraryCareForgetPeer => _text(
    'libraryCare.libraryCareForgetPeer',
    'Remove this saved address? This does not revoke a code already shared.',
  );

  String get libraryCareProjectDraft => _text(
    'libraryCare.libraryCareProjectDraft',
    'Save or discard your project edits before changing connections.',
  );

  String get profileReviewChanges => _text(
    'libraryCare.profileReviewChanges',
    'Review profile changes',
  );

  String get profileFieldVisibility => _text(
    'libraryCare.profileFieldVisibility',
    'Changed profile fields may be public. Only share details you want others to see.',
  );

  String get profileActivityEmpty => _text(
    'libraryCare.profileActivityEmpty',
    'No recent activity.',
  );

  String get libraryCareKeyCleared => _text(
    'libraryCare.libraryCareKeyCleared',
    'The address changed. Enter the key for this project.',
  );

  String get libraryCareScheduleReview => _text(
    'libraryCare.libraryCareScheduleReview',
    'Schedule settings changed. Review them again before starting backups.',
  );

  String libraryCareScheduleInterval(int hours) => _text(
    'libraryCare.libraryCareScheduleInterval',
    'Backup interval in hours: {0}',
    [formatNumber(hours)],
  );

  String quoteResultsShown(int count) => _text(
    'libraryCare.quoteResultsShown',
    'Quotes shown: {0}',
    [formatNumber(count)],
  );

  String get quoteCompactList => _text(
    'libraryCare.quoteCompactList',
    'Compact list',
  );

  String get quoteCardGallery => _text(
    'libraryCare.quoteCardGallery',
    'Card gallery',
  );

  String get libraryCareUseLocalChapter => _text(
    'libraryCare.libraryCareUseLocalChapter',
    'Use local chapter',
  );

  String get libraryCareUseRemoteChapter => _text(
    'libraryCare.libraryCareUseRemoteChapter',
    'Use tracker chapter',
  );

  String get libraryCareGoalsChanged => _text(
    'libraryCare.libraryCareGoalsChanged',
    'Saved goals changed. Review your edits before saving again.',
  );

  String libraryCareUseGoal(int minutes) => _text(
    'libraryCare.libraryCareUseGoal',
    'Use saved value ({0} min)',
    [formatNumber(minutes)],
  );

  String get libraryCareCopyProfile => _text(
    'libraryCare.libraryCareCopyProfile',
    'Copy reading profile',
  );

  String get libraryCareLastSnapshot => _text(
    'libraryCare.libraryCareLastSnapshot',
    'Refresh failed. Showing the last loaded statistics.',
  );

  String get discordPublicApproval => _text(
    'libraryCare.discordPublicApproval',
    'I approve sharing this post publicly on Discord.',
  );

  String libraryCareOptional(String selected, String total) => _text(
    'libraryCare.optional',
    'Optional sections selected: {0} of {1}',
    [selected, total],
  );

  String libraryCareNotices(String count) =>
      _text('libraryCare.notices', 'Restore details ({0})', [count]);
}
