//! Moderation never trusts a cached role or user-provided account ID.
use super::{
    remote::{self, Select},
    *,
};
use crate::domain::community::{
    AdminUserItem, CharacterArtItem, CommunityAnnouncementDraft, CommunityModeration,
    ModerationStatus, PaymentProofItem,
};

fn verified(db: &str, project: Role) -> Result<Client<'_>> {
    let client = Client::signed(db, project)?;
    if !profile::hydrate(&client)?.is_admin {
        return Err("community.adminOnly".into());
    }
    Ok(client)
}

fn decision(value: ModerationStatus) -> Result<&'static str> {
    match value {
        ModerationStatus::Approved => Ok("APPROVED"),
        ModerationStatus::Rejected => Ok("REJECTED"),
        ModerationStatus::Pending => Err(REJECTED.into()),
    }
}

fn receipt(response: Value, target: &str, expected: ModerationStatus) -> Result<Value> {
    match response {
        Value::Array(rows) if rows.is_empty() => Err("community.conflict".into()),
        Value::Array(mut rows)
            if rows.len() == 1
                && field(&rows[0], "id") == Some(target)
                && values::status(&rows[0]) == expected =>
        {
            Ok(rows.swap_remove(0))
        }
        _ => Err(PARTIAL.into()),
    }
}

fn proof(row: &Value) -> Option<PaymentProofItem> {
    Some(PaymentProofItem {
        id: field(row, "id")?.into(),
        user_id: text(row, "user_id"),
        badge_id: text(row, "badge_id"),
        transaction_id: text(row, "transaction_id"),
        payment_method: text(row, "payment_method"),
        proof_image_url: values::safe_url(&text(row, "proof_image_url")),
        status: values::status(row),
        submitted_at: text(row, "submitted_at"),
        reviewed_at: text(row, "reviewed_at"),
        reviewed_by: text(row, "reviewed_by"),
    })
}

pub fn pending_proofs(db: &str) -> Result<Vec<PaymentProofItem>> {
    let admin = verified(db, Role::Badges)?;
    let rows = Select::new(remote::PROOFS)
        .eq("status", "PENDING")
        .order("submitted_at.desc")
        .load(&admin)?;
    Ok(rows.iter().filter_map(proof).collect())
}

pub fn review_proof(db: &str, input: CommunityModeration) -> Result<()> {
    let target = id(&input.target_id)?;
    let status = decision(input.decision)?;
    let admin = verified(db, Role::Badges)?;
    let response = admin.review_pending(
        remote::PROOFS,
        target,
        json!({
            "status":status,"reviewed_by":admin.user()?,"reviewed_at":values::timestamp()
        }),
    )?;
    let accepted = receipt(response, target, input.decision)?;
    if input.decision == ModerationStatus::Approved {
        let user = id(field(&accepted, "user_id").ok_or(PARTIAL)?).map_err(|_| PARTIAL)?;
        let badge = id(field(&accepted, "badge_id").ok_or(PARTIAL)?).map_err(|_| PARTIAL)?;
        admin
            .rpc(remote::GRANT, json!({"p_user_id":user,"p_badge_id":badge}))
            .map_err(|_| PARTIAL)?;
        profile::invalidate(&admin);
    }
    Ok(())
}

pub fn pending_art(db: &str) -> Result<Vec<CharacterArtItem>> {
    let admin = verified(db, Role::Library)?;
    let rows = Select::new(remote::ART)
        .eq("status", "PENDING")
        .order("submitted_at.desc")
        .load(&admin)?;
    Ok(rows.iter().filter_map(content::artwork_row).collect())
}

pub fn review_art(db: &str, input: CommunityModeration) -> Result<()> {
    let target = id(&input.target_id)?;
    let mut changes = json!({"status":decision(input.decision)?});
    let rejection = bounded(&input.rejection_reason, 8192)?;
    if !rejection.is_empty() {
        changes["rejection_reason"] = json!(rejection)
    }
    let response = verified(db, Role::Library)?.review_pending(remote::ART, target, changes)?;
    receipt(response, target, input.decision)?;
    Ok(())
}

pub fn admin_users(db: &str, search: Option<String>, limit: i32) -> Result<Vec<AdminUserItem>> {
    let (limit, _) = page(limit, 0)?;
    let search = bounded(search.as_deref().unwrap_or_default(), 1024)?;
    let mut params = json!({"p_limit":limit,"p_offset":0});
    if !search.is_empty() {
        params["p_search"] = json!(search)
    }
    let admin = verified(db, Role::Auth)?;
    let rows = values::rows(admin.rpc(remote::ADMIN_USERS, params)?)?;
    Ok(rows
        .iter()
        .take(limit)
        .filter_map(|row| {
            Some(AdminUserItem {
                id: field(row, "id")?.into(),
                email: text(row, "email"),
                username: text(row, "username"),
                created_at: text(row, "created_at"),
                is_admin: row["is_admin"] == true,
                is_supporter: row["is_supporter"] == true,
            })
        })
        .collect())
}

pub fn assign_badge(db: &str, user_id: String, badge_id: String) -> Result<()> {
    let user = id(&user_id)?;
    let badge = id(&badge_id)?;
    let admin = verified(db, Role::Badges)?;
    admin.rpc(remote::ASSIGN, json!({"p_user_id":user,"p_badge_id":badge}))?;
    profile::invalidate(&admin);
    Ok(())
}

pub fn announce(db: &str, input: CommunityAnnouncementDraft) -> Result<()> {
    let title = bounded(&input.title, 4096)?;
    let body = bounded(&input.body, 64 * 1024)?;
    if title.is_empty() && body.is_empty() {
        return Err("community.announcement".into());
    }
    let link = https(&input.discord_url, false)?;
    let client = verified(db, Role::Analytics)?;
    let mut data = json!({"title":title,"body":body,"author_id":client.user()?});
    if !link.is_empty() {
        data["discord_message_url"] = json!(link)
    }
    client.insert(remote::ANNOUNCEMENTS, data, None, false)?;
    Ok(())
}
