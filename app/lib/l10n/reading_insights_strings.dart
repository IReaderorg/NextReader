part of 'app_strings.dart';

extension ReadingInsightsStrings on AppStrings {
  String get readingLevelDetails => _text(
    'readingInsights.levelDetails',
    'Level details',
  );
  String readingLevelHours(int hours, int target) => _text(
    'readingInsights.hoursProgress',
    '{0} of {1} h in this level',
    [formatNumber(hours), formatNumber(target)],
  );
  String readingLocalExperience(int experience, int target) => _text(
    'readingInsights.localExperience',
    '{0} of {1} XP',
    [formatNumber(experience), formatNumber(target)],
  );
  String readingBuddyLevel(int level) => _text(
    'readingInsights.buddyLevel',
    'Reading Buddy · Level {0}',
    [formatNumber(level)],
  );
  String get readingLocalExperienceHint => _text(
    'readingInsights.experienceHint',
    'Reading time sets your reader level. Your buddy earns 5 XP per chapter, 25 XP per finished book and a bonus for each achievement. XP is calculated from your current local records.',
  );
  String get readingClassicRank => _text(
    'readingInsights.classicRank',
    'Omnira rank',
  );
  String get insightResetDetail => _text(
    'readingInsights.resetDetail',
    'This clears recorded sessions, totals and streaks. Your books and reading goals stay in place.',
  );
  String get insightResetFailed => _text(
    'readingInsights.resetFailed',
    'Could not reset statistics. Try again.',
  );
  String get insightUnavailable =>
      _text('readingInsights.unavailable', 'Reading statistics unavailable');
  String get insightLoadFailed => _text(
    'readingInsights.loadFailed',
    'Could not load your reading history on this device.',
  );
  String get insightBadges => _text('readingInsights.badges', 'Reading badges');
  String get insightMoreUnlocked =>
      _text('readingInsights.moreUnlocked', 'More unlocked badges');
  String insightBadgeReward(int reward) =>
      _text('readingInsights.badgeReward', '+{0} XP', [formatNumber(reward)]);
  String insightBadgeRewardLabel(int reward) => _text(
    'readingInsights.badgeRewardLabel',
    'Reward · {0} XP',
    [formatNumber(reward)],
  );
  String insightFavoriteGenre(String genre, int count) => _text(
    'readingInsights.favoriteGenre',
    '{0} · Book count {1}',
    ['\u2068$genre\u2069', formatNumber(count)],
  );
  String insightBadgeCount(int current, int target) => _text(
    'readingInsights.badgeCount',
    '{0} / {1}',
    [formatNumber(current), formatNumber(target)],
  );
  String get insightFirstChapter =>
      _text('readingInsights.firstChapter', 'First Chapter');
  String get insightFirstChapterHint =>
      _text('readingInsights.firstChapterHint', 'Finish your first chapter');
  String get insightPageTurner =>
      _text('readingInsights.pageTurner', 'Page Turner');
  String insightPageTurnerHint(int target) => _text(
    'readingInsights.pageTurnerHint',
    'Complete {0} chapters',
    [formatNumber(target)],
  );
  String get insightNovelDevotee =>
      _text('readingInsights.novelDevotee', 'Novel Devotee');
  String get insightStreak3 =>
      _text('readingInsights.streak3', 'Streak Starter');
  String insightStreak3Hint(int target) => _text(
    'readingInsights.streak3Hint',
    'Read {0} days in a row',
    [formatNumber(target)],
  );
  String get insightStreak7 => _text('readingInsights.streak7', 'Weekly Habit');
  String insightStreak7Hint(int target) => _text(
    'readingInsights.streak7Hint',
    'Reach a {0}-day reading streak',
    [formatNumber(target)],
  );
  String get insightHourReader =>
      _text('readingInsights.hourReader', 'First Hour');
  String insightHourReaderHint(int target) => _text(
    'readingInsights.hourReaderHint',
    'Spend {0} minutes reading',
    [formatNumber(target)],
  );
  String get insightDeepDiver =>
      _text('readingInsights.deepDiver', 'Deep Diver');
  String get insightDeepDiverHint =>
      _text('readingInsights.deepDiverHint', 'Spend 10 hours reading');
  String get insightAudioExplorer =>
      _text('readingInsights.audioExplorer', 'Audio Explorer');
  String insightAudioExplorerHint(int target) => _text(
    'readingInsights.audioExplorerHint',
    'Listen for {0} minutes with TTS',
    [formatNumber(target)],
  );
  String get insightWordsmith =>
      _text('readingInsights.wordsmith', 'Wordsmith');
  String insightWordsmithHint(int target) => _text(
    'readingInsights.wordsmithHint',
    'Read {0} words',
    [formatNumber(target)],
  );
  String insightChaptersProgress(int current, int target) => _text(
    'readingInsights.chaptersProgress',
    '{0}/{1} ch',
    [formatNumber(current), formatNumber(target)],
  );
  String insightDaysProgress(int current, int target) => _text(
    'readingInsights.daysProgress',
    '{0}/{1} d',
    [formatNumber(current), formatNumber(target)],
  );
  String insightMinutesProgress(int current, int target) => _text(
    'readingInsights.minutesProgress',
    '{0}/{1} m',
    [formatNumber(current), formatNumber(target)],
  );
  String insightWordsProgress(int current, int target) => _text(
    'readingInsights.wordsProgress',
    '{0}/{1} w',
    [formatNumber(current), formatNumber(target)],
  );
  String get insightUnlocked => _text('readingInsights.unlocked', 'Unlocked');
  String get insightLocked => _text('readingInsights.locked', 'Locked');
  String get insightApprentice =>
      _text('readingInsights.apprentice', 'Apprentice Reader');
  String get insightPageSeeker =>
      _text('readingInsights.pageSeeker', 'Page Seeker');
  String get insightChapterScholar =>
      _text('readingInsights.chapterScholar', 'Chapter Scholar');
  String get insightLibraryArchivist =>
      _text('readingInsights.libraryArchivist', 'Library Archivist');
  String get insightGrandChronicler =>
      _text('readingInsights.grandChronicler', 'Grand Chronicler');
  String insightLevel(int level, String rank) => _text(
    'readingInsights.level',
    'Level {0} · {1}',
    [formatNumber(level), rank],
  );
  String insightXp(int xp, int unlocked, int total) => _text(
    'readingInsights.xp',
    '{0} XP · {1}/{2} badges',
    [formatNumber(xp), formatNumber(unlocked), formatNumber(total)],
  );
  String get insightShare =>
      _text('readingInsights.share', 'Share reading profile');
  String get insightCopied =>
      _text('readingInsights.copied', 'Reading profile copied.');
  String get insightBuddyStart => _text(
    'readingInsights.buddyStart',
    'Reading Buddy: Ready for a new chapter? Open any book to start building your reading streak.',
  );
  String get insightBuddyReached => _text(
    'readingInsights.buddyReached',
    'Reading Buddy: Daily goal reached! Great momentum today.',
  );
  String insightBuddyLeft(int remaining, int goal) => _text(
    'readingInsights.buddyLeft',
    'Reading Buddy: Nice start today. You have {0} min left to reach your {1} min daily goal.',
    [formatNumber(remaining), formatNumber(goal)],
  );
  String insightBuddyStreak(int count) => _plural(
    'readingInsights.buddyStreak',
    count,
    const {
      'one':
          'Reading Buddy: {0}-day streak active! You hit today’s reading goal.',
      'other':
          'Reading Buddy: {0}-day streak active! You hit today’s reading goal.',
    },
  );
  String insightBuddyKeep(int count) =>
      _plural('readingInsights.buddyKeep', count, const {
        'one': 'Reading Buddy: Keep your {0}-day streak alive with a short chapter today.',
        'other': 'Reading Buddy: Keep your {0}-day streak alive with a short chapter today.',
      });
  String get insightMix =>
      _text('readingInsights.mix', 'Reading & listening mix');
  String insightReadingMix(int percent, String duration) => _text(
    'readingInsights.readingMix',
    'Reading {0}% ({1})',
    [formatNumber(percent), duration],
  );
  String insightListeningMix(int percent, String duration) => _text(
    'readingInsights.listeningMix',
    'Listening {0}% ({1})',
    [formatNumber(percent), duration],
  );
  String insightAverage(String duration) =>
      _text('readingInsights.average', 'Avg/active day: {0}', [duration]);
  String insightShareSummary({
    required int level,
    required String rank,
    required int xp,
    required int unlocked,
    required int total,
    required int chapters,
    required int books,
    required String duration,
    required String streak,
  }) => _text(
    'readingInsights.shareSummary',
    'Omnira Profile · Level {0} {1}\nXP: {2} · Badges: {3}/{4}\nChapters read: {5} · Books: {6}\nTotal reading time: {7} · Current streak: {8}',
    [
      formatNumber(level),
      rank,
      formatNumber(xp),
      formatNumber(unlocked),
      formatNumber(total),
      formatNumber(chapters),
      formatNumber(books),
      duration,
      streak,
    ],
  );
  String get insightEarlier => _text('readingInsights.earlier', 'Earlier days');
  String get insightLater => _text('readingInsights.later', 'Later days');
  String insightActivityDate(String date, String duration) =>
      _text('readingInsights.activityDate', '{0}, {1}', [date, duration]);
  String insightActivityTotal(
    String total,
    String listening,
    String chapters,
  ) => _text(
    'readingInsights.activityTotal',
    '{0} total · {1} listening · {2}',
    [total, listening, chapters],
  );
  String get insightNoActivity =>
      _text('readingInsights.noActivity', 'No activity');
  String get insightNoSessions =>
      _text('readingInsights.noSessions', 'No sessions yet');
  String get insightActiveDays =>
      _text('readingInsights.activeDays', 'Active days');
  String get insightListening =>
      _text('readingInsights.listening', 'Listening');
  String get insightSessions => _text('readingInsights.sessions', 'Sessions');
  String get insightPerSession =>
      _text('readingInsights.perSession', 'Per session');
  String get insightPerDay => _text('readingInsights.perDay', 'Per active day');
  String get insightNoDate => _text('readingInsights.noDate', '—');
  String get insightEditGoals =>
      _text('readingInsights.editGoals', 'Edit goals');
  String insightGoalStatus(String current, String target) =>
      _text('readingInsights.goalStatus', '{0} / {1}', [current, target]);
  String get insightGoalHint => _text(
    'readingInsights.goalHint',
    'Set each goal in minutes. Leave it blank or enter zero to turn it off. Weeks start on Monday.',
  );
  String insightGoalInvalid(int minimum, int maximum) => _text(
    'readingInsights.goalInvalid',
    'Enter a whole number from {0} to {1}.',
    [formatNumber(minimum), formatNumber(maximum)],
  );
  String get insightGoalsFailed => _text(
    'readingInsights.goalsFailed',
    'Could not save your goals. Try again.',
  );
  String insightSeconds(int seconds) =>
      _text('readingInsights.seconds', '{0}s', [formatNumber(seconds)]);
  String insightMinutes(int minutes) =>
      _text('readingInsights.minutes', '{0}m', [formatNumber(minutes)]);
  String insightHours(int hours) =>
      _text('readingInsights.hours', '{0}h', [formatNumber(hours)]);
  String insightHoursMinutes(int hours, int minutes) => _text(
    'readingInsights.hoursMinutes',
    '{0}h {1}m',
    [formatNumber(hours), formatNumber(minutes)],
  );
  String insightDays(int count) => _plural(
    'readingInsights.days',
    count,
    const {'one': '{0} day', 'other': '{0} days'},
  );

  String insightDuration(int seconds, {bool profile = false}) {
    if (!profile && seconds < 60) return insightSeconds(seconds);
    final minutes = seconds ~/ 60;
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    if (hours == 0) return insightMinutes(rest);
    if (!profile && rest == 0) return insightHours(hours);
    return insightHoursMinutes(hours, rest);
  }
}
