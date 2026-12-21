//! Public Community v1 contracts. Project credentials, vendor JSON and
//! private session state remain in the data adapter.
use serde::{Deserialize, Serialize};
pub(crate) mod validation;

#[derive(Clone, Copy, Debug, Default, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum ModerationStatus {
    #[default]
    Pending,
    Approved,
    Rejected,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CommunityLogin {
    pub email: String,
    pub password: String,
    pub username: String,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CommunityProfilePatch {
    pub username: Option<String>,
    pub display_name: Option<String>,
    pub bio: Option<String>,
    pub eth_wallet_address: Option<String>,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CommunityBookDraft {
    pub title: String,
    pub author: String,
    pub description: String,
    pub genres: String,
    pub chapter_title: String,
    pub chapter_content: String,
    pub language: String,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct DiscordDestination {
    pub revision: i64,
    pub url: String,
    pub proxy: bool,
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct DiscordPost {
    pub kind: String,
    pub destination: DiscordDestination,
    pub approved: bool,
    pub title: String,
    pub author: String,
    pub text: String,
    pub character: String,
    pub model: String,
    pub prompt: String,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CommunityArtDraft {
    pub character_name: String,
    pub book_title: String,
    pub image_url: String,
    pub book_author: String,
    pub description: String,
    pub ai_model: String,
    pub prompt: String,
    pub tags: Vec<String>,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CommunitySpend {
    pub item_type: String,
    pub item_id: String,
    pub cost: i64,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CommunityProofDraft {
    pub badge_id: String,
    pub transaction_id: String,
    pub payment_method: String,
    pub proof_image_url: String,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CommunityPluginDraft {
    pub plugin_id: String,
    pub plugin_name: String,
    pub plugin_version: String,
    pub description: String,
    pub monetization_type: String,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CommunityModeration {
    pub target_id: String,
    pub decision: ModerationStatus,
    pub rejection_reason: String,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CommunityAnnouncementDraft {
    pub title: String,
    pub body: String,
    pub discord_url: String,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CommunityReviewDraft {
    pub book_title: String,
    pub chapter_name: Option<String>,
    pub rating: i64,
    pub review_text: String,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CommunityGlossaryDraft {
    pub book_key: String,
    pub book_title: String,
    pub source_term: String,
    pub target_term: String,
    pub term_type: String,
    pub notes: String,
    pub is_public: bool,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct UserBadgeItem {
    pub badge_id: String,
    pub name: String,
    pub description: String,
    pub icon: String,
    pub category: String,
    pub rarity: String,
    pub image_url: String,
    pub kind: String,
    pub earned_at: String,
    pub is_primary: bool,
    pub is_featured: bool,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BadgeCatalogItem {
    pub id: String,
    pub name: String,
    pub description: String,
    pub icon: String,
    pub category: String,
    pub rarity: String,
    pub kind: String,
    pub image_url: String,
    pub price: Option<f64>,
    pub cost_spirit_stones: Option<i64>,
    pub is_available: bool,
    pub is_cosmetic: bool,
    pub is_purchasable: bool,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CloudProfile {
    pub id: String,
    pub email: String,
    pub username: String,
    pub display_name: String,
    pub bio: String,
    pub avatar_url: String,
    pub cover_url: String,
    pub eth_wallet_address: String,
    pub level: i64,
    pub xp: i64,
    pub level_title: String,
    pub spirit_stones: i64,
    pub checkin_streak: i64,
    pub last_checkin_date: String,
    pub is_supporter: bool,
    pub is_admin: bool,
    pub badges: Vec<UserBadgeItem>,
    pub created_at: String,
    pub effective_name: String,
    pub has_developer_access: bool,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ProfileComment {
    pub author: String,
    pub own: bool,
    pub text: String,
    pub likes: u32,
    pub created_at: String,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ProfileSocial {
    pub followers: Option<u32>,
    pub following: Option<u32>,
    pub comments: Option<Vec<ProfileComment>>,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LeaderboardEntry {
    pub user_id: String,
    pub username: String,
    #[serde(default)]
    pub level: u32,
    pub total_reading_time_minutes: i64,
    pub total_chapters_read: i64,
    pub books_completed: i64,
    pub reading_streak: i64,
    pub rank: i64,
    pub has_badge: bool,
    pub badge_type: String,
    pub is_current_user: bool,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ProfileSummary {
    pub hours: u32,
    pub books: u32,
    pub chapters: u32,
    pub streak: u32,
    pub level: u32,
    pub xp: i64,
    pub progress: f64,
}

// IReader ReaderLevel uses whole hours within the current tier as XP.
const HOURS: [i64; 20] = [
    0, 2, 10, 30, 100, 1_000, 2_500, 5_000, 10_000, 20_000,
    40_000, 70_000, 110_000, 160_000, 220_000, 300_000,
    400_000, 520_000, 660_000, 820_000,
];

pub(crate) fn reader_level(minutes: i64) -> u32 {
    HOURS.partition_point(|threshold| *threshold <= minutes.max(0) / 60) as u32
}

impl ProfileSummary {
    pub(crate) fn from_activity(
        stats: &super::statistics::ReadingStatistics,
        account_level: i64,
        account_xp: i64,
    ) -> Self {
        let hours = stats.total_seconds / 3600;
        let reading = reader_level(i64::from(hours) * 60);
        let account = account_level.clamp(1, i64::from(i32::MAX));
        let (level, xp, progress) = if i64::from(reading) >= account {
            let start = HOURS[reading as usize - 1];
            let next = HOURS.get(reading as usize).copied().unwrap_or(start + 200_000);
            let xp = i64::from(hours) - start;
            (reading, xp, xp as f64 / (next - start) as f64)
        } else {
            // Supabase gamification awards cumulative XP at 50*L*(L-1).
            let start = 50.0 * account as f64 * (account - 1) as f64;
            let progress = (account_xp as f64 - start) / (100.0 * account as f64);
            (account as u32, account_xp.max(0), progress)
        };
        Self {
            hours,
            books: stats.books,
            chapters: stats.chapters,
            streak: stats.current_streak,
            level,
            xp,
            progress: progress.clamp(0.0, 1.0),
        }
    }
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DonationLeaderboardEntry {
    pub user_id: String,
    pub username: String,
    pub total_donation_amount: f64,
    pub badge_count: i64,
    pub rank: i64,
    pub highest_badge_rarity: String,
    pub avatar_url: String,
    pub is_current_user: bool,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CommunityBookItem {
    pub id: String,
    pub title: String,
    pub author: String,
    pub description: String,
    pub cover: String,
    pub genres: Vec<String>,
    pub status: String,
    pub original_language: String,
    pub available_languages: Vec<String>,
    pub contributor_id: String,
    pub contributor_name: String,
    pub view_count: i64,
    pub chapter_count: i64,
    pub last_updated_ms: i64,
    pub created_at_ms: i64,
    pub is_approved: bool,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CommunityChapterItem {
    pub id: String,
    pub book_id: String,
    pub name: String,
    pub number: f64,
    pub content: String,
    pub language: String,
    pub translator_name: String,
    pub rating: f64,
    pub rating_count: i64,
    pub created_at_ms: i64,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CharacterArtItem {
    pub id: String,
    pub character_name: String,
    pub book_title: String,
    pub book_author: String,
    pub description: String,
    pub image_url: String,
    pub thumbnail_url: String,
    pub submitter_id: String,
    pub submitter_username: String,
    pub ai_model: String,
    pub prompt: String,
    pub likes_count: i64,
    pub status: ModerationStatus,
    pub submitted_at_ms: i64,
    pub is_featured: bool,
    pub tags: Vec<String>,
    pub rejection_reason: String,
    pub liked_by_me: bool,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FeaturePluginItem {
    pub id: String,
    pub name: String,
    pub version: String,
    pub version_code: i64,
    pub description: String,
    pub author_name: String,
    pub kind: String,
    pub download_url: String,
    pub icon_url: String,
    pub min_i_reader_version: String,
    pub platforms: Vec<String>,
    pub monetization_type: String,
    pub price: Option<f64>,
    pub currency: String,
    pub featured: bool,
    pub tags: Vec<String>,
    pub file_size: i64,
    pub checksum: String,
    pub is_free: bool,
    pub filter_type: String,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SpiritStoneTransaction {
    pub id: String,
    pub amount: i64,
    pub kind: String,
    pub description: String,
    pub reference_id: String,
    pub created_at: String,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DailyCheckinResult {
    pub already_claimed: bool,
    pub streak_day: i64,
    pub reward: i64,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PaymentProofItem {
    pub id: String,
    pub user_id: String,
    pub badge_id: String,
    pub transaction_id: String,
    pub payment_method: String,
    pub proof_image_url: String,
    pub status: ModerationStatus,
    pub submitted_at: String,
    pub reviewed_at: String,
    pub reviewed_by: String,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DeveloperPluginItem {
    pub id: String,
    pub developer_id: String,
    pub plugin_id: String,
    pub plugin_name: String,
    pub plugin_version: String,
    pub description: String,
    pub monetization_type: String,
    pub price: Option<f64>,
    pub currency: String,
    pub max_grants: i64,
    pub is_published: bool,
    pub created_at: String,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AdminUserItem {
    pub id: String,
    pub email: String,
    pub username: String,
    pub created_at: String,
    pub is_admin: bool,
    pub is_supporter: bool,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CommunityAnnouncementItem {
    pub id: String,
    pub title: String,
    pub body: String,
    pub discord_message_url: String,
    pub posted_at: String,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscordLiveStatus {
    pub guild_name: String,
    pub online_count: i64,
    pub invite_url: String,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteBookReviewItem {
    pub id: String,
    pub user_id: String,
    pub book_title: String,
    pub rating: i64,
    pub review_text: String,
    pub username: String,
    pub helpful_count: i64,
    pub created_at: String,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteChapterReviewItem {
    pub id: String,
    pub user_id: String,
    pub book_title: String,
    pub chapter_name: String,
    pub rating: i64,
    pub review_text: String,
    pub username: String,
    pub created_at: String,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteGlossaryEntry {
    pub id: String,
    pub book_key: String,
    pub book_title: String,
    pub source_term: String,
    pub target_term: String,
    pub term_type: String,
    pub notes: String,
    pub source_language: String,
    pub target_language: String,
    pub is_public: bool,
    pub upvotes: i64,
    pub is_verified: bool,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteAchievementItem {
    pub id: String,
    pub name: String,
    pub description: String,
    pub icon: String,
    pub category: String,
    pub tier: String,
    pub metric: String,
    pub threshold: i64,
    pub reward_xp: i64,
    pub reward_stones: i64,
    pub progress: i64,
    pub is_completed: bool,
    pub earned_at: String,
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CommunityHubSnapshot {
    pub supabase_configured: bool,
    pub supabase_url: String,
    pub profile: Option<CloudProfile>,
    pub discord_status: Option<DiscordLiveStatus>,
    pub announcements: Vec<CommunityAnnouncementItem>,
    pub issue: Option<String>,
    pub origin_mismatch: bool,
}

// Many responses include private names, correspondence or payment details.
macro_rules! redacted {
    ($($kind:ty),+ $(,)?) => {$(
        impl std::fmt::Debug for $kind {
            fn fmt(&self,f:&mut std::fmt::Formatter<'_>)->std::fmt::Result {
                f.debug_struct(stringify!($kind)).finish_non_exhaustive()
            }
        }
    )+};
}
redacted!(
    CommunityLogin,
    CommunityProfilePatch,
    CommunityBookDraft,
    CommunityArtDraft,
    CommunitySpend,
    CommunityProofDraft,
    CommunityPluginDraft,
    CommunityModeration,
    CommunityAnnouncementDraft,
    CommunityReviewDraft,
    CommunityGlossaryDraft,
    UserBadgeItem,
    BadgeCatalogItem,
    CloudProfile,
    ProfileComment,
    ProfileSocial,
    ProfileSummary,
    LeaderboardEntry,
    DonationLeaderboardEntry,
    CommunityBookItem,
    CommunityChapterItem,
    CharacterArtItem,
    FeaturePluginItem,
    SpiritStoneTransaction,
    DailyCheckinResult,
    PaymentProofItem,
    DeveloperPluginItem,
    AdminUserItem,
    CommunityAnnouncementItem,
    DiscordLiveStatus,
    RemoteBookReviewItem,
    RemoteChapterReviewItem,
    RemoteGlossaryEntry,
    RemoteAchievementItem,
    CommunityHubSnapshot
);
