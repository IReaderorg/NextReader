part of 'app_strings.dart';

extension SourceDependencyStrings on AppStrings {
  String get sourceDependencyReview => _text(
    'sourceDependency.review',
    'Approve each new or updated package and the sites it can access. The packages install together.',
  );
  String get sourceDependencyIndividual => _text(
    'sourceDependency.individual',
    'Review updates with required packages one at a time.',
  );
  String get sourceDependencyReuse => _text(
    'sourceDependency.reuse',
    'Use the installed version with its existing permissions',
  );
  String get sourceDependencyRequiredBy => _text(
    'sourceDependency.requiredBy',
    'Required by',
  );
  String sourceDependencyMinimum(int minimum) => _text(
    'sourceDependency.minimum',
    'Requires version {0} or later',
    [formatNumber(minimum)],
  );
  String sourceDependencyRange(int minimum, int maximum) => _text(
    'sourceDependency.range',
    'Requires version {0} through {1}',
    [formatNumber(minimum), formatNumber(maximum)],
  );
  String get sourceDependencySites => _text(
    'sourceDependency.sites',
    'Site access',
  );
  String get sourceDependencyCovers => _text(
    'sourceDependency.covers',
    'Cover image access',
  );
  String get sourceDependencyOffline => _text(
    'sourceDependency.offline',
    'No site access requested',
  );
  String sourceDependencyApprove(String id) => _text(
    'sourceDependency.approve',
    'Approve {0} and its permissions',
    [id],
  );
  String get sourceDependencyRepository => _text(
    'sourceDependency.repository',
    'A package with this ID is already installed from another location.',
  );
  String sourceDependencyDisabled(String name) => _text(
    'sourceDependency.disabled',
    'Enable {0} before installing these packages.',
    [name],
  );
}
