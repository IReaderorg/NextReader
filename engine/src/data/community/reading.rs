//! Public rankings and a separately approved upload of local reading totals.
use super::{
    remote::{self, Select},
    *,
};
use crate::domain::community::{DonationLeaderboardEntry, LeaderboardEntry};

pub fn reading_leaderboard(db: &str, limit: i32, offset: i32) -> Result<Vec<LeaderboardEntry>> {
    let (limit, offset) = page(limit, offset)?;
    let client = Client::public(db, Role::Analytics)?;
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
            Some(LeaderboardEntry {
                user_id: user_id.into(),
                username: text(row, "username"),
                total_reading_time_minutes: int(row, "total_reading_time_minutes"),
                total_chapters_read: int(row, "total_chapters_read"),
                books_completed: int(row, "books_completed"),
                reading_streak: int(row, "reading_streak"),
                rank: (offset + index + 1) as i64,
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
    let client = Client::public(db, Role::Analytics)?;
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
    if !approved {
        return Err("community.consent".into());
    }
    crate::domain::statistics::check_day(today).map_err(|_| REJECTED)?;
    let client = Client::signed(db, Role::Auth)?;
    let local = {
        let mut repo = crate::data::statistics::open(db).map_err(|_| STORAGE)?;
        crate::domain::statistics::reading_statistics(&mut repo, today).map_err(|_| STORAGE)?
    };
    let stats = json!({
        "p_minutes":local.total_seconds/60,"p_chapters":local.chapters,
        "p_books":local.books,"p_streak":local.current_streak,"p_longest":local.longest_streak,
        "p_avg_wpm":0,"p_genres":0
    });
    match client.rpc(remote::SYNC_STATS, stats) {
        Ok(_) => return Ok(()),
        Err(error) if error == ABSENT => {}
        Err(error) => return Err(error),
    }
    // Older schemas predate sync_reading_stats. No other error is safe to replay.
    client.endpoint(Role::Analytics, false)?;
    let profile = profile::hydrate(&client)?;
    client.insert(remote::LEADERBOARD,json!({
        "user_id":client.user()?,"username":profile.effective_name,
        "total_reading_time_minutes":local.total_seconds/60,"total_chapters_read":local.chapters,
        "books_completed":local.books,"reading_streak":local.current_streak,"has_badge":!profile.badges.is_empty()
    }),Some("user_id"),false)?;
    Ok(())
}
