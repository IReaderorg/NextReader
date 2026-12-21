part of 'app_strings.dart';

extension SimilarTitlesStrings on AppStrings {
  String get similarTitle =>
      _text('similarTitles.title', 'Similar titles');
  String get similarSettings =>
      _text('similarTitles.settings', 'Similar titles (experimental)');
  String get similarShow =>
      _text('similarTitles.show', 'Show similar titles');
  String get similarLocalHint =>
      _text('similarTitles.localHint', 'Suggest books from your library without contacting sources.');
  String get similarExplore =>
      _text('similarTitles.explore', 'Only in Explore');
  String get similarExploreHint =>
      _text('similarTitles.exploreHint', 'Show suggestions only on details opened from Explore or Search.');
  String get similarSource =>
      _text('similarTitles.source', 'Similar titles source');
  String get similarSame =>
      _text('similarTitles.same', 'Same source only');
  String get similarOther =>
      _text('similarTitles.other', 'Other sources');
  String get similarAll =>
      _text('similarTitles.all', 'All sources');
  String get similarMode =>
      _text('similarTitles.mode', 'Match mode');
  String get similarName =>
      _text('similarTitles.name', 'Similar by name');
  String get similarGenre =>
      _text('similarTitles.genre', 'Shared genres');
  String get similarCategory =>
      _text('similarTitles.category', 'Shared library categories');
  String get similarLimit =>
      _text('similarTitles.limit', 'Maximum number of similar titles');
  String get similarSaveFirst =>
      _text('similarTitles.saveFirst', 'Add this book to a library category to see related titles.');
  String get similarNoGenre =>
      _text('similarTitles.noGenre', 'No genre information is available for this book.');
}
