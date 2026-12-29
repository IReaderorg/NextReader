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
  String get aboutReleases => _text('aboutExtra.releases', 'GitHub releases');
  String get aboutReleasesDetail => _text(
    'aboutExtra.releasesDetail',
    'View release notes and available downloads on GitHub.',
  );
  String get aboutProject => _text('aboutExtra.project', 'Omnira on GitHub');
  String get aboutStarProject =>
      _text('aboutExtra.starProject', 'Star Omnira on GitHub');
  String get aboutStarHint => _text(
    'aboutExtra.starHint',
    'Enjoying Omnira? Support the project with a star on GitHub.',
  );
  String get aboutIssues =>
      _text('aboutExtra.issues', 'Report an issue on GitHub');
}
