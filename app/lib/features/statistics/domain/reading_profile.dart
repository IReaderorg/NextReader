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
  int? xpReward,
});

typedef FavoriteGenre = ({String genre, int bookCount});

typedef ReadingLevelProgress = ({
  int level,
  int hours,
  int targetHours,
  int buddyLevel,
  int experience,
  int targetXp,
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
  List<FavoriteGenre>? favoriteGenreCounts,
  ReadingLevelProgress? readingLevel,
  int? currentlyReading,
  int averageDailySeconds,
  int averageSessionSeconds,
  int unlockedBadges,
  List<ReadingBadge> badges,
});
