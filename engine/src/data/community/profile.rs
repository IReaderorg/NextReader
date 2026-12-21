//! Public hub, verified account projection and short-lived profile cache.
use super::{
    remote::{self, Select},
    session::Stamp,
    values::{default_text, safe_url},
    *,
};
use crate::domain::community::{
    CloudProfile, CommunityAnnouncementItem, CommunityHubSnapshot, DiscordLiveStatus, ProfileComment,
    ProfileSocial, UserBadgeItem,
};
use std::collections::VecDeque;
use std::sync::Mutex;
use std::sync::atomic::{AtomicUsize, Ordering};

const WIDGET: &str = "https://discord.com/api/guilds/924642990314627143/widget.json";
const FRESH: Duration = Duration::from_secs(60);
struct Cached {
    stamp: Stamp,
    revision: i64,
    saved: Instant,
    profile: CloudProfile,
}
static PROFILES: Mutex<VecDeque<Cached>> = Mutex::new(VecDeque::new());
static INVALIDATIONS: AtomicUsize = AtomicUsize::new(0);

pub(super) fn invalidate(client: &Client<'_>) {
    if let Some(stamp) = client.vault.as_ref().and_then(|v| v.stamp)
        && let Ok(mut cache) = PROFILES.lock()
    {
        INVALIDATIONS.fetch_add(1, Ordering::Relaxed);
        cache.retain(|entry| entry.stamp != stamp);
    }
}

fn badge(row: &Value) -> Option<UserBadgeItem> {
    let nested = row["badges"].is_object();
    let data = if nested { &row["badges"] } else { row };
    let read = |key: &str| {
        if nested {
            field(data, key)
        } else {
            field(data, &format!("badge_{key}")).or_else(|| field(data, key))
        }
    };
    let id = read("id")?;
    Some(UserBadgeItem {
        badge_id: id.into(),
        name: read("name").unwrap_or(id).into(),
        description: read("description").unwrap_or_default().into(),
        icon: read("icon").unwrap_or_default().into(),
        category: read("category").unwrap_or("general").into(),
        rarity: read("rarity").unwrap_or("common").into(),
        image_url: safe_url(read("image_url").unwrap_or_default()),
        kind: read("type").unwrap_or("ACHIEVEMENT").into(),
        earned_at: text(row, "earned_at"),
        is_primary: row["is_primary"] == true,
        is_featured: row["is_featured"] == true,
    })
}

fn user_badges(client: &Client<'_>, user: &str) -> Result<Vec<UserBadgeItem>> {
    if !client.accepts(Role::Badges) {
        return Ok(Vec::new());
    }
    let rpc = optional(client.rpc(remote::GET_BADGES, json!({"p_user_id":user})))?;
    let rows = if let Some(value @ Value::Array(_)) = rpc {
        values::rows(value)?
    } else {
        optional(
            Select::new(remote::USER_BADGES)
                .fields("*,badges!inner(id,name,description,icon,category,rarity,image_url,type)")
                .eq("user_id", user)
                .load(client),
        )?
        .unwrap_or_default()
    };
    Ok(rows.iter().filter_map(badge).collect())
}

pub(super) fn hydrate(client: &Client<'_>) -> Result<CloudProfile> {
    let revision = INVALIDATIONS.load(Ordering::Relaxed);
    let session = client.session().ok_or(SIGNED_OUT)?;
    let user = &session.user_id;
    let rows = Select::new(remote::USERS)
        .eq("id", user)
        .limit(1)
        .load(client)?;
    let row = match rows.as_slice() {
        [] => &Value::Null,
        [row] if field(row, "id") == Some(user.as_str()) => row,
        _ => return Err(INVALID.into()),
    };
    let badges = user_badges(client, user)?;
    // A cached profile or user-editable metadata never grants admin access.
    let admin = optional(client.rpc(remote::IS_ADMIN, json!({"p_user_id":user})))?;
    let is_admin = admin
        .is_some_and(|v| v == true || v.as_str().is_some_and(|s| s.eq_ignore_ascii_case("true")));
    let has_developer_access = is_admin
        || badges.iter().any(|b| {
            b.badge_id.to_ascii_lowercase().contains("dev")
                || b.category.eq_ignore_ascii_case("contributor")
        });
    let email = default_text(row, "email", &session.email);
    let username = text(row, "username");
    let display_name = text(row, "display_name");
    let effective_name = [
        display_name.trim(),
        username.trim(),
        email.split('@').next().unwrap_or_default().trim(),
    ]
    .into_iter()
    .find(|s| !s.is_empty())
    .unwrap_or_default()
    .to_owned();
    let (active_title_id, active_title_name) =
        titles::equipped(client, field(row, "active_title_id"))?;
    let profile = CloudProfile {
        id: user.clone(),
        email,
        username,
        display_name,
        effective_name,
        bio: text(row, "bio"),
        avatar_url: safe_url(&text(row, "avatar_url")),
        cover_url: safe_url(&text(row, "cover_image_url")),
        eth_wallet_address: text(row, "eth_wallet_address"),
        level: values::integer(&row["level"]).unwrap_or(1),
        xp: int(row, "xp"),
        level_title: text(row, "level_title"),
        active_title_id,
        active_title_name,
        spirit_stones: int(row, "spirit_stones"),
        checkin_streak: int(row, "checkin_streak"),
        last_checkin_date: text(row, "last_checkin_date"),
        is_supporter: row["is_supporter"] == true,
        is_admin,
        has_developer_access,
        badges,
        created_at: text(row, "created_at"),
    };
    client.current()?;
    if let Some(stamp) = client.vault.as_ref().and_then(|v| v.stamp)
        && let Ok(mut cache) = PROFILES.lock()
    {
        // A refresh begun before an equip must not repopulate the cache
        // with the previous title after the shop has returned.
        if revision != INVALIDATIONS.load(Ordering::Relaxed) {
            return Ok(profile);
        }
        cache.retain(|entry| entry.stamp != stamp && entry.saved.elapsed() < FRESH);
        if cache.len() >= 8 {
            cache.pop_front();
        }
        cache.push_back(Cached {
            stamp,
            revision: client.config.revision,
            saved: Instant::now(),
            profile: profile.clone(),
        });
    }
    Ok(profile)
}

pub fn profile(db: &str, force_refresh: bool) -> Result<Option<CloudProfile>> {
    let mut client = Client::new(db)?;
    if !client.has_auth() {
        return Ok(None);
    }
    client.prepare(true)?;
    if client.session().is_none() {
        return Ok(None);
    }
    if !force_refresh
        && let Some(stamp) = client.vault.as_ref().and_then(|v| v.stamp)
        && let Some(snapshot) = PROFILES.lock().ok().and_then(|cache| {
            cache
                .iter()
                .find(|e| {
                    e.stamp == stamp
                        && e.revision == client.config.revision
                        && e.saved.elapsed() < FRESH
                })
                .map(|e| e.profile.clone())
        })
    {
        client.current()?;
        return Ok(Some(snapshot));
    }
    hydrate(&client).map(Some)
}

pub(super) fn own_profile<'a>(db: &'a str, expected: &str) -> Result<Client<'a>> {
    let client = Client::signed(db, Role::Auth)?;
    if client.user()? != expected {
        return Err(STALE.into());
    }
    Ok(client)
}

/// Never fetch avatar URLs supplied directly by a caller. The signed-in
/// account must still have the exact address the reader just approved.
pub fn profile_avatar(db: &str, profile_id: &str, url: &str, approved: bool) -> Result<Vec<u8>> {
    if !approved {
        return Err("community.consent".into());
    }
    let url = https(bounded(url, 4096)?, true)?;
    let client = own_profile(db, profile_id)?;
    let rows = Select::new(remote::USERS)
        .fields("id,avatar_url")
        .eq("id", profile_id)
        .limit(1)
        .load(&client)?;
    let row = rows.first().ok_or(ABSENT)?;
    if field(row, "id") != Some(profile_id)
        || field(row, "avatar_url").map(str::trim) != Some(url)
    {
        return Err(STALE.into());
    }
    let bytes = client.external(url, 4 * 1024 * 1024, Duration::from_secs(15))?;
    crate::data::cover::thumbnail(&bytes).map_err(|_| INVALID.into())
}

pub fn profile_social(db: &str, profile_id: &str) -> Result<ProfileSocial> {
    let client = own_profile(db, profile_id)?;
    // Select only the reader's own ID. No fan-out requests for other profiles.
    let count = |column: &'static str| -> Result<u32> {
        let rows = Select::new(remote::FOLLOWS)
            .fields(column)
            .eq(column, profile_id)
            .limit(1000)
            .load(&client)?;
        if rows.iter().any(|row| field(row, column) != Some(profile_id)) {
            return Err(INVALID.into());
        }
        Ok(rows.len() as u32)
    };
    let followers = optional(count("following_id"))?;
    let following = optional(count("follower_id"))?;
    let comments = optional(Select::new(remote::COMMENTS)
        .fields("profile_user_id,commenter_id,comment_text,likes_count,created_at,author:users!profile_comments_commenter_id_fkey(username,display_name,is_public_profile)")
        .eq("profile_user_id", profile_id)
        .order("created_at.desc")
        .limit(20)
        .load(&client))?
        .map(|rows| {
            rows.iter().filter_map(|row| {
                if field(row, "profile_user_id") != Some(profile_id) {
                    return None;
                }
                let own = field(row, "commenter_id")? == profile_id;
                let author = &row["author"];
                let name = if own || author["is_public_profile"] == true {
                    field(author, "display_name").or_else(|| field(author, "username"))
                } else {
                    None
                };
                let body = field(row, "comment_text")?;
                if body.chars().count() > 500 {
                    return None;
                }
                Some(ProfileComment {
                    author: name.unwrap_or_default().chars().take(128).collect(),
                    own,
                    text: body.into(),
                    likes: u32::try_from(int(row, "likes_count")).unwrap_or_default(),
                    created_at: text(row, "created_at"),
                })
            }).collect()
        });
    client.current()?;
    if followers.is_none() && following.is_none() && comments.is_none() {
        return Err(UNAVAILABLE.into());
    }
    Ok(ProfileSocial { followers, following, comments })
}

pub fn post_profile_comment(
    db: &str,
    profile_id: &str,
    text: &str,
    approved: bool,
) -> Result<()> {
    if !approved {
        return Err("community.consent".into());
    }
    let body = bounded(text, 2000)?;
    if body.is_empty() || body.chars().count() > 500 {
        return Err(REJECTED.into());
    }
    let client = own_profile(db, profile_id)?;
    client.insert(remote::COMMENTS, json!({
        "profile_user_id": profile_id,
        "commenter_id": client.user()?,
        "comment_text": body,
    }), None, false)?;
    Ok(())
}

// The fixed public widget is also part of the hub response. When navigating
// from Hub to Profile only its recent count is needed, never another download
// of the full widget or a copy of the names returned with that response.
static PRESENCE: Mutex<Option<(Instant, i64)>> = Mutex::new(None);

pub fn discord_online(db: &str) -> Result<Option<i64>> {
    if let Ok(recent) = PRESENCE.lock()
        && let Some((saved, count)) = *recent
        && saved.elapsed() < FRESH
    {
        return Ok(Some(count));
    }
    Ok(optional(widget(&Client::new(db)?))?.map(|status| status.online_count))
}

fn widget(client: &Client<'_>) -> Result<DiscordLiveStatus> {
    let data = remote::decode(&client.external(WIDGET, 512 * 1024, Duration::from_secs(6))?)?;
    let online_count = values::integer(&data["presence_count"])
        .filter(|n| *n >= 0)
        .ok_or(INVALID)?;
    if let Ok(mut recent) = PRESENCE.lock() {
        *recent = Some((Instant::now(), online_count));
    }
    Ok(DiscordLiveStatus {
        guild_name: text(&data, "name"),
        online_count,
        invite_url: safe_url(&text(&data, "instant_invite")),
    })
}

fn announcement(row: &Value) -> Option<CommunityAnnouncementItem> {
    let title = text(row, "title");
    let body = text(row, "body");
    if title.is_empty() && body.is_empty() {
        return None;
    }
    Some(CommunityAnnouncementItem {
        id: field(row, "id")?.into(),
        title,
        body,
        discord_message_url: safe_url(&text(row, "discord_message_url")),
        posted_at: text(row, "posted_at"),
    })
}

pub fn hub(db: &str) -> Result<CommunityHubSnapshot> {
    let mut client = Client::new(db)?;
    let mut view = CommunityHubSnapshot {
        discord_status: optional(widget(&client))?,
        ..Default::default()
    };
    if !client.has_auth() {
        return Ok(view);
    }
    view.supabase_configured = true;
    view.supabase_url = client.endpoint(Role::Auth, false)?.url.clone();
    view.origin_mismatch = client
        .config
        .projects
        .iter()
        .any(|p| !client.accepts(p.project));
    let identity = client.prepare(true).and_then(|_| {
        if client.session().is_some() {
            hydrate(&client).map(Some)
        } else {
            Ok(None)
        }
    });
    match identity {
        Ok(profile) => view.profile = profile,
        Err(error) => view.issue = Some(error),
    }
    if view.issue.is_none() {
        view.issue = client.vault.as_ref().and_then(|v| v.issue.clone())
    }
    if view.issue.is_none() && view.origin_mismatch {
        view.issue = Some(ORIGIN.into())
    }
    let rows = optional(
        Select::new(remote::ANNOUNCEMENTS)
            .order("posted_at.desc")
            .limit(10)
            .load(&client),
    )?
    .unwrap_or_default();
    view.announcements = rows.iter().filter_map(announcement).collect();
    client.current()?;
    Ok(view)
}
