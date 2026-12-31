//! Offline reading milestones are a projection of one library snapshot.
//! No separate profile, credentials or upload is involved.
use super::{
    BadgeUnit, CloudReadingTotals, ReadingBadge, ReadingInsights, ReadingLevelProgress,
    ReadingMilestones, ReadingPrompt, ReadingRank, ReadingStatistics,
};

// IReader's display order and one-time rewards. Keep the v1 badge array
// positions, extra badges and existing rank calculation intact for old clients.
const BUDDY_REWARDS: [(&str, u32); 14] = [
    ("first_chapter", 10),
    ("first_book", 50),
    ("streak_3", 30),
    ("streak_7", 70),
    ("streak_30", 300),
    ("books_5", 100),
    ("books_10", 200),
    ("books_25", 500),
    ("books_50", 1000),
    ("novel_devotee", 150),
    ("night_owl", 25),
    ("early_bird", 25),
    ("marathon", 75),
    ("quote_collector", 50),
];

fn badges(stats: &ReadingStatistics, history: &ReadingMilestones) -> Vec<ReadingBadge> {
    use BadgeUnit::{Book, Chapter, Day, Minute, Quote, Session, Word};
    let minutes = stats.total_seconds / 60;
    let listening = stats.listening_seconds / 60;
    [
        ("first_chapter", Chapter, stats.chapters, 1),
        ("page_turner", Chapter, stats.chapters, 25),
        ("novel_devotee", Chapter, stats.chapters, 100),
        ("streak_3", Day, stats.longest_streak, 3),
        ("streak_7", Day, stats.longest_streak, 7),
        ("hour_reader", Minute, minutes, 60),
        ("deep_diver", Minute, minutes, 600),
        ("audio_explorer", Minute, listening, 30),
        ("wordsmith", Word, stats.words, 50_000),
        ("first_book", Book, stats.books, 1),
        ("streak_30", Day, stats.longest_streak, 30),
        ("books_5", Book, stats.books, 5),
        ("books_10", Book, stats.books, 10),
        ("books_25", Book, stats.books, 25),
        ("books_50", Book, stats.books, 50),
        ("night_owl", Session, u32::from(history.night_owl), 1),
        ("early_bird", Session, u32::from(history.early_bird), 1),
        ("marathon", Minute, history.longest_session_minutes, 120),
        ("quote_collector", Quote, history.quotes, 10),
    ]
    .into_iter()
    .map(|(id, unit, earned, target)| ReadingBadge {
        id: id.into(),
        unit,
        current: earned.min(target),
        target,
        unlocked: earned >= target,
        xp_reward: None,
        buddy_order: None,
    })
    .collect()
}

fn reading_level(
    stats: &ReadingStatistics,
    awards: u64,
    cloud: &CloudReadingTotals,
) -> ReadingLevelProgress {
    let (computed_level, hours, target) =
        crate::domain::community::reading_progress(i64::from(stats.total_seconds / 60));
    let level = computed_level.max(cloud.level.max(1));
    let local_earned = u64::from(stats.chapters) * 5 + u64::from(stats.books) * 25 + awards;
    let earned = local_earned.max(cloud.xp.max(0) as u64);
    // Each level costs 100 * level. Invert 50 * level * (level - 1)
    // using whole numbers so a restored library never replays old events.
    let buddy = (1 + 4 * (earned / 50)).isqrt().div_ceil(2);
    ReadingLevelProgress {
        level,
        hours: hours as u32,
        target_hours: target as u32,
        buddy_level: buddy as u32,
        experience: (earned - 50 * buddy * (buddy - 1)) as u32,
        target_xp: (100 * buddy) as u32,
    }
}

fn rank(xp: i64) -> (ReadingRank, u32, u32, u32) {
    use ReadingRank::{Apprentice, ChapterScholar, GrandChronicler, LibraryArchivist, PageSeeker};
    let (rank, level, floor, ceiling) = match xp {
        ..200 => (Apprentice, 1, 0, 200),
        200..600 => (PageSeeker, 2, 200, 600),
        600..1500 => (ChapterScholar, 3, 600, 1500),
        1500..3500 => (LibraryArchivist, 4, 1500, 3500),
        // The last rank always has a full progress indicator.
        _ => return (GrandChronicler, 5, 1, 1),
    };
    (rank, level, xp as u32 - floor, ceiling - floor)
}

fn prompt(stats: &ReadingStatistics) -> (ReadingPrompt, u32) {
    use ReadingPrompt::{ContinueStreak, GoalReached, GoalStreak, MinutesLeft, Start};
    let goal = stats.goals.daily_minutes.saturating_mul(60);
    let today = stats.today_seconds;
    if goal > 0 && today >= goal {
        return (
            if stats.current_streak > 1 {
                GoalStreak
            } else {
                GoalReached
            },
            0,
        );
    }
    if goal > 0 && today > 0 {
        return (MinutesLeft, (goal - today).div_ceil(60));
    }
    (
        if stats.current_streak > 0 {
            ContinueStreak
        } else {
            Start
        },
        0,
    )
}

pub(super) fn summarize(
    stats: &ReadingStatistics,
    history: &ReadingMilestones,
    cloud: &CloudReadingTotals,
) -> ReadingInsights {
    let badges = badges(stats, history);
    // Keep the 19 stable v1 records. Send only the index and points of each
    // rewarded badge, without repeating two field names on every record.
    let mut awards = 0u64;
    let (badge_order, badge_xp) = BUDDY_REWARDS
        .into_iter()
        .filter_map(|(id, points)| {
            let index = badges.iter().position(|b| b.id == id)?;
            if badges[index].unlocked {
                awards += u64::from(points);
            }
            Some((index as u32, points))
        })
        .unzip();
    let unlocked_badges = badges.iter().filter(|badge| badge.unlocked).count() as u32;
    let local_xp = i64::from(stats.chapters) * 10
        + i64::from(stats.total_seconds / 60) * 2
        + i64::from(unlocked_badges) * 50;
    let xp = local_xp.max(cloud.xp);
    let (rank, level, level_current, level_target) = rank(xp);
    let (buddy, remaining_minutes) = prompt(stats);
    let total = stats.total_seconds;
    let listening_seconds = stats.listening_seconds.min(total);
    let visual_seconds = total - listening_seconds;
    // Keep the displayed percentages complementary, including around .5.
    let visual_percent = if total == 0 {
        100
    } else {
        (f64::from(visual_seconds) / f64::from(total) * 100.0).round() as u32
    };
    ReadingInsights {
        level,
        rank,
        xp,
        level_current,
        level_target,
        buddy,
        remaining_minutes,
        visual_seconds,
        listening_seconds,
        visual_percent,
        listening_percent: 100 - visual_percent,
        average_daily_seconds: total.checked_div(stats.active_days).unwrap_or_default(),
        average_session_seconds: total.checked_div(stats.sessions).unwrap_or_default(),
        unlocked_badges,
        favorite_genres: (!history.favorite_genres.is_empty())
            .then(|| history.favorite_genres.clone()),
        favorite_genre_counts: history.favorite_genre_counts.clone(),
        reading_level: Some(reading_level(stats, awards, cloud)),
        badge_order: Some(badge_order),
        badge_xp: Some(badge_xp),
        currently_reading: Some(history.currently_reading),
        badges,
    }
}

#[cfg(test)]
mod tests;
