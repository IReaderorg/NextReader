/// Locale-independent values computed from the same local statistics snapshot.
enum ReadingRank {
  apprentice,
  pageSeeker,
  chapterScholar,
  libraryArchivist,
  grandChronicler,
}

enum ReadingPrompt {
  start,
  continueStreak,
  minutesLeft,
  goalReached,
  goalStreak,
}

enum BadgeUnit { chapter, day, minute, word, book, quote, session }

typedef ReadingBadge = ({
  String id,
  BadgeUnit unit,
  int current,
  int target,
  bool unlocked,
});

typedef ReadingInsights = ({
  int level,
  ReadingRank rank,
  int xp,
  int levelCurrent,
  int levelTarget,
  ReadingPrompt buddy,
  int remainingMinutes,
  int visualSeconds,
  int listeningSeconds,
  int visualPercent,
  int listeningPercent,
  List<String> favoriteGenres,
  int? currentlyReading,
  int averageDailySeconds,
  int averageSessionSeconds,
  int unlockedBadges,
  List<ReadingBadge> badges,
});
