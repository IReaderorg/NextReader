//! Public rankings and a separately approved upload of local reading totals.
use super::{
    remote::{self, Select},
    *,
};
use crate::domain::community::{LeaderboardEntry, ProfileSummary, reader_tier, reading_progress};

mod donations;
pub use donations::{donation_leaderboard, own_donation};

// Ranking and account totals do not need library genres, quotes or a calendar.
fn activity_totals(db: &str, today: u32) -> Result<crate::domain::statistics::ReadingStatistics> {
    let snapshot = crate::data::statistics::activity_snapshot(db, today).map_err(|_| STORAGE)?;
    crate::domain::statistics::from_snapshot(snapshot, today, false).map_err(|_| STORAGE.into())
}

/// This projection stays on-device. Viewing it never publishes local totals.
pub fn profile_summary(
    db: &str,
    today: u32,
    account_level: i64,
    account_xp: i64,
) -> Result<ProfileSummary> {
    crate::domain::statistics::check_day(today).map_err(|_| REJECTED)?;
    let stats = activity_totals(db, today)?;
    let cloud = crate::data::statistics::read_cloud_totals(db);
    Ok(ProfileSummary::from_activity(
        &stats,
        account_level.max(i64::from(cloud.level)),
        account_xp.max(cloud.xp),
    ))
}

fn clamp_u32(value: i64) -> u32 {
    value.clamp(0, i64::from(u32::MAX)) as u32
}

pub(super) fn persist_leaderboard_totals(db: &str, entry: &LeaderboardEntry) {
    let incoming = crate::domain::statistics::CloudReadingTotals {
        total_minutes: clamp_u32(entry.total_reading_time_minutes),
        chapters: clamp_u32(entry.total_chapters_read),
        books: clamp_u32(entry.books_completed),
        streak: clamp_u32(entry.reading_streak),
        longest_streak: clamp_u32(entry.reading_streak),
        level: entry.level.max(1),
        xp: entry.xp.max(0),
    };
    let _ = crate::data::statistics::merge_cloud_totals(db, &incoming);
}

#[cfg(not(test))]
pub(super) fn fetch_remote_leaderboard_row(client: &Client<'_>) -> Option<LeaderboardEntry> {
    let auth_url = &client.endpoint(Role::Auth, false).ok()?.url;
    let analytics_url = &client.endpoint(Role::Analytics, false).ok()?.url;
    if auth_url != analytics_url {
        return None;
    }
    let user_id = client.user().ok()?;
    let rows = Select::new(remote::LEADERBOARD)
        .eq("user_id", user_id)
        .limit(1)
        .load(client)
        .ok()?;
    let row = rows.first()?;
    if field(row, "user_id") != Some(user_id) {
        return None;
    }
    reader_entry(row, 1, 1, Some(user_id))
}

pub fn reading_leaderboard(db: &str, limit: i32, offset: i32) -> Result<Vec<LeaderboardEntry>> {
    let (limit, offset) = page(limit, offset)?;
    // A visible leaderboard can refresh periodically. Use a valid session
    // for rank highlighting, but never rotate credentials on a timer.
    let client = Client::public_with_refresh(db, Role::Analytics, false)?;
    let rows = Select::new(remote::LEADERBOARD)
        .order("total_reading_time_minutes.desc")
        .limit(limit)
        .offset(offset)
        .load(&client)?;
    let entries: Vec<LeaderboardEntry> = rows
        .iter()
        .enumerate()
        .filter_map(|(index, row)| {
            reader_entry(
                row,
                offset + index + 1,
                offset + rows.len(),
                client.session().map(|session| session.user_id.as_str()),
            )
        })
        .collect();
    if let Some(own) = entries.iter().find(|entry| entry.is_current_user) {
        persist_leaderboard_totals(db, own);
    }
    Ok(entries)
}

fn reader_entry(
    row: &Value,
    rank: usize,
    size: usize,
    viewer: Option<&str>,
) -> Option<LeaderboardEntry> {
    let user_id = field(row, "user_id")?;
    let minutes = int(row, "total_reading_time_minutes").max(0);
    let (level, xp, xp_to_next_level) = reading_progress(minutes);
    Some(LeaderboardEntry {
        user_id: user_id.into(),
        level,
        level_title: text(row, "level_title").chars().take(96).collect(),
        xp,
        xp_to_next_level,
        tier: reader_tier(rank, size).into(),
        username: text(row, "username"),
        total_reading_time_minutes: minutes,
        total_chapters_read: int(row, "total_chapters_read"),
        books_completed: int(row, "books_completed"),
        reading_streak: int(row, "reading_streak"),
        rank: rank as i64,
        has_badge: row["has_badge"] == true,
        badge_type: text(row, "badge_type"),
        is_current_user: viewer == Some(user_id),
    })
}

fn signed_rankings<'a>(db: &'a str, profile_id: &str) -> Result<Client<'a>> {
    let client = profile::own_profile(db, profile_id)?;
    if client.endpoint(Role::Analytics, false)?.url != client.endpoint(Role::Auth, false)?.url {
        return Err(ORIGIN.into());
    }
    Ok(client)
}

/// Explicit account action only. The public timer never calls this function.
pub fn own_rank(db: &str, profile_id: &str) -> Result<Option<LeaderboardEntry>> {
    let client = signed_rankings(db, profile_id)?;
    let rows = Select::new(remote::LEADERBOARD)
        .eq("user_id", client.user()?)
        .limit(2)
        .load(&client)?;
    let row = match rows.as_slice() {
        [] => return Ok(None),
        [row] if field(row, "user_id") == Some(profile_id) => row,
        _ => return Err(INVALID.into()),
    };
    let minutes = match &row["total_reading_time_minutes"] {
        Value::String(value) => value.parse::<i64>().ok(),
        value => value.as_i64(),
    }
    .filter(|n| (0..=9_007_199_254_740_991).contains(n))
    .ok_or(INVALID)?;
    let above = client.reader_count(Some(minutes))?;
    let size = client.reader_count(None)?;
    let entry = own_entry(row, profile_id, above, size)?;
    persist_leaderboard_totals(db, &entry);
    Ok(Some(entry))
}

fn own_entry(row: &Value, viewer: &str, above: usize, size: usize) -> Result<LeaderboardEntry> {
    if above >= size {
        return Err(STALE.into());
    }
    reader_entry(row, above + 1, size, Some(viewer))
        .filter(|entry| entry.is_current_user)
        .ok_or_else(|| INVALID.into())
}

#[test]
fn own_position_is_one_plus_the_number_strictly_ahead() {
    let row = json!({"user_id":"reader", "total_reading_time_minutes":120});
    for (above, size) in [(0, 3), (142, 200)] {
        let entry = own_entry(&row, "reader", above, size).expect("resolve personal standing");
        assert_eq!(entry.rank, (above + 1) as i64);
        assert!(entry.is_current_user);
        assert_eq!(entry.total_reading_time_minutes, 120);
        assert_eq!(entry.tier, reader_tier(above + 1, size));
    }
    assert!(own_entry(&row, "other", 0, 3).is_err());
    assert!(own_entry(&row, "reader", 3, 3).is_err());
}

pub fn sync_reading_stats(db: &str, today: u32, approved: bool) -> Result<()> {
    share_stats(db, today, approved, false, None)
}

/// The legacy consent covers aggregate totals only. Never infer speed
/// consent from an earlier leaderboard upload or a previous app version.
pub fn sync_reading_stats_with_speed(
    db: &str,
    today: u32,
    approved: bool,
    speed_approved: bool,
) -> Result<()> {
    if !speed_approved {
        return Err("community.consent".into());
    }
    share_stats(db, today, approved, true, None)
}

pub fn sync_reviewed_reading_stats(
    db: &str,
    today: u32,
    approved: bool,
    speed_approved: bool,
    approval: &str,
) -> Result<()> {
    share_stats(db, today, approved, speed_approved, Some(approval))
}

fn share_stats(
    db: &str,
    today: u32,
    approved: bool,
    include_speed: bool,
    approval: Option<&str>,
) -> Result<()> {
    if !approved {
        return Err("community.consent".into());
    }
    crate::domain::statistics::check_day(today).map_err(|_| REJECTED)?;
    // Only legacy entry points omit the review. An empty review is invalid.
    let client = if approval.is_some() {
        let kind = if include_speed {
            "reading_stats_speed"
        } else {
            "reading_stats"
        };
        reviews::submission_client(db, kind, approval)?
    } else {
        Client::signed(db, Role::Auth)?
    };
    let local = activity_totals(db, today)?;
    #[allow(unused_mut)]
    let mut minutes = i64::from(local.total_seconds / 60);
    #[allow(unused_mut)]
    let mut chapters = i64::from(local.chapters);
    #[allow(unused_mut)]
    let mut books = i64::from(local.books);
    #[allow(unused_mut)]
    let mut streak = i64::from(local.current_streak);
    #[allow(unused_mut)]
    let mut longest = i64::from(local.longest_streak);
    #[cfg(not(test))]
    if let Some(remote_entry) = fetch_remote_leaderboard_row(&client) {
        minutes = minutes.max(remote_entry.total_reading_time_minutes);
        chapters = chapters.max(remote_entry.total_chapters_read);
        books = books.max(remote_entry.books_completed);
        streak = streak.max(remote_entry.reading_streak);
        longest = longest.max(streak);
        let (merged_level, merged_xp, _) = reading_progress(minutes);
        let merged_totals = crate::domain::statistics::CloudReadingTotals {
            total_minutes: clamp_u32(minutes),
            chapters: clamp_u32(chapters),
            books: clamp_u32(books),
            streak: clamp_u32(streak),
            longest_streak: clamp_u32(longest),
            level: merged_level.max(remote_entry.level),
            xp: merged_xp.max(remote_entry.xp),
        };
        let _ = crate::data::statistics::merge_cloud_totals(db, &merged_totals);
    }
    let mut stats = json!({
        "p_minutes": minutes, "p_chapters": chapters,
        "p_books": books, "p_streak": streak, "p_longest": longest,
        "p_genres": 0
    });
    // IReader assigns avg_wpm directly. Zero would erase an existing
    // measurement. Without an approved measurement use the totals-only
    // overload when available, otherwise the existing leaderboard adapter.
    if include_speed && local.words_per_minute > 0 {
        stats["p_avg_wpm"] = json!(local.words_per_minute);
    }
    match client.rpc(remote::SYNC_STATS, stats) {
        Ok(_) => {
            profile::invalidate(&client);
            return Ok(());
        }
        Err(error) if error == ABSENT => {}
        Err(error) => return Err(error),
    }
    // Only an absent RPC signature permits a totals-only fallback.
    let destination = client.endpoint(Role::Analytics, false)?;
    if approval.is_some() && destination.url != client.endpoint(Role::Auth, false)?.url {
        return Err(ORIGIN.into());
    }
    let profile = profile::hydrate(&client)?;
    // The local display fallback may contain part of the private account
    // email. Match IReader's sync_reading_stats public username instead.
    let username = if profile.username.trim().is_empty() {
        "Reader"
    } else {
        profile.username.as_str()
    };
    client.insert(
        remote::LEADERBOARD,
        json!({
            "user_id": client.user()?, "username": username,
            "total_reading_time_minutes": minutes, "total_chapters_read": chapters,
            "books_completed": books, "reading_streak": streak
        }),
        Some("user_id"),
        false,
    )?;
    Ok(())
}

#[test]
fn cloud_leaderboard_totals_sync_monotonically_and_never_reset_level_or_reading_time() {
    let dir = tempfile::tempdir().expect("temp library");
    let path = dir.path().join("library.sqlite");
    let db = path.to_str().expect("utf8 path");
    let _ = crate::data::sqlite::SqliteLibrary::open(db).expect("open db");

    // Simulate an IReader user who is already Level 6 (1,200 hours = 72,000 min) on Supabase.
    let ireader_entry = LeaderboardEntry {
        user_id: "u1".into(),
        username: "Reader".into(),
        level: 6,
        xp: 200,
        total_reading_time_minutes: 72_000,
        total_chapters_read: 950,
        books_completed: 24,
        reading_streak: 14,
        rank: 3,
        is_current_user: true,
        ..Default::default()
    };
    persist_leaderboard_totals(db, &ireader_entry);

    let stats = crate::domain::statistics::reading_statistics(
        &mut crate::data::statistics::open(db).expect("stats repo"),
        20_000,
    )
    .expect("reading stats");
    assert_eq!(stats.total_seconds, 72_000 * 60);
    assert_eq!(stats.chapters, 950);
    assert_eq!(stats.books, 24);
    assert_eq!(stats.current_streak, 14);
    assert_eq!(
        stats
            .insights
            .as_ref()
            .expect("insights")
            .reading_level
            .as_ref()
            .expect("reading level")
            .level,
        6
    );

    let summary = profile_summary(db, 20_000, 1, 0).expect("profile summary");
    assert_eq!(summary.level, 6);
    assert_eq!(summary.hours, 1_200);
    assert_eq!(summary.chapters, 950);
    assert_eq!(summary.books, 24);
    assert_eq!(summary.streak, 14);

    // A lower entry (Level 1, 50 min) must NEVER overwrite or reset the higher totals.
    let lower_entry = LeaderboardEntry {
        user_id: "u1".into(),
        username: "Reader".into(),
        level: 1,
        xp: 0,
        total_reading_time_minutes: 50,
        total_chapters_read: 2,
        books_completed: 0,
        reading_streak: 1,
        rank: 99,
        is_current_user: true,
        ..Default::default()
    };
    persist_leaderboard_totals(db, &lower_entry);

    let after = profile_summary(db, 20_000, 1, 0).expect("profile summary after lower sync");
    assert_eq!(after.level, 6);
    assert_eq!(after.hours, 1_200);
    assert_eq!(after.chapters, 950);
    assert_eq!(after.books, 24);
    assert_eq!(after.streak, 14);
    crate::data::sqlite::evict_path(db);
}
