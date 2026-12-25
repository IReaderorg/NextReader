part of 'app_strings.dart';

extension AutoShareStrings on AppStrings {
  String get autoShareSetting =>
      _text('autoShare.setting', 'Allow sharing after save');
  String get autoShareSettingHint => _text(
    'autoShare.settingHint',
    'Enter a contributor name to make this option available. You must approve each chapter separately. Queued translations stay private.',
  );
  String get autoShareChapter =>
      _text('autoShare.chapter', 'Publish this chapter publicly after saving');
  String get autoShareAiOnly =>
      _text('autoShare.aiOnly', 'Only offer sharing for AI translations');
  String get autoSharePublishing =>
      _text('autoShare.publishing', 'Translation saved. Publishing…');
  String get autoShareUncertain => _text(
    'autoShare.uncertain',
    'Your translation is saved. Publication could not be confirmed. Check the community before sharing again.',
  );
  String get autoShareDisclosure => _text(
    'autoShare.disclosure',
    'Choosing Translate will publish the new translation without a second review. The server also receives a fingerprint of the original text and file sizes.',
  );
  String autoShareAs(String name) =>
      _text('autoShare.as', 'Contributor: {0}', [name]);
}
