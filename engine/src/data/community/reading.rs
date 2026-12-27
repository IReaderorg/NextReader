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
    Ok(ProfileSummary::from_activity(
        &stats,
        account_level,
        account_xp,
    ))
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
    Ok(rows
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
        .collect())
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
    own_entry(row, profile_id, above, size).map(Some)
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
    let mut stats = json!({
        "p_minutes":local.total_seconds/60,"p_chapters":local.chapters,
        "p_books":local.books,"p_streak":local.current_streak,"p_longest":local.longest_streak,
        "p_genres":0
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
    client.insert(remote::LEADERBOARD,json!({
        "user_id":client.user()?,"username":username,
        "total_reading_time_minutes":local.total_seconds/60,"total_chapters_read":local.chapters,
        "books_completed":local.books,"reading_streak":local.current_streak
    }),Some("user_id"),false)?;
    Ok(())
}
