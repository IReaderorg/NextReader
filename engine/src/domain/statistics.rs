//! Session checkpoints use elapsed foreground time from a monotonic clock.
//! A day is a local civil date counted from 1970-01-01, independent of DST.

mod insights;
mod journey;

pub(crate) const MIN_SESSION_MS: u32 = 5_000;
pub(crate) const COMPLETION_THRESHOLD: f64 = 0.8;
pub(crate) const MAX_SESSION_MS: u32 = 25 * 60 * 60 * 1000;
const DAYS_SHOWN: u32 = 365;

#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReadingSession {
    /// Reuse this ID only within one chapter, date and reading mode.
    pub session_id: String,
    /// Local start hour only. Historical checkpoints do not carry a clock time.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub local_hour: Option<u32>,
    pub book_id: u32,
    pub index: u32,
    pub day: u32,
    pub elapsed_ms: u32,
    pub progress: f64,
    pub listening: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReadingGoals {
    /// A zero target disables that goal.
    pub daily_minutes: u32,
    pub weekly_minutes: u32,
    pub monthly_minutes: u32,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReadingDay {
    pub day: u32,
    pub seconds: u32,
    pub listening_seconds: u32,
    pub chapters: u32,
    pub books: u32,
    pub sessions: u32,
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReadingHour {
    /// Older sessions retain an unknown start hour.
    pub local_hour: Option<u32>,
    pub sessions: u32,
    pub reading_ms: u32,
    pub listening_ms: u32,
}

/// Complete scope of a reset, including sessions outside the displayed period.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReadingResetPlan {
    pub sessions: u32,
    pub active_days: u32,
    /// A valid archive can span more than u32::MAX seconds.
    pub seconds: i64,
    pub revision: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReadingStatistics {
    pub today: u32,
    pub total_seconds: u32,
    pub listening_seconds: u32,
    pub today_seconds: u32,
    pub week_seconds: u32,
    pub month_seconds: u32,
    pub chapters: u32,
    pub books: u32,
    pub words: u32,
    pub words_per_minute: u32,
    pub sessions: u32,
    pub active_days: u32,
    pub current_streak: u32,
    pub longest_streak: u32,
    pub last_day: Option<u32>,
    pub goals: ReadingGoals,
    /// The last 365 civil days, oldest first, including days without activity.
    pub days: Vec<ReadingDay>,
    /// Optional on older wire snapshots. Recomputed after each summary, never stored.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub insights: Option<ReadingInsights>,
    /// Only present on the full local dashboard. No independent reward ledger.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub journey: Option<ReadingJourney>,
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReadingJourney {
    pub weekly: ReadingChallenge,
    pub monthly: ReadingChallenge,
    pub best_day: Option<u32>,
    pub best_day_seconds: u32,
    pub longest_session_seconds: u32,
    /// Current month first. Each range refers to the same snapshot's days.
    pub months: Vec<ReadingMonth>,
    pub accessories: Vec<ReadingAccessory>,
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReadingChallenge {
    pub days: u32,
    pub target: u32,
    pub achieved: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReadingMonth {
    pub first_index: u32,
    pub day_count: u32,
    pub active_days: u32,
    pub seconds: u32,
    pub listening_seconds: u32,
    pub chapters: u32,
    pub books: u32,
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReadingAccessory {
    pub key: String,
    pub badge_id: String,
    pub unlocked: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ReadingRank {
    Apprentice,
    PageSeeker,
    ChapterScholar,
    LibraryArchivist,
    GrandChronicler,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ReadingPrompt {
    Start,
    ContinueStreak,
    MinutesLeft,
    GoalReached,
    GoalStreak,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BadgeUnit {
    Chapter,
    Day,
    Minute,
    Word,
    Book,
    Quote,
    Session,
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReadingBadge {
    /// Stable v1 identifier, independent of translated names and descriptions.
    pub id: String,
    pub unit: BadgeUnit,
    pub current: u32,
    pub target: u32,
    pub unlocked: bool,
    /// An older snapshot can carry its award inline instead of on the profile.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub xp_reward: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub buddy_order: Option<u32>,
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GenreCount {
    pub genre: String,
    pub book_count: u32,
}

/// Offline projection of sessions and current achievements. The reading
/// tier follows elapsed time. Buddy XP has a separate, increasing target.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReadingLevelProgress {
    pub level: u32,
    pub hours: u32,
    pub target_hours: u32,
    pub buddy_level: u32,
    pub experience: u32,
    pub target_xp: u32,
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReadingInsights {
    pub level: u32,
    pub rank: ReadingRank,
    /// Ten points per chapter can exceed u32 even when library counters fit.
    pub xp: i64,
    pub level_current: u32,
    pub level_target: u32,
    pub buddy: ReadingPrompt,
    pub remaining_minutes: u32,
    pub visual_seconds: u32,
    pub listening_seconds: u32,
    pub visual_percent: u32,
    pub listening_percent: u32,
    pub average_daily_seconds: u32,
    pub average_session_seconds: u32,
    pub unlocked_badges: u32,
    pub badges: Vec<ReadingBadge>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub favorite_genres: Option<Vec<String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub favorite_genre_counts: Option<Vec<GenreCount>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reading_level: Option<ReadingLevelProgress>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub currently_reading: Option<u32>,
    /// Indices into the stable badge list, in Reading Buddy display order.
    /// Each index has one XP value at the same offset in badge_xp.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub badge_order: Option<Vec<u32>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub badge_xp: Option<Vec<u32>>,
}

/// Repository output, grouped in ascending day order.
pub struct DayTotals {
    pub day: u32,
    pub elapsed_ms: u64,
    pub longest_session_ms: u32,
    pub night_owl: bool,
    pub early_bird: bool,
    pub listening_ms: u64,
    pub chapters: u32,
    pub books: u32,
    pub words: u64,
    pub sessions: u32,
}

#[derive(Default)]
pub struct ReadingMilestones {
    pub longest_session_minutes: u32,
    pub night_owl: bool,
    pub early_bird: bool,
    pub quotes: u32,
    pub favorite_genres: Vec<String>,
    pub favorite_genre_counts: Option<Vec<GenreCount>>,
    pub currently_reading: u32,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct CloudReadingTotals {
    pub total_minutes: u32,
    pub chapters: u32,
    pub books: u32,
    pub streak: u32,
    pub longest_streak: u32,
    pub level: u32,
    pub xp: i64,
}

pub struct ReadingSnapshot {
    pub milestones: ReadingMilestones,
    pub goals: ReadingGoals,
    pub month_start: u32,
    pub activity: Vec<DayTotals>,
    pub cloud: CloudReadingTotals,
}

pub trait StatisticsRepository {
    fn checkpoint(&mut self, session: &ReadingSession) -> Result<bool, String>;
    fn snapshot(&mut self, today: u32) -> Result<ReadingSnapshot, String>;
    fn set_goals(&mut self, goals: &ReadingGoals) -> Result<(), String>;
    /// Compare and write atomically. Older repositories must not silently
    /// downgrade a reviewed change to an unconditional write.
    fn replace_goals(
        &mut self,
        _expected: &ReadingGoals,
        _goals: &ReadingGoals,
    ) -> Result<bool, String> {
        Err("statistics.goals.unsupported".into())
    }
    fn reset_sessions(&mut self) -> Result<(), String>;
}

pub(crate) fn check_day(day: u32) -> Result<(), String> {
    if day > 2_932_896 {
        return Err("Unsupported reading date.".into());
    }
    Ok(())
}

pub(crate) fn validate_session(
    id: &str,
    index: u32,
    day: u32,
    elapsed_ms: u32,
) -> Result<(), String> {
    check_day(day)?;
    if !(16..=96).contains(&id.len())
        || !id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
        || index >= 100_000
        || elapsed_ms > MAX_SESSION_MS
    {
        return Err("Invalid reading session.".into());
    }
    Ok(())
}

pub(crate) fn validate_goals(goals: &ReadingGoals) -> Result<(), String> {
    if goals.daily_minutes > 1440
        || goals.weekly_minutes > 7 * 1440
        || goals.monthly_minutes > 31 * 1440
    {
        return Err("Choose a minute target within the selected period.".into());
    }
    Ok(())
}

pub fn save_reading_goals(
    repo: &mut impl StatisticsRepository,
    goals: ReadingGoals,
) -> Result<(), String> {
    validate_goals(&goals)?;
    repo.set_goals(&goals)
}

/// Return false if the goals changed since the editor opened.
pub fn replace_reading_goals(
    repo: &mut impl StatisticsRepository,
    expected: ReadingGoals,
    goals: ReadingGoals,
) -> Result<bool, String> {
    validate_goals(&expected)?;
    validate_goals(&goals)?;
    repo.replace_goals(&expected, &goals)
}

pub fn record_reading(
    repo: &mut impl StatisticsRepository,
    session: ReadingSession,
) -> Result<bool, String> {
    validate_session(
        &session.session_id,
        session.index,
        session.day,
        session.elapsed_ms,
    )?;
    if session.local_hour.is_some_and(|hour| hour >= 24) {
        return Err("Invalid local reading hour.".into());
    }
    if session.book_id == 0 || !(0.0..=1.0).contains(&session.progress) {
        return Err("Invalid book or reading progress.".into());
    }
    if session.elapsed_ms < MIN_SESSION_MS {
        return Ok(false);
    }
    repo.checkpoint(&session)
}

pub(crate) fn completed_words(text: &str, progress: f64) -> u32 {
    let count = text.split_whitespace().count();
    (count as f64 * progress).floor() as u32
}

/// Reset the reading log while preserving the library and chosen goals.
pub fn reset_reading_statistics(repo: &mut impl StatisticsRepository) -> Result<(), String> {
    repo.reset_sessions()
}

fn count(value: u64) -> Result<u32, String> {
    value
        .try_into()
        .map_err(|_| "Reading totals are too large to display.".into())
}

pub fn reading_statistics(
    repo: &mut impl StatisticsRepository,
    today: u32,
) -> Result<ReadingStatistics, String> {
    check_day(today)?;
    from_snapshot(repo.snapshot(today)?, today, true)
}

pub(crate) fn from_snapshot(
    snapshot: ReadingSnapshot,
    today: u32,
    with_insights: bool,
) -> Result<ReadingStatistics, String> {
    let week_start = today.saturating_sub((today + 3) % 7);
    let start = today.saturating_sub(DAYS_SHOWN - 1);
    let mut result = ReadingStatistics {
        today,
        goals: snapshot.goals,
        days: if with_insights {
            (start..=today)
                .map(|day| ReadingDay {
                    day,
                    ..Default::default()
                })
                .collect()
        } else {
            Vec::new()
        },
        ..Default::default()
    };
    let (mut elapsed, mut listening, mut week, mut month, mut words) =
        (0u64, 0u64, 0u64, 0u64, 0u64);
    let mut milestones = snapshot.milestones;
    let mut journey = with_insights
        .then(|| journey::Progress::new(today, start, week_start, result.goals.daily_minutes))
        .transpose()?;
    for row in snapshot.activity {
        let day = row.day;
        if day > today {
            continue;
        }
        if result.last_day.is_some_and(|last| last >= day) {
            return Err("Invalid reading day order.".into());
        }
        if let Some(progress) = &mut journey {
            progress.record(&row);
        }
        milestones.night_owl |= row.night_owl;
        milestones.early_bird |= row.early_bird;
        milestones.longest_session_minutes = milestones
            .longest_session_minutes
            .max(row.longest_session_ms / 60_000);
        elapsed += row.elapsed_ms;
        listening += row.listening_ms;
        words += row.words;
        if day >= week_start {
            week += row.elapsed_ms;
        }
        if day >= snapshot.month_start {
            month += row.elapsed_ms;
        }
        result.active_days += 1;
        result.sessions += row.sessions;
        result.chapters += row.chapters;
        result.books += row.books;
        result.current_streak = if result.last_day.is_some_and(|last| last + 1 == day) {
            result.current_streak + 1
        } else {
            1
        };
        result.longest_streak = result.longest_streak.max(result.current_streak);
        result.last_day = Some(day);
        if day == today {
            result.today_seconds = count(row.elapsed_ms / 1000)?;
        }
        if with_insights && day >= start {
            result.days[(day - start) as usize] = ReadingDay {
                day,
                seconds: count(row.elapsed_ms / 1000)?,
                listening_seconds: count(row.listening_ms / 1000)?,
                chapters: row.chapters,
                books: row.books,
                sessions: row.sessions,
            };
        }
    }
    if result.last_day.is_some_and(|last| last + 1 < today) {
        result.current_streak = 0;
    }
    let cloud = snapshot.cloud;
    result.words = count(words)?;
    result.total_seconds = count(elapsed / 1000)?.max(cloud.total_minutes.saturating_mul(60));
    result.listening_seconds = count(listening / 1000)?;
    result.week_seconds = count(week / 1000)?;
    result.month_seconds = count(month / 1000)?;
    result.chapters = result.chapters.max(cloud.chapters);
    result.books = result.books.max(cloud.books);
    result.current_streak = result.current_streak.max(cloud.streak);
    result.longest_streak = result
        .longest_streak
        .max(cloud.longest_streak)
        .max(result.current_streak);
    result.words_per_minute = count((words * 60_000).checked_div(elapsed).unwrap_or_default())?;
    if let Some(progress) = journey {
        let insights = insights::summarize(&result, &milestones, &cloud);
        result.journey = Some(progress.finish(&insights)?);
        result.insights = Some(insights);
    }
    Ok(result)
}
