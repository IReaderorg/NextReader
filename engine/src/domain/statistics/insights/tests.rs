use super::super::{ReadingGoals, ReadingStatistics};
use super::*;

fn summarize(stats: &ReadingStatistics) -> ReadingInsights {
    super::summarize(
        stats,
        &ReadingMilestones::default(),
        &CloudReadingTotals::default(),
    )
}

#[test]
fn compact_awards_keep_the_original_badges_order_and_points() {
    let report = summarize(&ReadingStatistics::default());
    let bytes = serde_json::to_vec(&report).expect("profile");
    assert!(bytes.len() < 2048);
    let restored: ReadingInsights = serde_json::from_slice(&bytes).expect("round trip");
    assert_eq!(report, restored);
    let order = restored.badge_order.expect("order");
    let points = restored.badge_xp.expect("points");
    assert_eq!((order.len(), points.len()), (14, 14));
    assert_eq!(restored.badges.len(), 19);
    for ((index, reward), (id, xp)) in order.into_iter().zip(points).zip(BUDDY_REWARDS) {
        assert_eq!(restored.badges[index as usize].id, id);
        assert_eq!(reward, xp);
    }
}

#[test]
fn the_previous_reading_hub_fixture_keeps_its_awards_and_level() {
    let stats = ReadingStatistics {
        total_seconds: 4200,
        listening_seconds: 2100,
        today_seconds: 1800,
        chapters: 28,
        books: 2,
        words: 62_000,
        sessions: 9,
        active_days: 4,
        current_streak: 4,
        longest_streak: 4,
        goals: ReadingGoals {
            daily_minutes: 30,
            weekly_minutes: 120,
            monthly_minutes: 600,
        },
        ..Default::default()
    };
    let profile = summarize(&stats);
    let unlocked: Vec<_> = profile
        .badges
        .iter()
        .filter(|b| b.unlocked)
        .map(|b| b.id.as_str())
        .collect();
    assert_eq!(
        unlocked,
        [
            "first_chapter",
            "page_turner",
            "streak_3",
            "hour_reader",
            "audio_explorer",
            "wordsmith",
            "first_book"
        ]
    );
    assert_eq!(profile.unlocked_badges, 7);
    assert_eq!(
        (profile.xp, profile.level, profile.rank),
        (770, 3, ReadingRank::ChapterScholar)
    );
    assert_eq!((profile.level_current, profile.level_target), (170, 900));
    assert_eq!(profile.buddy, ReadingPrompt::GoalStreak);
    assert_eq!(
        (profile.visual_percent, profile.listening_percent),
        (50, 50)
    );
    assert_eq!(
        (
            profile.average_daily_seconds,
            profile.average_session_seconds
        ),
        (1050, 466)
    );
    assert_eq!(profile.badges[1].current, 25);
    assert_eq!(profile.badges[2].current, 28);
    assert_eq!(profile.badges[6].current, 70);
}

#[test]
fn every_level_starts_at_its_threshold_and_the_last_stays_full() {
    use ReadingRank::*;
    for (xp, tier, level, target) in [
        (0, Apprentice, 1, 200),
        (200, PageSeeker, 2, 400),
        (600, ChapterScholar, 3, 900),
        (1500, LibraryArchivist, 4, 2000),
    ] {
        assert_eq!(rank(xp), (tier, level, 0, target));
        assert_eq!(
            rank(xp + i64::from(target) - 1),
            (tier, level, target - 1, target)
        );
    }
    assert_eq!(rank(3500), (GrandChronicler, 5, 1, 1));
    let large = super::summarize(
        &ReadingStatistics {
            books: 50,
            chapters: u32::MAX,
            total_seconds: u32::MAX,
            listening_seconds: 1800,
            longest_streak: 30,
            words: 50_000,
            ..Default::default()
        },
        &ReadingMilestones {
            longest_session_minutes: 120,
            early_bird: true,
            night_owl: true,
            quotes: 10,
            ..Default::default()
        },
        &CloudReadingTotals::default(),
    );
    let maximum = i64::from(u32::MAX);
    assert_eq!(large.xp, maximum * 10 + (maximum / 60) * 2 + 950);
    assert_eq!(large.rank, GrandChronicler);
    assert!(
        large
            .badges
            .iter()
            .all(|b| b.current == b.target && b.unlocked)
    );
}

#[test]
fn each_milestone_unlocks_exactly_at_its_threshold() {
    let mut stats = ReadingStatistics::default();
    let empty = summarize(&stats);
    assert_eq!((empty.visual_percent, empty.listening_percent), (100, 0));
    assert_eq!(
        (empty.average_daily_seconds, empty.average_session_seconds),
        (0, 0)
    );
    assert_eq!(empty.unlocked_badges, 0);
    for (index, badge) in empty.badges.iter().enumerate() {
        let scale = if badge.unit == BadgeUnit::Minute {
            60
        } else {
            1
        };
        for amount in [badge.target * scale - 1, badge.target * scale] {
            stats = ReadingStatistics::default();
            let mut history = ReadingMilestones::default();
            match badge.unit {
                BadgeUnit::Book => stats.books = amount,
                BadgeUnit::Quote => history.quotes = amount,
                BadgeUnit::Session => {
                    history.night_owl = amount > 0;
                    history.early_bird = amount > 0;
                }
                BadgeUnit::Chapter => stats.chapters = amount,
                BadgeUnit::Day => stats.longest_streak = amount,
                BadgeUnit::Minute => {
                    stats.total_seconds = amount;
                    history.longest_session_minutes = amount / 60;
                    if badge.id == "audio_explorer" {
                        stats.listening_seconds = amount;
                    }
                }
                BadgeUnit::Word => stats.words = amount,
            }
            let actual = &super::summarize(
                &stats,
                &history,
                &CloudReadingTotals::default(),
            )
            .badges[index];
            assert_eq!(
                actual.unlocked,
                amount >= badge.target * scale,
                "{}",
                badge.id
            );
            assert_eq!(actual.current, amount / scale);
        }
    }
}

#[test]
fn prompts_prioritize_goals_round_remaining_minutes_up_and_use_current_streak() {
    use ReadingPrompt::*;
    let mut stats = ReadingStatistics {
        longest_streak: 10,
        ..Default::default()
    };
    assert_eq!(prompt(&stats), (Start, 0));
    stats.current_streak = 1;
    assert_eq!(prompt(&stats), (ContinueStreak, 0));
    stats.goals.daily_minutes = 20;
    assert_eq!(prompt(&stats), (ContinueStreak, 0));
    stats.today_seconds = 1;
    assert_eq!(prompt(&stats), (MinutesLeft, 20));
    stats.today_seconds = 1199;
    assert_eq!(prompt(&stats), (MinutesLeft, 1));
    stats.today_seconds = 1200;
    assert_eq!(prompt(&stats), (GoalReached, 0));
    stats.current_streak = 2;
    assert_eq!(prompt(&stats), (GoalStreak, 0));
    stats.goals.daily_minutes = 0;
    assert_eq!(prompt(&stats), (ContinueStreak, 0));
}

#[test]
fn split_totals_are_bounded_and_legacy_snapshots_still_decode() {
    let stats = ReadingStatistics {
        total_seconds: 8,
        listening_seconds: 7,
        ..Default::default()
    };
    let percentages = summarize(&stats);
    assert_eq!(
        (percentages.visual_percent, percentages.listening_percent),
        (13, 87)
    );
    let odd = ReadingStatistics {
        total_seconds: 3,
        listening_seconds: 10,
        ..Default::default()
    };
    let profile = summarize(&odd);
    assert_eq!((profile.visual_seconds, profile.listening_seconds), (0, 3));
    let old = serde_json::to_value(&stats).expect("old shape");
    assert!(old.get("insights").is_none());
    assert_eq!(
        serde_json::from_value::<ReadingStatistics>(old).expect("old response"),
        stats
    );
}
