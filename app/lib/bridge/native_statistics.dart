part of 'native_library.dart';

mixin _NativeStatistics
    implements
        StatisticsRepository,
        ReviewedReadingGoals,
        DetailedReadingStats {
  Future<String> get _db;

  @override
  Future<bool> recordReading(ReadingSession session) async => api.recordReading(
    db: await _db,
    session: wire.ReadingSession(
      sessionId: session.sessionId,
      localHour: session.localHour,
      bookId: session.bookId,
      index: session.index,
      day: session.day,
      elapsedMs: session.elapsedMs,
      progress: session.progress,
      listening: session.listening,
    ),
  );

  wire.ReadingGoals _goals(ReadingGoals value) => wire.ReadingGoals(
    dailyMinutes: value.dailyMinutes,
    weeklyMinutes: value.weeklyMinutes,
    monthlyMinutes: value.monthlyMinutes,
  );

  @override
  Future<void> setReadingGoals(ReadingGoals goals) async =>
      api.setReadingGoals(db: await _db, goals: _goals(goals));

  @override
  Future<bool> replaceReadingGoals(
    ReadingGoals expected,
    ReadingGoals goals,
  ) async => api.replaceReadingGoals(
    db: await _db,
    expected: _goals(expected),
    goals: _goals(goals),
  );

  @override
  Future<List<ReadingHour>?> readingHours(int day) async {
    final Future<List<wire.ReadingHour>?> request = api.readingHours(
      db: await _db,
      day: day,
    );
    final hours = await request;
    return hours
        ?.map(
          (row) => (
            localHour: row.localHour,
            sessions: row.sessions,
            readingMs: row.readingMs,
            listeningMs: row.listeningMs,
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<ReadingResetPlan?> reviewReset() async {
    final Future<wire.ReadingResetPlan?> request = api.reviewReadingReset(
      db: await _db,
    );
    final plan = await request;
    if (plan == null) return null;
    return (
      sessions: plan.sessions,
      activeDays: plan.activeDays,
      seconds: plan.seconds,
      revision: plan.revision,
    );
  }

  @override
  Future<bool> applyReset(String revision) async =>
      api.applyReadingReset(db: await _db, revision: revision);

  @override
  Future<void> clearReadingStatistics() async =>
      api.clearReadingStatistics(db: await _db);
  @override
  Future<ReadingStatistics> readingStatistics(int today) async {
    final result = await api.readingStatistics(db: await _db, today: today);
    return (
      today: result.today,
      totalSeconds: result.totalSeconds,
      listeningSeconds: result.listeningSeconds,
      todaySeconds: result.todaySeconds,
      weekSeconds: result.weekSeconds,
      monthSeconds: result.monthSeconds,
      chapters: result.chapters,
      books: result.books,
      words: result.words,
      wordsPerMinute: result.wordsPerMinute,
      sessions: result.sessions,
      activeDays: result.activeDays,
      currentStreak: result.currentStreak,
      longestStreak: result.longestStreak,
      lastDay: result.lastDay,
      insights: _readingInsights(result.insights),
      goals: (
        dailyMinutes: result.goals.dailyMinutes,
        weeklyMinutes: result.goals.weeklyMinutes,
        monthlyMinutes: result.goals.monthlyMinutes,
      ),
      days: [
        for (final d in result.days)
          (
            day: d.day,
            seconds: d.seconds,
            listeningSeconds: d.listeningSeconds,
            chapters: d.chapters,
            books: d.books,
            sessions: d.sessions,
          ),
      ],
    );
  }

  ReadingInsights? _readingInsights(wire.ReadingInsights? row) {
    if (row == null) return null;
    final progress = row.readingLevel;
    final genres = row.favoriteGenreCounts;
    // Keep older snapshots and the bonus badges in their original order.
    final ordered = row.badges.where((b) => b.buddyOrder != null).toList()
      ..sort((a, b) => a.buddyOrder!.compareTo(b.buddyOrder!));
    final badges = ordered.followedBy(
      row.badges.where((b) => b.buddyOrder == null),
    );
    return (
      level: row.level,
      rank: ReadingRank.values.byName(row.rank.name),
      xp: row.xp,
      levelCurrent: row.levelCurrent,
      levelTarget: row.levelTarget,
      buddy: ReadingPrompt.values.byName(row.buddy.name),
      remainingMinutes: row.remainingMinutes,
      visualSeconds: row.visualSeconds,
      listeningSeconds: row.listeningSeconds,
      visualPercent: row.visualPercent,
      listeningPercent: row.listeningPercent,
      favoriteGenres: row.favoriteGenres ?? const <String>[],
      favoriteGenreCounts: genres == null
          ? null
          : List<FavoriteGenre>.unmodifiable(
              genres.map((g) => (genre: g.genre, bookCount: g.bookCount)),
            ),
      readingLevel: progress == null
          ? null
          : (
              level: progress.level,
              hours: progress.hours,
              targetHours: progress.targetHours,
              buddyLevel: progress.buddyLevel,
              experience: progress.experience,
              targetXp: progress.targetXp,
            ),
      currentlyReading: row.currentlyReading,
      averageDailySeconds: row.averageDailySeconds,
      averageSessionSeconds: row.averageSessionSeconds,
      unlockedBadges: row.unlockedBadges,
      badges: List<ReadingBadge>.unmodifiable(
        badges.map(
          (badge) => (
            id: badge.id,
            unit: BadgeUnit.values.byName(badge.unit.name),
            current: badge.current,
            target: badge.target,
            unlocked: badge.unlocked,
            xpReward: badge.xpReward,
          ),
        ),
      ),
    );
  }
}
