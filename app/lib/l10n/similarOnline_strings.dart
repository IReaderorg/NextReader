part of 'app_strings.dart';

extension SimilarOnlineStrings on AppStrings {
  String get similarOnline =>
      _text('similarOnline.online', 'Search sources for similar titles');
  String get similarOnlineHint => _text(
    'similarOnline.onlineHint',
    'Choose a title or keyword. Search sends only the selected text as a query to each source below, once. The addresses shown are the sites each source can contact.',
  );
  String get similarOnlineFailed => _text(
    'similarOnline.onlineFailed',
    'Could not load suggestions. Your library suggestions are still available.',
  );
  String get similarOnlineEmpty => _text(
    'similarOnline.onlineEmpty',
    'No eligible search sources or keywords for this title.',
  );
  String similarOnlineStatus(int count, int failed) => _text(
    'similarOnline.onlineStatus',
    'Similar titles: {0} · Failed sources: {1}',
    [count, failed],
  );
}
