part of 'app_strings.dart';

extension LibraryCareStrings on AppStrings {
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
