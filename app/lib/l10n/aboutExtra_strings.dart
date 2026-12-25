part of 'app_strings.dart';

extension AboutExtraStrings on AppStrings {
  String get aboutCannotOpen => _text(
    'aboutExtra.cannotOpen',
    'Could not open this link. You can copy it instead.',
  );
  String get aboutExternal =>
      _text('aboutExtra.external', 'Open this external link?');
  String get aboutInvite =>
      _text('aboutExtra.invite', 'View the IReader Discord invite');
  String aboutBuildTime(String time) =>
      _text('aboutExtra.buildTime', 'Build time: {0}', [time]);
  String get aboutReleases => _text('aboutExtra.releases', 'Check for updates');
  String get aboutReleasesDetail => _text(
    'aboutExtra.releasesDetail',
    'Compare your version with NextReader releases on GitHub.',
  );
  String get aboutProject =>
      _text('aboutExtra.project', 'NextReader on GitHub');
  String get aboutIssues =>
      _text('aboutExtra.issues', 'Report an issue on GitHub');
}
