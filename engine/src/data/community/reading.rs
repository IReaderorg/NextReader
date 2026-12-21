//! Public rankings and a separately approved upload of local reading totals.
use super::{
    remote::{self, Select},
    *,
};
use crate::domain::community::{DonationLeaderboardEntry, LeaderboardEntry, ProfileSummary, reader_tier, reading_progress};

/// This projection stays on-device. Viewing it never publishes local totals.
pub fn profile_summary(
    db: &str,
    today: u32,
    account_level: i64,
    account_xp: i64,
) -> Result<ProfileSummary> {
    crate::domain::statistics::check_day(today).map_err(|_| REJECTED)?;
    let mut repo = crate::data::statistics::open(db).map_err(|_| STORAGE)?;
    let stats = crate::domain::statistics::reading_statistics(&mut repo, today).map_err(|_| STORAGE)?;
    Ok(ProfileSummary::from_activity(&stats, account_level, account_xp))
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
            let user_id = field(row, "user_id")?;
            let minutes = int(row, "total_reading_time_minutes").max(0);
            let (level, xp, xp_to_next_level) = reading_progress(minutes);
            let rank = offset + index + 1;
            Some(LeaderboardEntry {
                user_id: user_id.into(),
                level,
                level_title: text(row, "level_title").chars().take(96).collect(),
                xp,
                xp_to_next_level,
                tier: reader_tier(rank, offset + rows.len()).into(),
                username: text(row, "username"),
                total_reading_time_minutes: minutes,
                total_chapters_read: int(row, "total_chapters_read"),
                books_completed: int(row, "books_completed"),
                reading_streak: int(row, "reading_streak"),
                rank: rank as i64,
                has_badge: row["has_badge"] == true,
                badge_type: text(row, "badge_type"),
                is_current_user: client.session().is_some_and(|s| s.user_id == user_id),
            })
        })
        .collect())
}

pub fn donation_leaderboard(
    db: &str,
    limit: i32,
    offset: i32,
) -> Result<Vec<DonationLeaderboardEntry>> {
    let (limit, offset) = page(limit, offset)?;
    let client = Client::public_with_refresh(db, Role::Analytics, false)?;
    let rows = values::rows(client.rpc(
        remote::DONATIONS,
        json!({"p_limit":limit,"p_offset":offset}),
    )?)?;
    Ok(rows
        .iter()
        .take(limit)
        .enumerate()
        .filter_map(|(index, row)| {
            let user_id = field(row, "user_id")?;
            Some(DonationLeaderboardEntry {
                user_id: user_id.into(),
                username: text(row, "username"),
                total_donation_amount: row["total_donation_amount"].as_f64().unwrap_or_default(),
                badge_count: int(row, "badge_count"),
                rank: (offset + index + 1) as i64,
                highest_badge_rarity: text(row, "highest_badge_rarity"),
                avatar_url: values::safe_url(&text(row, "avatar_url")),
                is_current_user: client.session().is_some_and(|s| s.user_id == user_id),
            })
        })
        .collect())
}

pub fn sync_reading_stats(db: &str, today: u32, approved: bool) -> Result<()> {
    share_stats(db, today, approved, false)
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
    share_stats(db, today, approved, true)
}

fn share_stats(db: &str, today: u32, approved: bool, include_speed: bool) -> Result<()> {
    if !approved {
        return Err("community.consent".into());
    }
    crate::domain::statistics::check_day(today).map_err(|_| REJECTED)?;
    let client = Client::signed(db, Role::Auth)?;
    let local = {
        let mut repo = crate::data::statistics::open(db).map_err(|_| STORAGE)?;
        crate::domain::statistics::reading_statistics(&mut repo, today).map_err(|_| STORAGE)?
    };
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
    client.endpoint(Role::Analytics, false)?;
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
