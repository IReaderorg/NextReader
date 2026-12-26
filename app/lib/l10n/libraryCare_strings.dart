part of 'app_strings.dart';

extension LibraryCareStrings on AppStrings {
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
