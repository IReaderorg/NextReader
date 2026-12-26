//! Public reviews, optional glossary synchronization and achievement progress.
use super::{
    remote::{self, Select},
    values::default_text,
    *,
};
use crate::domain::community::{
    CommunityGlossaryDraft, CommunityReviewDraft, RemoteAchievementItem, RemoteBookReviewItem,
    RemoteChapterReviewItem, RemoteGlossaryEntry, validation,
};
use std::collections::HashMap;

mod reading_glossary;
pub use reading_glossary::{
    review_reading_glossary, sync_reading_glossary, upload_reviewed_glossary,
};

fn review(row: &Value) -> Option<RemoteBookReviewItem> {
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
        book_title: title.into(),
        rating,
        review_text: field(row, "review_text")?.into(),
        username,
        helpful_count: int(row, "helpful_count"),
        created_at: text(row, "created_at"),
    })
}

fn chapter_review(row: &Value) -> Option<RemoteChapterReviewItem> {
    let review = review(row)?;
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

fn fetch(db: &str, title: &str, chapter: bool) -> Result<Vec<Value>> {
    let title = bounded(title, 1024)?.to_lowercase();
    if title.is_empty() {
        return Ok(vec![]);
    }
    let (role, route) = destination(chapter);
    let client = Client::public(db, role)?;
    Select::new(route)
        .eq("book_title", &title)
        .fields("*,users(username)")
        .order("created_at.desc")
        .limit(50)
        .load(&client)
}

pub fn book_reviews(db: &str, book_title: String) -> Result<Vec<RemoteBookReviewItem>> {
    Ok(fetch(db, &book_title, false)?
        .iter()
        .filter_map(review)
        .collect())
}
pub fn chapter_reviews(db: &str, book_title: String) -> Result<Vec<RemoteChapterReviewItem>> {
    Ok(fetch(db, &book_title, true)?
        .iter()
        .filter_map(chapter_review)
        .collect())
}

fn submit(db: &str, input: CommunityReviewDraft, chapter: bool) -> Result<Value> {
    let title = bounded(&input.book_title, 1024)?.to_lowercase();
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
    let (role, route) = destination(chapter);
    let client = Client::signed(db, role)?;
    let mut data = json!({"user_id":client.user()?,"book_title":title,"rating":input.rating,"review_text":text});
    if chapter {
        data["chapter_name"] = json!(name)
    }
    values::first(client.insert(route, data, None, true)?)
}

pub fn submit_book_review(db: &str, input: CommunityReviewDraft) -> Result<RemoteBookReviewItem> {
    review(&submit(db, input, false)?).ok_or_else(|| INVALID.into())
}
pub fn submit_chapter_review(
    db: &str,
    input: CommunityReviewDraft,
) -> Result<RemoteChapterReviewItem> {
    chapter_review(&submit(db, input, true)?).ok_or_else(|| INVALID.into())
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
    let client = Client::signed(db, Role::Auth)?;
    let rows = values::rows(client.rpc(remote::EVALUATE, json!({"p_user":client.user()?}))?)?;
    profile::invalidate(&client);
    Ok(rows
        .iter()
        .filter_map(achievement)
        .map(|mut item| {
            item.is_completed = true;
            item
        })
        .collect())
}
