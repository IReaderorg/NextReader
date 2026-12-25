part of 'app_strings.dart';

extension SecurityExtraStrings on AppStrings {
  String get securityAdultSetup => _text(
    'securityExtra.adultSetup',
    'Set up App Lock first, then enable authentication for 18+ sources.',
  );
  String get securityGuideTitle =>
      _text('securityExtra.guideTitle', 'Security guide');
  String get securityGuideSummary => _text(
    'securityExtra.guideSummary',
    'Protect your library on a shared device',
  );
  String get securityGuideLock => _text(
    'securityExtra.guideLock',
    'Use a unique PIN or password. Choose immediate locking on shared devices. Keep exported backups somewhere private.',
  );
  String get securityGuideCapture => _text(
    'securityExtra.guideCapture',
    'Secure Screen limits screenshots and recordings on supported devices. It cannot stop someone photographing the screen.',
  );
  String get securityGuideArtwork => _text(
    'securityExtra.guideArtwork',
    'Hide Content masks covers. Titles stay visible. Tap one cover to reveal it until you leave the app.',
  );
  String get securityGuideAdult => _text(
    'securityExtra.guideAdult',
    'The 18+ lock applies to sources marked as adult. It locks again in the background. Books already in your library remain accessible.',
  );
}
