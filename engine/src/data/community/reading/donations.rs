//! IReader's public donor page and explicit signed-in donor detail.
use super::*;
use crate::domain::community::{DonationLeaderboardEntry, DonorBadgeInfo};
use std::collections::HashSet;
use time::{OffsetDateTime, format_description::well_known::Rfc3339};

const SAFE_INTEGER: i64 = 9_007_199_254_740_991;

fn label<'a>(row: &'a Value, key: &str, max: usize) -> Option<&'a str> {
    let text = field(row, key)?.trim();
    (!text.is_empty() && text.len() <= max && !text.chars().any(char::is_control)).then_some(text)
}

fn user_id(row: &Value) -> Option<&str> {
    let user = field(row, "user_id")?;
    (id(user).ok()? == user).then_some(user)
}

// PostgREST can encode DECIMAL as a number or a string. Never turn a
// malformed or negative amount into a valid pledge.
fn amount(raw: &Value) -> Option<f64> {
    let value = match raw {
        Value::String(number) if number.len() <= 64 => number.parse::<f64>().ok()?,
        _ => raw.as_f64()?,
    };
    (0.0..=SAFE_INTEGER as f64)
        .contains(&value)
        .then_some(value)
}

fn count(raw: &Value) -> Option<i64> {
    let value = match raw {
        Value::String(number) if number.len() <= 16 => number.parse::<i64>().ok()?,
        _ => raw.as_i64()?,
    };
    (0..=SAFE_INTEGER).contains(&value).then_some(value)
}

fn entry(row: &Value, viewer: Option<&str>, position: i64) -> Option<DonationLeaderboardEntry> {
    let user = user_id(row)?;
    // Older public lists can supply only names. Personal detail must carry
    // the actual total from get_user_donation_rank.
    let total_donation_amount = match row.get("total_donation_amount") {
        None if position > 0 => 0.0,
        Some(value) => amount(value)?,
        None => return None,
    };
    Some(DonationLeaderboardEntry {
        user_id: user.into(),
        username: label(row, "username", 256).unwrap_or_default().into(),
        total_donation_amount,
        badge_count: count(&row["badge_count"]).unwrap_or_default(),
        rank: count(&row["rank"]).filter(|n| *n > 0).unwrap_or(position),
        highest_badge_rarity: label(row, "highest_badge_rarity", 64)
            .unwrap_or_default()
            .into(),
        avatar_url: field(row, "avatar_url")
            .and_then(|url| profile::image_address(url).ok())
            .unwrap_or_default()
            .into(),
        is_current_user: viewer == Some(user),
        badges: None,
    })
}

fn donors(client: &Client<'_>, limit: usize, offset: usize) -> Result<Vec<Value>> {
    values::rows(client.rpc(
        remote::DONATIONS,
        json!({"p_limit":limit,"p_offset":offset}),
    )?)
}

pub fn donation_leaderboard(
    db: &str,
    limit: i32,
    offset: i32,
) -> Result<Vec<DonationLeaderboardEntry>> {
    let (limit, offset) = page(limit, offset)?;
    let client = Client::public_with_refresh(db, Role::Analytics, false)?;
    let viewer = client.session().map(|session| session.user_id.as_str());
    Ok(donors(&client, limit, offset)?
        .iter()
        .take(limit)
        .enumerate()
        .filter_map(|(index, row)| entry(row, viewer, (offset + index + 1) as i64))
        .collect())
}

/// The legacy rank RPC returns a total but no position. Bound its one
/// fallback lookup to the first 1000 donors. Missing or ambiguous means
/// unknown, never one place below the last returned row.
fn position(rows: &[Value], viewer: &str) -> Option<i64> {
    let mut seen = HashSet::new();
    let mut rank = None;
    for (index, row) in rows.iter().enumerate() {
        let user = user_id(row)?;
        if !seen.insert(user) {
            return None;
        }
        if user == viewer {
            rank = Some(index as i64 + 1);
        }
    }
    rank
}

fn earned_at(row: &Value) -> Option<String> {
    let stamp = label(row, "earned_at", 64)?;
    // The IReader function casts timestamptz to TEXT, which can use a
    // space before the time and an hour-only timezone (+00).
    let mut normalized = stamp.replacen(' ', "T", 1);
    if normalized
        .rsplit_once(['+', '-'])
        .is_some_and(|(_, zone)| zone.len() == 2)
    {
        normalized.push_str(":00");
    }
    OffsetDateTime::parse(&normalized, &Rfc3339).ok()?;
    Some(stamp.into())
}

fn donor_badges(rows: Vec<Value>, viewer: &str) -> Vec<DonorBadgeInfo> {
    let mut seen = HashSet::new();
    rows.iter()
        .filter_map(|row| {
            if row.get("user_id").is_some() && user_id(row) != Some(viewer) {
                return None;
            }
            let badge_id = label(row, "badge_id", 256)?;
            let badge_name = label(row, "badge_name", 512)?;
            let price = amount(&row["badge_price"])?;
            if !seen.insert(badge_id) {
                return None;
            }
            Some(DonorBadgeInfo {
                badge_id: badge_id.into(),
                badge_name: badge_name.into(),
                badge_icon: label(row, "badge_icon", 64).unwrap_or_default().into(),
                badge_rarity: label(row, "badge_rarity", 64).unwrap_or_default().into(),
                price,
                earned_at: earned_at(row).unwrap_or_default(),
            })
        })
        .collect()
}

/// Explicit profile action only. Never fetch badges or resolve a personal
/// rank during a timed refresh of the public leaderboard.
pub fn own_donation(db: &str, profile_id: &str) -> Result<Option<DonationLeaderboardEntry>> {
    let client = signed_rankings(db, profile_id)?;
    let args = json!({"p_user_id":client.user()?});
    let rows = values::rows(client.rpc(remote::DONOR_RANK, args.clone())?)?;
    let row = match rows.as_slice() {
        [] => return Ok(None),
        [row] if user_id(row) == Some(profile_id) => row,
        _ => return Err(INVALID.into()),
    };
    let mut donor = entry(row, Some(profile_id), 0).ok_or(INVALID)?;
    donor.badges = optional(
        client
            .rpc(remote::DONOR_BADGES, args)
            .and_then(values::rows),
    )?
    .map(|rows| donor_badges(rows, profile_id));
    if donor.rank == 0 && donor.total_donation_amount > 0.0 {
        donor.rank = optional(donors(&client, 1000, 0))?
            .and_then(|rows| position(&rows, profile_id))
            .unwrap_or_default();
    }
    client.current()?;
    Ok(Some(donor))
}
