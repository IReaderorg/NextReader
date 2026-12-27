part of 'app_strings.dart';

extension ReadingJourneyStrings on AppStrings {
  String get journeyTitle => _text('readingJourney.title', 'Reading journey');
  String get journeySummary => _text(
    'readingJourney.summary',
    'Challenges, personal records and monthly summaries',
  );
  String get journeyChallenges =>
      _text('readingJourney.challenges', 'Reading challenges');
  String get journeyAnyDay => _text(
    'readingJourney.anyDay',
    'Each day you read or listen counts. Weeks start on Monday.',
  );
  String journeyGoalDay(String duration) => _text(
    'readingJourney.goalDay',
    'Days count when you reach your daily goal of {0}. Weeks start on Monday.',
    [duration],
  );
  String get journeyRecords =>
      _text('readingJourney.records', 'Personal records');
  String journeyBestDay(String date) =>
      _text('readingJourney.bestDay', 'Best day · {0}', [date]);
  String get journeyLongestSession =>
      _text('readingJourney.longestSession', 'Longest session');
  String get journeyMonths =>
      _text('readingJourney.months', 'Monthly summaries');
  String get journeyCalendar =>
      _text('readingJourney.calendar', 'Reading calendar');
  String get journeyHeatHint => _text(
    'readingJourney.heatHint',
    'Longer bars show more time reading or listening. Select a date for its total.',
  );
  String get journeyMira => _text('readingJourney.mira', 'Mira');
  String journeyWearing(String accessory) =>
      _text('readingJourney.wearing', 'Mira · {0}', [accessory]);
  String get journeyAccessories =>
      _text('readingJourney.accessories', 'Dress Mira');
  String get journeyNone => _text('readingJourney.none', 'No accessory');
  String get journeySpectacles => _text('readingJourney.spectacles', 'Glasses');
  String get journeyScarf => _text('readingJourney.scarf', 'Scarf');
  String get journeyCrown => _text('readingJourney.crown', 'Crown');
}
