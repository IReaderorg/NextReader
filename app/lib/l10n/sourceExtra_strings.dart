part of 'app_strings.dart';

extension SourceExtraStrings on AppStrings {
  String get sourceTechnicalDetails =>
      _text('sourceExtra.technicalDetails', 'Technical details');
  String get sourceReportBroken =>
      _text('sourceExtra.reportBroken', 'Report as broken');
  String get sourceReportBrokenHint => _text(
    'sourceExtra.reportBrokenHint',
    'Open NextReader issues on GitHub. Nothing is posted or copied automatically.',
  );
  String get sourceOver99 => _text('sourceExtra.over99', '99+');
  String get sourceBrowseSettings =>
      _text('sourceExtra.browseSettings', 'Browse settings');
  String get sourceMigrateFrom =>
      _text('sourceExtra.migrateFrom', 'Migrate from source');
}
