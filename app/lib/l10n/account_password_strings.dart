part of 'app_strings.dart';

extension AccountPasswordStrings on AppStrings {
  String get accountPasswordChange =>
      _text('accountPassword.change', 'Change password');
  String accountPasswordPrompt(String v0) => _text(
    'accountPassword.prompt',
    'Update the Supabase password for {0}.',
    [v0],
  );
  String get accountPasswordCurrent =>
      _text('accountPassword.current', 'Current password');
  String get accountPasswordNext =>
      _text('accountPassword.next', 'New password');
  String get accountPasswordChanged =>
      _text('accountPassword.changed', 'Your password was changed.');
  String get accountPasswordDifferent =>
      _text('accountPassword.different', 'Choose a different password.');
}
