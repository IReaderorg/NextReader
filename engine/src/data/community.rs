//! Device-bound Community service. Public operations select a fixed use case.
//! Authentication, storage, vendor paths and responses stay in this adapter.
mod account;
mod admin;
mod catalog;
mod content;
pub(crate) mod discord;
pub use discord::{discord_destination, discord_image, discord_post};
mod profile;
mod reading;
mod remote;
mod reviews;
mod session;
mod titles;
pub(super) use session::Session as ProjectSession;
pub use titles::{equip_title, purchase_title, titles};
#[cfg(test)]
mod tests;
mod values;

pub use account::{
    change_password, login_at, reset_password, reset_password_at, sign_in, sign_out, sign_up,
    update_profile,
};
pub use admin::{
    admin_users, announce, assign_badge, pending_art, pending_proofs, review_art, review_proof,
};
pub use catalog::{
    badges, check_in, claim_check_in, developer_plugins, plugins, register_plugin, spend,
    submit_proof,
    transactions,
};
pub use content::{
    art, art_detail, art_for_book, artwork, books, chapter_content, chapters, publish_book,
    rate_chapter, report_art, submit_art, toggle_like,
};
pub use profile::{
    discord_online, hub, post_profile_comment, profile, profile_avatar, profile_cover,
    profile_social,
};
pub use reading::{
    donation_leaderboard, own_donation, own_rank, profile_summary, reading_leaderboard,
    sync_reading_stats, sync_reading_stats_with_speed, sync_reviewed_reading_stats,
};
pub use reviews::{
    achievements, book_reviews, chapter_reviews, evaluate_achievements,
    evaluate_reviewed_achievements, my_glossary, public_glossary, publish_book_review,
    publish_chapter_review, review_publication,
    review_reading_glossary, review_submission, submit_book_review, submit_chapter_review,
    sync_glossary, sync_reading_glossary, upload_reviewed_glossary,
};

use crate::domain::sync_config::SyncProject as Role;
use remote::Client;

pub(super) fn ensure_signed_in(db: &str, approved_url: &str) -> Result<()> {
    let mut client = Client::new(db)?;
    if client.endpoint(Role::Auth, false)?.url != approved_url {
        return Err(ORIGIN.into());
    }
    client.prepare(true)?;
    client.user()?;
    Ok(())
}

pub(super) fn personal_grant(
    target: &crate::domain::sync_config::SyncProjectInput,
    login: Option<(&str, &str)>,
    refresh: &str,
) -> Result<ProjectSession> {
    let (action, data) = match login {
        Some((email, password)) => (
            remote::AuthAction::Login,
            json!({"email":email,"password":password}),
        ),
        None if !refresh.is_empty() => (
            remote::AuthAction::Refresh,
            json!({"refresh_token":refresh}),
        ),
        None => return Err(CREDENTIALS.into()),
    };
    let (status, reply) =
        remote::project_request(target, action, Some(data), None, Duration::from_secs(15))?;
    remote::success(status)?;
    ProjectSession::from_grant(&reply, &target.url, refresh)
}
use serde_json::{Value, json};
use std::time::{Duration, Instant};
use values::{field, int, text};

type Result<T> = std::result::Result<T, String>;
const UNCONFIGURED: &str = "community.unconfigured";
const ORIGIN: &str = "community.origin";
const STORAGE: &str = "community.storage";
const STALE: &str = "community.stale";
const BUSY: &str = "community.busy";
const INVALID: &str = "community.invalidResponse";
const REJECTED: &str = "community.rejected";
const SIGNED_OUT: &str = "community.signedOut";
const CREDENTIALS: &str = "community.credentials";
const PARTIAL: &str = "community.partial";
const LIMIT: &str = "community.tooLarge";
const ABSENT: &str = "community.notFound";
const TIMEOUT: &str = "community.timeout";
const UNAVAILABLE: &str = "community.unavailable";
const MAX_RESPONSE: usize = 4 * 1024 * 1024;
const MAX_REQUEST: usize = 2 * 1024 * 1024;
const MAX_ROWS: usize = 1000;

fn config_error(error: String) -> String {
    match error.as_str() {
        "syncConfig.stale" => STALE,
        "syncConfig.review" => "community.review",
        "syncConfig.unconfigured" => UNCONFIGURED,
        _ => STORAGE,
    }
    .into()
}

fn page(limit: i32, offset: i32) -> Result<(usize, usize)> {
    if !(1..=200).contains(&limit) || !(0..=1_000_000).contains(&offset) {
        return Err(REJECTED.into());
    }
    Ok((limit as usize, offset as usize))
}

fn id(value: &str) -> Result<&str> {
    let value = value.trim();
    if value.is_empty() || value.len() > 512 || value.chars().any(char::is_control) {
        return Err(REJECTED.into());
    }
    Ok(value)
}

fn bounded(value: &str, max: usize) -> Result<&str> {
    if value.len() > max || value.contains('\0') {
        return Err(LIMIT.into());
    }
    Ok(value.trim())
}

fn https(value: &str, required: bool) -> Result<&str> {
    let value = value.trim();
    if !required && value.is_empty() {
        return Ok(value);
    }
    nextreader_source_host::policy::validate_public_https_url(value)
        .map_err(|_| "community.url")?;
    Ok(value)
}

fn optional<T>(result: Result<T>) -> Result<Option<T>> {
    match result {
        Ok(value) => Ok(Some(value)),
        Err(error) if matches!(error.as_str(), STALE | STORAGE) => Err(error),
        Err(_) => Ok(None),
    }
}
