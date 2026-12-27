//! Public content may be read anonymously when the credential store is unavailable.
//! Account operations must finish the one-time secure migration before use.
use super::{ServerState, api, b64, collection_lock, encode, opt_string, platform, typed};
use serde_json::{Map, Value};

const REJECTED: &str = "community.rejected";

pub(super) fn dispatch(
    state: &ServerState,
    method: &str,
    params: &Map<String, Value>,
) -> Result<Value, String> {
    match method {
        "community_discord_online"
        | "community_profile_summary"
        | "community_plugins"
        | "community_artwork"
        | "community_art_detail"
        | "community_reset_password"
        | "community_reset_password_at"
        | "community_discord_message"
        | "community_discord_image"
        | "community_discord_destination"
        | "community_discord_post" => {
            drop(collection_lock(state).map_err(|_| "community.storage")?);
        }
        "community_hub"
        | "community_reading_leaderboard"
        | "community_donation_leaderboard"
        | "community_books"
        | "community_chapters"
        | "community_chapter_content"
        | "community_art"
        | "community_art_for_book"
        | "community_badges"
        | "community_book_reviews"
        | "community_chapter_reviews"
        | "community_achievements"
        | "community_public_glossary" => {
            let _ = platform::prepare_cloud_service(state);
        }
        _ => platform::prepare_cloud_service(state).map_err(|_| "community.storage")?,
    }
    let db = state.db_path();
    match method {
        "community_hub" => encode(api::community_hub(db)?),
        "community_own_donation" => encode(api::community_own_donation(
            db,
            typed(params, "profileId").map_err(|_| REJECTED)?,
        )?),
        "community_own_rank" => encode(api::community_own_rank(
            db,
            typed(params, "profileId").map_err(|_| REJECTED)?,
        )?),
        "community_discord_online" => encode(api::community_discord_online(db)?),
        "community_profile_summary" => encode(api::community_profile_summary(
            db,
            typed(params, "today").map_err(|_| REJECTED)?,
            typed(params, "accountLevel").map_err(|_| REJECTED)?,
            typed(params, "accountXp").map_err(|_| REJECTED)?,
        )?),
        "community_profile_social" => encode(api::community_profile_social(
            db,
            typed(params, "profileId").map_err(|_| REJECTED)?,
        )?),
        "community_post_profile_comment" => encode(api::community_post_profile_comment(
            db,
            typed(params, "profileId").map_err(|_| REJECTED)?,
            typed(params, "text").map_err(|_| REJECTED)?,
            typed(params, "approved").map_err(|_| REJECTED)?,
        )?),
        "community_profile_avatar" => encode(b64(api::community_profile_avatar(
            db,
            typed(params, "profileId").map_err(|_| REJECTED)?,
            typed(params, "url").map_err(|_| REJECTED)?,
            typed(params, "approved").map_err(|_| REJECTED)?,
        )?)),
        "community_profile_cover" => encode(b64(api::community_profile_cover(
            db,
            typed(params, "profileId").map_err(|_| REJECTED)?,
            typed(params, "url").map_err(|_| REJECTED)?,
            typed(params, "approved").map_err(|_| REJECTED)?,
        )?)),
        "community_profile" => encode(api::community_profile(
            db,
            typed(params, "forceRefresh").map_err(|_| REJECTED)?,
        )?),
        "community_sign_in" => encode(api::community_sign_in(
            db,
            typed(params, "input").map_err(|_| REJECTED)?,
        )?),
        "community_login_at" => encode(api::community_login_at(
            db,
            typed(params, "input").map_err(|_| REJECTED)?,
            typed(params, "signup").map_err(|_| REJECTED)?,
            typed(params, "revision").map_err(|_| REJECTED)?,
            typed(params, "approvedUrl").map_err(|_| REJECTED)?,
        )?),
        "community_sign_up" => encode(api::community_sign_up(
            db,
            typed(params, "input").map_err(|_| REJECTED)?,
        )?),
        "community_sign_out" => encode(api::community_sign_out(db)?),
        "community_change_password" => encode(api::community_change_password(
            db,
            typed(params, "profileId").map_err(|_| REJECTED)?,
            typed(params, "currentPassword").map_err(|_| REJECTED)?,
            typed(params, "newPassword").map_err(|_| REJECTED)?,
        )?),
        "community_reset_password" => encode(api::community_reset_password(
            db,
            typed(params, "email").map_err(|_| REJECTED)?,
        )?),
        "community_reset_password_at" => encode(api::community_reset_password_at(
            db,
            typed(params, "email").map_err(|_| REJECTED)?,
            typed(params, "revision").map_err(|_| REJECTED)?,
            typed(params, "approvedUrl").map_err(|_| REJECTED)?,
        )?),
        "community_update_profile" => encode(api::community_update_profile(
            db,
            typed(params, "input").map_err(|_| REJECTED)?,
        )?),
        "community_reading_leaderboard" => encode(api::community_reading_leaderboard(
            db,
            typed(params, "limit").map_err(|_| REJECTED)?,
            typed(params, "offset").map_err(|_| REJECTED)?,
        )?),
        "community_donation_leaderboard" => encode(api::community_donation_leaderboard(
            db,
            typed(params, "limit").map_err(|_| REJECTED)?,
            typed(params, "offset").map_err(|_| REJECTED)?,
        )?),
        "community_sync_reviewed_reading_stats" => {
            encode(api::community_sync_reviewed_reading_stats(
                db,
                typed(params, "today").map_err(|_| REJECTED)?,
                typed(params, "approved").map_err(|_| REJECTED)?,
                typed(params, "speedApproved").map_err(|_| REJECTED)?,
                typed(params, "approval").map_err(|_| REJECTED)?,
            )?)
        }
        "community_sync_reading_stats_with_speed" => {
            encode(api::community_sync_reading_stats_with_speed(
                db,
                typed(params, "today").map_err(|_| REJECTED)?,
                typed(params, "approved").map_err(|_| REJECTED)?,
                typed(params, "speedApproved").map_err(|_| REJECTED)?,
            )?)
        }
        "community_sync_reading_stats" => encode(api::community_sync_reading_stats(
            db,
            typed(params, "today").map_err(|_| REJECTED)?,
            typed(params, "approved").map_err(|_| REJECTED)?,
        )?),
        "community_books" => encode(api::community_books(
            db,
            opt_string(params, "query").map_err(|_| REJECTED)?,
            typed(params, "limit").map_err(|_| REJECTED)?,
        )?),
        "community_chapters" => encode(api::community_chapters(
            db,
            typed(params, "bookId").map_err(|_| REJECTED)?,
        )?),
        "community_chapter_content" => encode(api::community_chapter_content(
            db,
            typed(params, "chapterId").map_err(|_| REJECTED)?,
        )?),
        "community_publish_book" => encode(api::community_publish_book(
            db,
            typed(params, "input").map_err(|_| REJECTED)?,
        )?),
        "community_rate_chapter" => encode(api::community_rate_chapter(
            db,
            typed(params, "chapterId").map_err(|_| REJECTED)?,
            typed(params, "rating").map_err(|_| REJECTED)?,
        )?),
        "community_art" => encode(api::community_art(
            db,
            typed(params, "limit").map_err(|_| REJECTED)?,
        )?),
        "community_discord_destination" => encode(api::community_discord_destination(db)?),
        "community_discord_message" => encode(api::community_discord_message(
            typed(params, "kind").map_err(|_| REJECTED)?,
            typed(params, "username").map_err(|_| REJECTED)?,
            typed(params, "title").map_err(|_| REJECTED)?,
            typed(params, "detail").map_err(|_| REJECTED)?,
            typed(params, "number").map_err(|_| REJECTED)?,
            typed(params, "titles").map_err(|_| REJECTED)?,
        )?),
        "community_discord_image" => encode(b64(api::community_discord_image(
            super::bytes(params, "image").map_err(|_| REJECTED)?,
        )?)),
        "community_discord_post" => encode(api::community_discord_post(
            db,
            typed(params, "post").map_err(|_| REJECTED)?,
            super::bytes(params, "image").map_err(|_| REJECTED)?,
        )?),
        "community_art_for_book" => encode(api::community_art_for_book(
            db,
            typed(params, "bookTitle").map_err(|_| REJECTED)?,
            typed(params, "approved").map_err(|_| REJECTED)?,
        )?),
        "community_art_detail" => encode(b64(api::community_art_detail(
            db,
            typed(params, "artId").map_err(|_| REJECTED)?,
            typed(params, "approvedUrl").map_err(|_| REJECTED)?,
            typed(params, "approved").map_err(|_| REJECTED)?,
        )?)),
        "community_report_art" => encode(api::community_report_art(
            db,
            typed(params, "artId").map_err(|_| REJECTED)?,
            typed(params, "reason").map_err(|_| REJECTED)?,
            typed(params, "approved").map_err(|_| REJECTED)?,
        )?),
        "community_artwork" => encode(b64(api::community_artwork(
            db,
            typed(params, "artId").map_err(|_| REJECTED)?,
        )?)),
        "community_submit_art" => encode(api::community_submit_art(
            db,
            typed(params, "input").map_err(|_| REJECTED)?,
        )?),
        "community_toggle_like" => encode(api::community_toggle_like(
            db,
            typed(params, "artId").map_err(|_| REJECTED)?,
        )?),
        "community_plugins" => encode(api::community_plugins(db)?),
        "community_badges" => encode(api::community_badges(db)?),
        "community_transactions" => encode(api::community_transactions(
            db,
            typed(params, "limit").map_err(|_| REJECTED)?,
        )?),
        "community_check_in" => encode(api::community_check_in(db)?),
        "community_claim_check_in" => encode(api::community_claim_check_in(
            db,
            typed(params, "approval").map_err(|_| REJECTED)?,
        )?),
        "community_titles" => encode(api::community_titles(db)?),
        "community_equip_title" => encode(api::community_equip_title(
            db,
            typed(params, "scope").map_err(|_| REJECTED)?,
            typed(params, "titleId").map_err(|_| REJECTED)?,
        )?),
        "community_purchase_title" => encode(api::community_purchase_title(
            db,
            typed(params, "scope").map_err(|_| REJECTED)?,
            typed(params, "titleId").map_err(|_| REJECTED)?,
            typed(params, "cost").map_err(|_| REJECTED)?,
        )?),
        "community_spend" => encode(api::community_spend(
            db,
            typed(params, "input").map_err(|_| REJECTED)?,
        )?),
        "community_submit_proof" => encode(api::community_submit_proof(
            db,
            typed(params, "input").map_err(|_| REJECTED)?,
        )?),
        "community_developer_plugins" => encode(api::community_developer_plugins(db)?),
        "community_register_plugin" => encode(api::community_register_plugin(
            db,
            typed(params, "input").map_err(|_| REJECTED)?,
        )?),
        "community_pending_proofs" => encode(api::community_pending_proofs(db)?),
        "community_review_proof" => encode(api::community_review_proof(
            db,
            typed(params, "input").map_err(|_| REJECTED)?,
        )?),
        "community_pending_art" => encode(api::community_pending_art(db)?),
        "community_review_art" => encode(api::community_review_art(
            db,
            typed(params, "input").map_err(|_| REJECTED)?,
        )?),
        "community_admin_users" => encode(api::community_admin_users(
            db,
            opt_string(params, "search").map_err(|_| REJECTED)?,
            typed(params, "limit").map_err(|_| REJECTED)?,
        )?),
        "community_assign_badge" => encode(api::community_assign_badge(
            db,
            typed(params, "userId").map_err(|_| REJECTED)?,
            typed(params, "badgeId").map_err(|_| REJECTED)?,
        )?),
        "community_announce" => encode(api::community_announce(
            db,
            typed(params, "input").map_err(|_| REJECTED)?,
        )?),
        "community_book_reviews" => encode(api::community_book_reviews(
            db,
            typed(params, "bookTitle").map_err(|_| REJECTED)?,
        )?),
        "community_review_submission" => encode(api::community_review_submission(
            db,
            typed(params, "kind").map_err(|_| REJECTED)?,
        )?),
        "community_review_publication" => encode(api::community_review_publication(
            db,
            typed(params, "input").map_err(|_| REJECTED)?,
        )?),
        "community_publish_book_review" => encode(api::community_publish_book_review(
            db,
            typed(params, "input").map_err(|_| REJECTED)?,
            typed(params, "approval").map_err(|_| REJECTED)?,
        )?),
        "community_publish_chapter_review" => encode(api::community_publish_chapter_review(
            db,
            typed(params, "input").map_err(|_| REJECTED)?,
            typed(params, "approval").map_err(|_| REJECTED)?,
        )?),
        "community_submit_book_review" => encode(api::community_submit_book_review(
            db,
            typed(params, "input").map_err(|_| REJECTED)?,
        )?),
        "community_chapter_reviews" => encode(api::community_chapter_reviews(
            db,
            typed(params, "bookTitle").map_err(|_| REJECTED)?,
        )?),
        "community_submit_chapter_review" => encode(api::community_submit_chapter_review(
            db,
            typed(params, "input").map_err(|_| REJECTED)?,
        )?),
        "community_public_glossary" => encode(api::community_public_glossary(
            db,
            opt_string(params, "bookKey").map_err(|_| REJECTED)?,
        )?),
        "community_my_glossary" => encode(api::community_my_glossary(db)?),
        "community_sync_glossary" => encode(api::community_sync_glossary(
            db,
            typed(params, "input").map_err(|_| REJECTED)?,
        )?),
        "community_achievements" => encode(api::community_achievements(db)?),
        "community_evaluate_reviewed_achievements" => {
            encode(api::community_evaluate_reviewed_achievements(
                db,
                typed(params, "approval").map_err(|_| REJECTED)?,
            )?)
        }
        "community_evaluate_achievements" => encode(api::community_evaluate_achievements(db)?),
        "community_review_reading_glossary" => encode(api::community_review_reading_glossary(
            db,
            typed(params, "revision").map_err(|_| REJECTED)?,
            typed(params, "configRevision").map_err(|_| REJECTED)?,
            typed(params, "approvedUrl").map_err(|_| REJECTED)?,
        )?),
        "community_upload_reviewed_glossary" => encode(api::community_upload_reviewed_glossary(
            db,
            typed(params, "revision").map_err(|_| REJECTED)?,
            typed(params, "configRevision").map_err(|_| REJECTED)?,
            typed(params, "approvedUrl").map_err(|_| REJECTED)?,
            typed(params, "approval").map_err(|_| REJECTED)?,
            typed(params, "selected").map_err(|_| REJECTED)?,
        )?),
        "community_sync_reading_glossary" => encode(api::community_sync_reading_glossary(
            db,
            typed(params, "revision").map_err(|_| REJECTED)?,
            typed(params, "configRevision").map_err(|_| REJECTED)?,
            typed(params, "approvedUrl").map_err(|_| REJECTED)?,
        )?),
        _ => Err(REJECTED.into()),
    }
}
