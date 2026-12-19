part of 'app_strings.dart';

extension SourceComparisonStrings on AppStrings {
  String get comparisonTryLater => _text(
    'sourceComparison.tryLater',
    'Check your connection and try again.',
  );
  String get comparisonTitle =>
      _text('sourceComparison.title', 'Compare sources');
  String get comparisonAction => _text('sourceComparison.action', 'Compare');
  String get comparisonQuery =>
      _text('sourceComparison.query', 'Search by title');
  String comparisonCurrent(int count) => _text(
    'sourceComparison.current',
    'Current copy · {0}',
    [appHomeChapters(count)],
  );
  String get comparisonSearching =>
      _text('sourceComparison.searching', 'Searching enabled sources…');
  String comparisonProgress(int done, int total) => _text(
    'sourceComparison.progress',
    'Checked {0} of {1} sources…',
    [formatNumber(done), formatNumber(total)],
  );
  String get comparisonEmpty =>
      _text('sourceComparison.empty', 'No sources installed');
  String get comparisonInstall => _text(
    'sourceComparison.install',
    'Install or enable a searchable source in Sources to compare chapter counts.',
  );
  String get comparisonNoMatches =>
      _text('sourceComparison.noMatches', 'No matching titles found');
  String get comparisonEdit => _text(
    'sourceComparison.edit',
    'Try a shorter title or a different spelling.',
  );
  String get comparisonUnavailable =>
      _text('sourceComparison.unavailable', 'Unavailable sources');
  String get comparisonRetry => _text('sourceComparison.retry', 'Search again');
  String get comparisonSame => _text('sourceComparison.same', 'Same count');
  String comparisonMore(int count) =>
      _text('sourceComparison.more', '+{0}', [appHomeChapters(count)]);
  String comparisonFewer(int count) =>
      _text('sourceComparison.fewer', '−{0}', [appHomeChapters(count)]);
  String get comparisonCurrentSource =>
      _text('sourceComparison.currentSource', 'Current source');
  String comparisonLatest(int count, String title) => _text(
    'sourceComparison.latest',
    '{0} · Latest chapter “{1}”',
    [appHomeChapters(count), title],
  );
  String get comparisonCountFailed =>
      _text('sourceComparison.countFailed', 'Could not load the chapter list.');
  String get comparisonFailed =>
      _text('sourceComparison.failed', 'Could not compare sources.');
  String get comparisonInvalid => _text(
    'sourceComparison.invalid',
    'Check the title and selected sources, then try again.',
  );
  String get comparisonBusy => _text(
    'sourceComparison.busy',
    'Another comparison is still running. Try again shortly.',
  );
  String get comparisonChanged => _text(
    'sourceComparison.changed',
    'The comparison has expired or your sources changed. Search again to refresh the results.',
  );
}
