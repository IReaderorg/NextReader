part of 'app_strings.dart';

extension EditionSwitchStrings on AppStrings {
  String editionSwitchConsent(String v0) => _text(
    'editionSwitch.consent',
    'Ask {0} for this edition’s chapter list? You’ll review the matches before changing providers. This source can contact the following sites.',
    [v0],
  );
  String get editionSwitchReview =>
      _text('editionSwitch.review', 'Review chapters');
}
