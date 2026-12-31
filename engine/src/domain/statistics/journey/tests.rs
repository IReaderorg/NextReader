use crate::domain::statistics::{
    DayTotals, ReadingGoals, ReadingSnapshot, ReadingStatistics, from_snapshot,
};

fn day(day: u32, ms: u32) -> DayTotals {
    DayTotals {
        day,
        elapsed_ms: ms.into(),
        longest_session_ms: ms,
        night_owl: false,
        early_bird: false,
        listening_ms: 0,
        chapters: 1,
        books: 0,
        words: 100,
        sessions: 1,
    }
}

fn snapshot(activity: Vec<DayTotals>, month_start: u32, daily_minutes: u32) -> ReadingSnapshot {
    ReadingSnapshot {
        activity,
        goals: ReadingGoals {
            daily_minutes,
            ..Default::default()
        },
        month_start,
        milestones: Default::default(),
        cloud: Default::default(),
    }
}

#[test]
fn monday_and_month_boundaries_do_not_recount_or_round_up_short_days() {
    // February 1, 1970 is Sunday. The previous Monday was January 26.
    let activity = || {
        vec![
            day(25, 59_999),
            day(27, 60_499),
            day(28, 60_750),
            day(30, 30_500),
            day(31, 60_000),
            day(33, 900_000),
        ]
    };
    let sunday = from_snapshot(snapshot(activity(), 31, 1), 31, true).expect("Sunday snapshot");
    let report = sunday.journey.expect("Sunday journey");
    assert_eq!(report.weekly.days, 3);
    assert!(report.weekly.achieved);
    assert_eq!(report.monthly.days, 1);
    assert!(!report.monthly.achieved);
    assert_eq!(report.months.len(), 2);
    assert_eq!(report.months[0].seconds, sunday.month_seconds);
    assert_eq!(report.months[1].seconds, 211);
    assert_eq!(report.months[1].active_days, 4);
    assert_eq!(report.best_day, Some(28));
    assert_eq!(report.best_day_seconds, 60);
    assert_eq!(report.longest_session_seconds, 60);
    let monday = from_snapshot(snapshot(activity(), 31, 1), 32, true).expect("Monday snapshot");
    let report = monday.journey.expect("Monday journey");
    assert_eq!(report.weekly.days, 0);
    assert!(!report.weekly.achieved);
    assert_eq!(report.monthly.days, 1);
    assert_eq!(monday.current_streak, 2);
}

#[test]
fn summaries_cover_the_leap_day_and_empty_months_without_losing_older_records() {
    // A tie belongs to the earliest recorded day, even outside the heatmap.
    let mut leap = day(19_782, 180_000);
    leap.listening_ms = 120_000;
    leap.books = 1;
    let activity = vec![day(1, 180_000), leap, day(19_783, 7_000)];
    let stats =
        from_snapshot(snapshot(activity, 19_783, 0), 19_783, true).expect("leap day history");
    let report = stats.journey.expect("included monthly summaries");
    assert_eq!(report.best_day, Some(1));
    assert_eq!(report.months.len(), 6);
    assert_eq!(report.months[0].day_count, 1);
    let february = &report.months[1];
    assert_eq!(february.day_count, 29);
    assert_eq!(february.listening_seconds, 120);
    assert_eq!((february.chapters, february.books), (1, 1));
    assert_eq!(stats.days[february.first_index as usize].day, 19_754);
    assert_eq!(report.months[2].active_days, 0);
    for pair in report.months.windows(2) {
        assert_eq!(pair[0].first_index, pair[1].first_index + pair[1].day_count);
    }
}

#[test]
fn challenges_use_existing_activity_and_accessories_follow_the_current_badges() {
    let project = || {
        let rows = (0..12)
            .map(|index| {
                let mut row = day(index, 5_000);
                row.books = u32::from(index < 5);
                row
            })
            .collect();
        from_snapshot(snapshot(rows, 0, 0), 11, true).expect("twelve active days")
    };
    let stats = project();
    assert_eq!(stats, project());
    let journey = stats.journey.as_ref().expect("included challenges");
    assert_eq!(journey.monthly.days, 12);
    assert!(journey.monthly.achieved);
    let profile = stats.insights.as_ref().expect("badge history");
    assert_eq!(journey.accessories.len(), 3);
    for (item, (key, badge)) in journey.accessories.iter().zip([
        ("spectacles", "first_chapter"),
        ("scarf", "streak_7"),
        ("crown", "books_5"),
    ]) {
        assert_eq!(item.key, key);
        assert_eq!(item.badge_id, badge);
        assert!(item.unlocked);
        assert!(profile.badges.iter().any(|b| b.id == badge && b.unlocked));
    }
    let cleared = from_snapshot(snapshot(vec![], 0, 0), 0, true).expect("cleared history");
    let empty = cleared.journey.expect("empty journey");
    assert!(empty.accessories.iter().all(|item| !item.unlocked));
    assert_eq!(empty.best_day, None);
    assert_eq!(empty.months[0].day_count, 1);
    assert_eq!(empty.monthly.days, 0);
}

#[test]
fn older_clients_and_aggregate_only_consumers_do_not_require_the_journey() {
    let summary =
        from_snapshot(snapshot(vec![day(0, 9_000)], 0, 0), 0, false).expect("aggregate snapshot");
    assert!(summary.journey.is_none());
    assert!(
        serde_json::to_value(summary)
            .expect("serialize aggregate")
            .get("journey")
            .is_none()
    );
    let full =
        from_snapshot(snapshot(vec![day(0, 9_000)], 0, 0), 0, true).expect("full statistics");
    let mut json = serde_json::to_value(&full).expect("serialize full snapshot");
    assert_eq!(json["journey"]["months"][0]["firstIndex"], 0);
    assert_eq!(
        serde_json::from_value::<ReadingStatistics>(json.clone()).expect("round-trip statistics"),
        full
    );
    json.as_object_mut()
        .expect("object with optional journey")
        .remove("journey");
    let previous: ReadingStatistics = serde_json::from_value(json).expect("read earlier snapshot");
    assert_eq!(previous.insights, full.insights);
    assert!(previous.journey.is_none());
}
