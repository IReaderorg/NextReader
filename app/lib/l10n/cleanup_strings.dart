part of 'app_strings.dart';

extension CleanupStrings on AppStrings {
  String get cleanupPresets => _text('cleanup.presets', 'Cleanup presets');
  String get cleanupHint => _text(
    'cleanup.hint',
    'Choose a pattern to edit. It will hide matching lines when you save the filter.',
  );
  String get cleanupNavigation =>
      _text('cleanup.navigation', 'Chapter navigation links');
  String get cleanupPromotion =>
      _text('cleanup.promotion', 'Promotions and invitations');
  String get cleanupWatermark =>
      _text('cleanup.watermark', 'Watermarks and translator credits');
  String get cleanupBrackets =>
      _text('cleanup.brackets', 'Lines enclosed in brackets');
  String get cleanupReplace =>
      _text('cleanup.replace', 'Replace this pattern?');
  String get cleanupReplaceHint => _text(
    'cleanup.replaceHint',
    'This will replace the text in the pattern field. You can still edit it before saving.',
  );
  String get cleanupPreview => _text('cleanup.preview', 'Preview rule');
  String get cleanupSample => _text('cleanup.sample', 'Sample text');
  String get cleanupPrivate => _text(
    'cleanup.private',
    'Only this rule runs on the sample. Nothing is saved or sent to a translation provider.',
  );
  String get cleanupRegex => _text(
    'cleanup.regex',
    'Match within each line. Matches must contain text. The replacement is plain text.',
  );
  String get cleanupEmpty =>
      _text('cleanup.empty', 'All sample text would be removed.');
  String get cleanupUnchanged =>
      _text('cleanup.unchanged', 'No change to the sample.');
  String get cleanupBooks => _text('cleanup.books', 'Choose a book');
  String cleanupCount(String v0) =>
      _text('cleanup.count', 'Entries · {0}', [v0]);
}
