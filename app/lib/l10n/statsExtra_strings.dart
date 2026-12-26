part of 'app_strings.dart';

extension StatsExtraStrings on AppStrings {
  String statsQuotePreview(String text) =>
      _text('statsExtra.quotePreview', '“{0}”', [text]);
  String get statsMyQuotes => _text('statsExtra.statsMyQuotes', 'My Quotes');
  String get statsTapQuote =>
      _text('statsExtra.statsTapQuote', 'Tap to edit quote');
  String get statsQuote => _text('statsExtra.statsQuote', 'Quote');
  String get statsBook => _text('statsExtra.statsBook', 'Book');
  String statsByAuthor(String value) =>
      _text('statsExtra.statsByAuthor', 'by {0}', [value]);
  String statsDraftQuote(String first, String second) =>
      _text('statsExtra.statsDraftQuote', '“{0}”\n— {1}', [first, second]);
  String statsClassicStyle(String value) =>
      _text('statsExtra.statsClassicStyle', 'Classic · {0}', [value]);
  String get quoteSunset => _text('statsExtra.quoteSunset', 'Sunset');
  String get quoteLavender => _text('statsExtra.quoteLavender', 'Lavender');
  String get quoteMinimalLight =>
      _text('statsExtra.quoteMinimalLight', 'Minimal Light');
  String get quoteMinimalDark =>
      _text('statsExtra.quoteMinimalDark', 'Minimal Dark');
  String get quoteBookCover => _text('statsExtra.quoteBookCover', 'Book Cover');
  String get quoteAurora => _text('statsExtra.quoteAurora', 'Aurora Borealis');
  String get quoteCyberpunk => _text('statsExtra.quoteCyberpunk', 'Cyberpunk');
  String get quoteRoseGold => _text('statsExtra.quoteRoseGold', 'Rose Gold');
  String get quoteCosmicPurple =>
      _text('statsExtra.quoteCosmicPurple', 'Cosmic Purple');
  String get statsShareDiscord =>
      _text('statsExtra.shareDiscord', 'Share to Discord');
  String get statsDiscordCardHint => _text(
    'statsExtra.discordCardHint',
    'Review the destination before sending this card and its attribution.',
  );
  String get statsFavoriteGenres =>
      _text('statsExtra.favoriteGenres', 'Favorite genres');
  String get statsCurrentlyReading =>
      _text('statsExtra.currentlyReading', 'Currently reading');
  String get statsTotalTime =>
      _text('statsExtra.totalTime', 'Total reading time');
  String get statsShareUnavailable => _text(
    'statsExtra.shareUnavailable',
    'Sharing is unavailable. You can still copy the text.',
  );
  String get statsSaveExport =>
      _text('statsExtra.saveExport', 'Save and export');
  String get statsFirstBook => _text('statsExtra.firstBook', 'Bookworm Begins');
  String get statsFirstBookHint =>
      _text('statsExtra.firstBookHint', 'Finish your first book');
  String get statsMonthly => _text('statsExtra.monthly', 'Monthly Master');
  String get statsAvid => _text('statsExtra.avid', 'Avid Reader');
  String get statsLover => _text('statsExtra.lover', 'Book Lover');
  String get statsRegular => _text('statsExtra.regular', 'Library Regular');
  String get statsBibliophile => _text('statsExtra.bibliophile', 'Bibliophile');
  String statsFinishBooks(int target) => _text(
    'statsExtra.finishBooks',
    'Finish {0} books',
    [formatNumber(target)],
  );
  String get statsNight => _text('statsExtra.night', 'Night Owl');
  String get statsNightHint =>
      _text('statsExtra.nightHint', 'Start reading between midnight and 3 AM');
  String get statsEarly => _text('statsExtra.early', 'Early Bird');
  String get statsEarlyHint =>
      _text('statsExtra.earlyHint', 'Start reading between 3 AM and 6 AM');
  String get statsMarathon => _text('statsExtra.marathon', 'Marathon Reader');
  String get statsMarathonHint =>
      _text('statsExtra.marathonHint', 'Read for two hours in one session');
  String get statsCollector => _text('statsExtra.collector', 'Quote Collector');
  String get statsCollectorHint =>
      _text('statsExtra.collectorHint', 'Save 10 quotes');
  String statsProgress(int current, int target) => _text(
    'statsExtra.progress',
    '{0} / {1}',
    [formatNumber(current), formatNumber(target)],
  );
  String get statsNext => _text('statsExtra.next', 'Next to unlock');
  String get statsExtra => _text('statsExtra.extra', 'More milestones');
  String get statsRemove =>
      _text('statsExtra.remove', 'Remove this saved quote card?');
  String statsQuoteTooLong(int limit) => _text(
    'statsExtra.statsQuoteTooLong',
    'Shorten this field to {0} characters or fewer.',
    ['$limit'],
  );
}
