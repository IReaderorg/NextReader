//! Offline reading milestones are a projection of one library snapshot.
//! No separate profile, credentials or upload is involved.
use super::{
    BadgeUnit, ReadingBadge, ReadingInsights, ReadingMilestones, ReadingPrompt, ReadingRank,
    ReadingStatistics,
};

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
    })
    .collect()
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

pub(super) fn summarize(stats: &ReadingStatistics, history: &ReadingMilestones) -> ReadingInsights {
    let badges = badges(stats, history);
    let unlocked_badges = badges.iter().filter(|badge| badge.unlocked).count() as u32;
    let xp = i64::from(stats.chapters) * 10
        + i64::from(stats.total_seconds / 60) * 2
        + i64::from(unlocked_badges) * 50;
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
        currently_reading: Some(history.currently_reading),
        badges,
    }
}

#[cfg(test)]
mod tests;
