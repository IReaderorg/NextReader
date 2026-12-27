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
      insights: _readingInsights(
        result.insights,
        result.journey,
        result.days.length,
      ),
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

  ReadingInsights? _readingInsights(
    wire.ReadingInsights? row,
    wire.ReadingJourney? journey,
    int dayCount,
  ) {
    if (row == null) return null;
    final progress = row.readingLevel;
    final genres = row.favoriteGenreCounts;
    final order = row.badgeOrder;
    final points = row.badgeXp;
    final awards = <int, int?>{};
    if (order != null || points != null) {
      if (order == null ||
          points == null ||
          order.length != points.length ||
          order.length > row.badges.length) {
        throw const FormatException('statistics.invalid');
      }
      for (var i = 0; i < order.length; i++) {
        final index = order[i];
        if (index < 0 ||
            index >= row.badges.length ||
            awards.containsKey(index)) {
          throw const FormatException('statistics.invalid');
        }
        awards[index] = points[i];
      }
    } else {
      // Older snapshots include the order and points on individual badges.
      final inline =
          row.badges.indexed.where((e) => e.$2.buddyOrder != null).toList()
            ..sort((a, b) => a.$2.buddyOrder!.compareTo(b.$2.buddyOrder!));
      for (final (index, badge) in inline) {
        awards[index] = badge.xpReward;
      }
    }
    final badges = [
      for (final entry in awards.entries) (row.badges[entry.key], entry.value),
      for (final (index, badge) in row.badges.indexed)
        if (!awards.containsKey(index)) (badge, badge.xpReward),
    ];
    final achievements = List<ReadingBadge>.unmodifiable(
      badges.map((pair) {
        final (badge, reward) = pair;
        return (
          id: badge.id,
          unit: BadgeUnit.values.byName(badge.unit.name),
          current: badge.current,
          target: badge.target,
          unlocked: badge.unlocked,
          xpReward: reward,
        );
      }),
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
      badges: achievements,
      journey: _readingJourney(journey, achievements, dayCount),
    );
  }

  ReadingJourney? _readingJourney(
    wire.ReadingJourney? row,
    List<ReadingBadge> badges,
    int dayCount,
  ) {
    if (row == null) return null;
    final byId = {for (final badge in badges) badge.id: badge};
    final accessories = <String, ReadingBadge>{};
    for (final item in row.accessories) {
      final badge = byId[item.badgeId];
      if (badge == null ||
          badge.unlocked != item.unlocked ||
          accessories.containsKey(item.key)) {
        throw const FormatException('statistics.invalid');
      }
      accessories[item.key] = badge;
    }
    if (row.months.isEmpty || row.months.length > 6) {
      throw const FormatException('statistics.invalid');
    }
    var end = dayCount;
    final months = <ReadingMonth>[];
    for (final month in row.months) {
      if (month.firstIndex < 0 ||
          month.dayCount < 1 ||
          month.dayCount > 31 ||
          month.firstIndex + month.dayCount != end) {
        throw const FormatException('statistics.invalid');
      }
      end = month.firstIndex;
      months.add((
        firstIndex: month.firstIndex,
        dayCount: month.dayCount,
        activeDays: month.activeDays,
        seconds: month.seconds,
        listeningSeconds: month.listeningSeconds,
        chapters: month.chapters,
        books: month.books,
      ));
    }
    ReadingChallenge challenge(wire.ReadingChallenge item) =>
        (days: item.days, target: item.target, achieved: item.achieved);
    return (
      weekly: challenge(row.weekly),
      monthly: challenge(row.monthly),
      bestDay: row.bestDay,
      bestDaySeconds: row.bestDaySeconds,
      longestSessionSeconds: row.longestSessionSeconds,
      months: List<ReadingMonth>.unmodifiable(months),
      accessories: Map<String, ReadingBadge>.unmodifiable(accessories),
    );
  }
}
