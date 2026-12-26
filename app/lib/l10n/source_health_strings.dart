part of 'app_strings.dart';

extension SourceHealthStrings on AppStrings {
  String get sourceRoleExtractorOnly =>
      _text('sourceHealth.extractorOnly', 'Extractor only');
  String get sourceRoleWithExtractor =>
      _text('sourceHealth.withExtractor', 'Source and extractor');
  String get sourceRoleMetadataOnly =>
      _text('sourceHealth.metadataOnly', 'Metadata only');
  String get sourceHealth =>
      _text('sourceHealth.title', 'Source health');
  String get sourceHealthHint =>
      _text('sourceHealth.hint', 'Based on this device’s activity in the last 24 hours.');
  String get sourceHealthEmpty =>
      _text('sourceHealth.empty', 'No recent activity recorded.');
  String get sourceHealthFailed =>
      _text('sourceHealth.failed', 'Couldn’t load recent source activity.');
  String get sourceHealthHealthy =>
      _text('sourceHealth.healthy', 'Healthy');
  String get sourceHealthDegraded =>
      _text('sourceHealth.degraded', 'Degraded');
  String get sourceHealthAuth =>
      _text('sourceHealth.auth', 'Sign-in required');
  String get sourceHealthVerify =>
      _text('sourceHealth.verify', 'Verification required');
  String get sourceHealthLimited =>
      _text('sourceHealth.limited', 'Rate limited');
  String get sourceHealthOutdated =>
      _text('sourceHealth.outdated', 'Outdated');
  String get sourceHealthUnavailable =>
      _text('sourceHealth.unavailable', 'Unavailable');
  String get sourceHealthDeprecated =>
      _text('sourceHealth.deprecated', 'Deprecated');
  String get sourceHealthIncompatible =>
      _text('sourceHealth.incompatible', 'Incompatible');
  String get sourceHealthListings =>
      _text('sourceHealth.listings', 'Listings');
  String get sourceHealthBookList =>
      _text('sourceHealth.bookList', 'Book list');
  String get sourceHealthContent =>
      _text('sourceHealth.content', 'Chapter content');
  String get sourceHealthFiltered =>
      _text('sourceHealth.filtered', 'Filtered results');
  String get sourceHealthPlayback =>
      _text('sourceHealth.playback', 'Open player');
  String get sourceHealthDiscovery =>
      _text('sourceHealth.discovery', 'Discovery');
  String get sourceHealthCatalog =>
      _text('sourceHealth.catalog', 'Catalog');
  String get sourceHealthImages =>
      _text('sourceHealth.images', 'Images');
  String sourceHealthStats(int v0, int v1, int v2) =>
      _text('sourceHealth.stats', 'Requests · {0}    Failures · {1}    Last response · {2} ms', [formatNumber(v0), formatNumber(v1), formatNumber(v2)]);
  String get sourceHealthResolve =>
      _text('sourceHealth.resolve', 'Media and page lookup');
  String get sourceHealthStream =>
      _text('sourceHealth.stream', 'Stream access');
}
