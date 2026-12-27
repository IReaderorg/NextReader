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

typedef ReadingChallenge = ({int days, int target, bool achieved});

/// A range of days in the same statistics snapshot, newest month first.
typedef ReadingMonth = ({
  int firstIndex,
  int dayCount,
  int activeDays,
  int seconds,
  int listeningSeconds,
  int chapters,
  int books,
});

/// No independent award history. Entries refer to the current earned badges.
typedef ReadingJourney = ({
  ReadingChallenge weekly,
  ReadingChallenge monthly,
  int? bestDay,
  int bestDaySeconds,
  int longestSessionSeconds,
  List<ReadingMonth> months,
  Map<String, ReadingBadge> accessories,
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
  ReadingJourney? journey,
});
