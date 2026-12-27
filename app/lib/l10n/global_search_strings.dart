part of 'app_strings.dart';

extension GlobalSearchStrings on AppStrings {
  String get globalSearch =>
      _text('globalSearch.title', 'Search library and sources');
  String get globalSearchOnline =>
      _text('globalSearch.online', 'Search online');
  String get globalSearchHint => _text(
    'globalSearch.hint',
    'Search your library offline. To search online, choose which sources receive your search.',
  );
  String get globalSearchConsent => _text(
    'globalSearch.consent',
    'Send this search to the selected sources?',
  );
  String get globalSearchPrivate => _text(
    'globalSearch.private',
    'In incognito mode, this search only looks for books in your library.',
  );
  String get globalSearchChanged => _text(
    'globalSearch.changed',
    'Source access changed. Choose your sources again.',
  );
  String get globalSearchStop =>
      _text('globalSearch.stop', 'Stop online search');
}
