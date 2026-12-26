part of 'app_strings.dart';

extension SourceDiscoverStrings on AppStrings {
  String get sourceDiscover => _text('sourceDiscover.title', 'Discover');
  String get sourceDiscoverSections =>
      _text('sourceDiscover.sections', 'Explore sections');
  String get sourceDiscoverQuick =>
      _text('sourceDiscover.quick', 'Quick search');
  String get sourceDiscoverSuggest =>
      _text('sourceDiscover.suggest', 'Get suggestions');
  String get sourceDiscoverSuggestions =>
      _text('sourceDiscover.suggestions', 'Suggestions');
  String get sourceDiscoverInclude =>
      _text('sourceDiscover.include', 'Include');
  String get sourceDiscoverExclude =>
      _text('sourceDiscover.exclude', 'Exclude');
  String get sourceDiscoverIgnore => _text('sourceDiscover.ignore', 'Ignore');
  String get sourceDiscoverEdition =>
      _text('sourceDiscover.edition', 'Preferred edition');
  String get sourceDiscoverRelated =>
      _text('sourceDiscover.related', 'Related works');
  String get sourceDiscoverActions =>
      _text('sourceDiscover.actions', 'Source actions');
  String get sourceDiscoverLink => _text('sourceDiscover.link', 'Open a link');
  String get sourceDiscoverHint => _text(
    'sourceDiscover.hint',
    'Choose a section or submit a search to request results from this source.',
  );
  String get sourceDiscoverEmpty =>
      _text('sourceDiscover.empty', 'No results for this selection.');
  String get sourceDiscoverInvalid => _text(
    'sourceDiscover.invalid',
    'Check the search or filters and try again.',
  );
  String get sourceDiscoverVariant =>
      _text('sourceDiscover.variant', 'Chapter variant');
  String get sourceDiscoverId => _text('sourceDiscover.id', 'External ID');
  String get sourceDiscoverIdHint => _text(
    'sourceDiscover.idHint',
    'Enter a service and identifier, such as isbn:9780141439518.',
  );
  String get sourceDiscoverLinkHint => _text(
    'sourceDiscover.linkHint',
    'Use a public HTTPS link on this source without a query or fragment.',
  );
  String get sourceDiscoverFacets => _text(
    'sourceDiscover.facets',
    'Choose up to 32 filters to include or exclude.',
  );
  String get sourceDiscoverMore => _text('sourceDiscover.more', 'Next results');
  String get sourceDiscoverPrevious =>
      _text('sourceDiscover.previous', 'Previous results');
  String get sourceDiscoverMapping => _text(
    'sourceDiscover.mapping',
    'This source no longer offers the selected chapter.',
  );
  String get sourceDiscoverSelected =>
      _text('sourceDiscover.selected', 'Open selected chapter');
}
