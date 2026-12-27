//! Public reviews, optional glossary synchronization and achievement progress.
use super::{
    remote::{self, Select},
    values::default_text,
    *,
};
use crate::domain::{
    community::{
        CommunityGlossaryDraft, CommunityReviewApproval, CommunityReviewDraft,
        RemoteAchievementItem, RemoteBookReviewItem, RemoteChapterReviewItem, RemoteGlossaryEntry,
        validation,
    },
    hex_digest, valid_position_revision,
};
use sha2::{Digest, Sha256};
use std::collections::HashMap;

mod reading_glossary;
pub use reading_glossary::{
    review_reading_glossary, sync_reading_glossary, upload_reviewed_glossary,
};

fn review(row: &Value, display_title: &str) -> Option<RemoteBookReviewItem> {
    let rating = int(row, "rating");
    validation::rating(rating).ok()?;
    let title = field(row, "book_title")?;
    let user_id = text(row, "user_id");
    let username = if row["users"].is_object() {
        text(&row["users"], "username")
    } else {
        text(row, "username")
    };
    Some(RemoteBookReviewItem {
        id: default_text(row, "id", &format!("{user_id}-{title}")),
        user_id,
        book_title: display_title.into(),
        rating,
        review_text: field(row, "review_text")?.into(),
        username,
        helpful_count: int(row, "helpful_count"),
        created_at: text(row, "created_at"),
    })
}

fn chapter_review(row: &Value, display_title: &str) -> Option<RemoteChapterReviewItem> {
    let review = review(row, display_title)?;
    let chapter = field(row, "chapter_name")?;
    Some(RemoteChapterReviewItem {
        id: default_text(row, "id", &format!("{}-{chapter}", review.user_id)),
        user_id: review.user_id,
        book_title: review.book_title,
        chapter_name: chapter.into(),
        rating: review.rating,
        review_text: review.review_text,
        username: review.username,
        created_at: review.created_at,
    })
}

fn destination(chapter: bool) -> (Role, remote::Route) {
    if chapter {
        (Role::ChapterReviews, remote::CHAPTER_REVIEWS)
    } else {
        (Role::BookReviews, remote::BOOK_REVIEWS)
    }
}

// The service indexes reviews by lowercase title. Keep its original row
// identity, but only display the reader's spelling for a matching book.
fn matches_book(row: &Value, canonical: &str, chapter: bool) -> bool {
    (chapter || row["chapter_name"].is_null())
        && field(row, "book_title").is_some_and(|title| {
            title == canonical || title.len() <= 1024 && title.trim().to_lowercase() == canonical
        })
}

fn fetch<T>(
    db: &str,
    title: &str,
    chapter: bool,
    parse: fn(&Value, &str) -> Option<T>,
) -> Result<Vec<T>> {
    let display = bounded(title, 1024)?;
    if display.is_empty() {
        return Ok(vec![]);
    }
    let canonical = display.to_lowercase();
    let (role, route) = destination(chapter);
    let client = Client::public(db, role)?;
    let rows = Select::new(route)
        .eq("book_title", &canonical)
        .fields("*,users(username)")
        .order("created_at.desc")
        .limit(50)
        .load(&client)?;
    Ok(rows
        .iter()
        .filter(|row| matches_book(row, &canonical, chapter))
        .filter_map(|row| parse(row, display))
        .collect())
}

pub fn book_reviews(db: &str, book_title: String) -> Result<Vec<RemoteBookReviewItem>> {
    fetch(db, &book_title, false, review)
}
pub fn chapter_reviews(db: &str, book_title: String) -> Result<Vec<RemoteChapterReviewItem>> {
    fetch(db, &book_title, true, chapter_review)
}

fn review_fields(input: &CommunityReviewDraft, chapter: bool) -> Result<(&str, &str, &str)> {
    let title = bounded(&input.book_title, 1024)?;
    let text = bounded(&input.review_text, 64 * 1024)?;
    let name = bounded(input.chapter_name.as_deref().unwrap_or_default(), 1024)?;
    if title.is_empty()
        || text.is_empty()
        || chapter != input.chapter_name.is_some()
        || chapter && name.is_empty()
    {
        return Err("community.reviewText".into());
    }
    validation::rating(input.rating)?;
    Ok((title, name, text))
}

fn account_label(client: &Client<'_>) -> Result<String> {
    let session = client.session().ok_or(SIGNED_OUT)?;
    let email = validation::email(&session.email).ok().filter(|email| {
        !email
            .chars()
            .any(|c| matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}'))
    });
    let label = email.unwrap_or(&session.user_id);
    if label == session.access_token || label == session.refresh_token {
        return Err(INVALID.into());
    }
    Ok(label.to_owned())
}

enum Scope<'a> {
    Review(&'a CommunityReviewDraft),
    Submission(&'a str),
}

fn preview<'db>(db: &'db str, scope: Scope<'_>) -> Result<(Client<'db>, CommunityReviewApproval)> {
    let role = match scope {
        Scope::Review(input) => destination(input.chapter_name.is_some()).0,
        Scope::Submission(
            "badge" | "check_in" | "reading_stats" | "reading_stats_speed" | "achievements",
        ) => Role::Auth,
        Scope::Submission("proof") => Role::Badges,
        Scope::Submission("story") => Role::Analytics,
        Scope::Submission("art") => Role::Library,
        Scope::Submission(_) => return Err(REJECTED.into()),
    };
    // Load only the authorized local vault. Even a refresh needs consent.
    let mut client = Client::new(db)?;
    let destination = client.endpoint(role, false)?.url.clone();
    client.vault = Some(session::Vault::load(&client)?);
    let account = account_label(&client)?;
    let stamp = client.vault.as_ref().and_then(|v| v.stamp).ok_or(STALE)?;
    let user = client.user()?;
    let (domain, fields): (&[u8], _) = match scope {
        // Preserve the original review digest, including the unmodified draft.
        Scope::Review(input) => (
            b"nextreader/public-review/v1\0",
            serde_json::to_vec(&(
                db,
                &destination,
                user,
                &account,
                input.chapter_name.is_some(),
                input,
            )),
        ),
        Scope::Submission(kind) => (
            b"nextreader/community-submission/v1\0",
            serde_json::to_vec(&(db, &destination, user, &account, role, kind)),
        ),
    };
    let digest = Sha256::new()
        .chain_update(domain)
        .chain_update(client.config.revision.to_be_bytes())
        .chain_update(stamp)
        .chain_update(fields.map_err(|_| INVALID)?)
        .finalize();
    client.current()?;
    Ok((
        client,
        CommunityReviewApproval {
            account,
            destination,
            approval: hex_digest(&digest),
        },
    ))
}

pub fn review_publication(
    db: &str,
    input: CommunityReviewDraft,
) -> Result<CommunityReviewApproval> {
    let chapter = input.chapter_name.is_some();
    review_fields(&input, chapter)?;
    Ok(preview(db, Scope::Review(&input))?.1)
}

pub fn review_submission(db: &str, kind: &str) -> Result<CommunityReviewApproval> {
    Ok(preview(db, Scope::Submission(kind))?.1)
}

fn authorized<'db>(db: &'db str, scope: Scope<'_>, approval: &str) -> Result<Client<'db>> {
    if !valid_position_revision(approval) {
        return Err(REJECTED.into());
    }
    let (mut client, reviewed) = preview(db, scope)?;
    if reviewed.approval != approval {
        return Err(STALE.into());
    }
    if client.session().is_some_and(session::Session::expiring) {
        // Refresh validates the old stamp, user ID and accepted replacement.
        // Keep this client for every subsequent read and write.
        client.vault = session::refresh(&client)?;
        if account_label(&client)? != reviewed.account {
            return Err(STALE.into());
        }
    }
    Ok(client)
}

pub(super) fn submission_client<'db>(
    db: &'db str,
    kind: &str,
    approval: Option<&str>,
) -> Result<Client<'db>> {
    authorized(db, Scope::Submission(kind), approval.ok_or(REJECTED)?)
}

fn submit<T>(
    db: &str,
    input: CommunityReviewDraft,
    chapter: bool,
    approval: Option<&str>,
    parse: fn(&Value, &str) -> Option<T>,
) -> Result<T> {
    let (display, name, text) = review_fields(&input, chapter)?;
    let title = display.to_lowercase();
    let (role, route) = destination(chapter);
    let client = if let Some(approval) = approval {
        authorized(db, Scope::Review(&input), approval)?
    } else {
        Client::signed(db, role)?
    };
    let user = client.user()?;
    let mut data =
        json!({"user_id":user,"book_title":title,"rating":input.rating,"review_text":text});
    if chapter {
        data["chapter_name"] = json!(name)
    }
    let rows = values::rows(client.insert(route, data, None, true)?)?;
    let row = rows.first().ok_or(INVALID)?;
    if !matches_book(row, &title, chapter) || chapter && field(row, "chapter_name") != Some(name) {
        return Err(INVALID.into());
    }
    if approval.is_some()
        && (rows.len() != 1
            || field(row, "user_id") != Some(user)
            || int(row, "rating") != input.rating
            || row["rating"]
                .as_f64()
                .is_some_and(|rating| rating != input.rating as f64)
            || field(row, "review_text") != Some(text))
    {
        return Err(INVALID.into());
    }
    parse(row, display).ok_or_else(|| INVALID.into())
}

pub fn submit_book_review(db: &str, input: CommunityReviewDraft) -> Result<RemoteBookReviewItem> {
    submit(db, input, false, None, review)
}
pub fn submit_chapter_review(
    db: &str,
    input: CommunityReviewDraft,
) -> Result<RemoteChapterReviewItem> {
    submit(db, input, true, None, chapter_review)
}

pub fn publish_book_review(
    db: &str,
    input: CommunityReviewDraft,
    approval: String,
) -> Result<RemoteBookReviewItem> {
    submit(db, input, false, Some(&approval), review)
}

pub fn publish_chapter_review(
    db: &str,
    input: CommunityReviewDraft,
    approval: String,
) -> Result<RemoteChapterReviewItem> {
    submit(db, input, true, Some(&approval), chapter_review)
}

fn term(row: &Value) -> Option<RemoteGlossaryEntry> {
    let source = field(row, "source_term")?;
    let target = field(row, "target_term")?;
    Some(RemoteGlossaryEntry {
        id: default_text(row, "id", &format!("{source}->{target}")),
        book_key: default_text(row, "book_key", "global"),
        book_title: text(row, "book_title"),
        source_term: source.into(),
        target_term: target.into(),
        term_type: default_text(row, "term_type", "custom"),
        notes: text(row, "notes"),
        source_language: default_text(row, "source_language", "auto"),
        target_language: default_text(row, "target_language", "en"),
        is_public: row["is_public"] == true,
        upvotes: int(row, "upvotes"),
        is_verified: row["is_verified"] == true,
    })
}

pub fn public_glossary(db: &str, book_key: Option<String>) -> Result<Vec<RemoteGlossaryEntry>> {
    let key = bounded(book_key.as_deref().unwrap_or_default(), 1024)?;
    let mut query = Select::new(remote::PUBLIC_TERMS)
        .order("upvotes.desc")
        .limit(100);
    if !key.is_empty() {
        query = query.eq("book_key", key)
    }
    let client = Client::public(db, Role::Auth)?;
    Ok(query.load(&client)?.iter().filter_map(term).collect())
}

pub fn my_glossary(db: &str) -> Result<Vec<RemoteGlossaryEntry>> {
    let client = Client::signed(db, Role::Auth)?;
    let rows = Select::new(remote::TERMS)
        .eq("user_id", client.user()?)
        .order("updated_at.desc")
        .limit(200)
        .load(&client)?;
    Ok(rows.iter().filter_map(term).collect())
}

fn glossary_row(input: &CommunityGlossaryDraft) -> Result<Value> {
    let source = bounded(&input.source_term, 8192)?;
    let target = bounded(&input.target_term, 8192)?;
    if source.is_empty() || target.is_empty() {
        return Err("community.term".into());
    }
    let key = bounded(&input.book_key, 1024)?;
    let title = bounded(&input.book_title, 4096)?;
    let kind = bounded(&input.term_type, 256)?;
    let notes = bounded(&input.notes, 64 * 1024)?;
    // Every row in a bulk insert needs the same columns. An empty note also
    // clears a previously synced note for this exact user, book and term.
    Ok(json!({
        "book_key": if key.is_empty() { "global" } else { key },
        "book_title": if title.is_empty() { "Global" } else { title },
        "source_term": source, "target_term": target, "notes": notes,
        "term_type": if kind.is_empty() { "custom" } else { kind },
        "is_public": input.is_public,
    }))
}

fn upsert_terms(client: &Client<'_>, data: Value) -> Result<()> {
    client.insert(
        remote::TERMS,
        data,
        Some("user_id,book_key,source_term"),
        false,
    )?;
    Ok(())
}

pub fn sync_glossary(db: &str, input: CommunityGlossaryDraft) -> Result<()> {
    let mut data = glossary_row(&input)?;
    let client = Client::signed(db, Role::Auth)?;
    data["user_id"] = json!(client.user()?);
    upsert_terms(&client, data)
}

fn achievement(row: &Value) -> Option<RemoteAchievementItem> {
    Some(RemoteAchievementItem {
        id: field(row, "id")
            .or_else(|| field(row, "achievement_id"))?
            .into(),
        name: field(row, "name")?.into(),
        description: text(row, "description"),
        icon: text(row, "icon"),
        category: text(row, "category"),
        tier: default_text(row, "tier", "BRONZE"),
        metric: text(row, "metric"),
        threshold: values::integer(&row["threshold"]).unwrap_or(1),
        reward_xp: int(row, "reward_xp"),
        reward_stones: int(row, "reward_stones"),
        ..Default::default()
    })
}

pub fn achievements(db: &str) -> Result<Vec<RemoteAchievementItem>> {
    let client = Client::public(db, Role::Auth)?;
    let definitions = Select::new(remote::DEFINITIONS)
        .eq("is_active", "true")
        .order("sort_order.asc")
        .limit(100)
        .load(&client)?;
    let progress = if let Some(user) = client.session() {
        optional(
            Select::new(remote::ACHIEVEMENTS)
                .eq("user_id", &user.user_id)
                .load(&client),
        )?
        .unwrap_or_default()
    } else {
        Vec::new()
    };
    let by_id: HashMap<_, _> = progress
        .iter()
        .filter_map(|row| Some((field(row, "achievement_id")?, row)))
        .collect();
    Ok(definitions
        .iter()
        .filter_map(achievement)
        .map(|mut item| {
            if let Some(record) = by_id.get(item.id.as_str()) {
                item.progress = int(record, "progress");
                item.is_completed = record["is_completed"] == true;
                item.earned_at = text(record, "earned_at");
            }
            item
        })
        .collect())
}

pub fn evaluate_achievements(db: &str) -> Result<Vec<RemoteAchievementItem>> {
    evaluate(&Client::signed(db, Role::Auth)?)
}

pub fn evaluate_reviewed_achievements(
    db: &str,
    approval: &str,
) -> Result<Vec<RemoteAchievementItem>> {
    evaluate(&submission_client(db, "achievements", Some(approval))?)
}

fn evaluate(client: &Client<'_>) -> Result<Vec<RemoteAchievementItem>> {
    let rows = values::rows(client.rpc(remote::EVALUATE, json!({"p_user":client.user()?}))?)?;
    profile::invalidate(client);
    Ok(rows
        .iter()
        .filter_map(achievement)
        .map(|mut item| {
            item.is_completed = true;
            item
        })
        .collect())
}
