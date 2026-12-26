//! Public community stories, separately retrieved chapter content and art.
use super::{
    remote::{self, Select},
    values::{default_text, safe_url, strings},
    *,
};
use crate::domain::community::{
    CharacterArtItem, CommunityArtDraft, CommunityBookDraft, CommunityBookItem,
    CommunityChapterItem, validation,
};
use std::collections::HashSet;

fn book(row: &Value) -> Option<CommunityBookItem> {
    Some(CommunityBookItem {
        id: field(row, "id")?.into(),
        title: field(row, "title")?.into(),
        author: text(row, "author"),
        description: text(row, "description"),
        cover: safe_url(&text(row, "cover")),
        genres: strings(row, "genres"),
        status: default_text(row, "status", "Ongoing"),
        original_language: default_text(row, "original_language", "en"),
        available_languages: strings(row, "available_languages"),
        contributor_id: text(row, "contributor_id"),
        contributor_name: text(row, "contributor_name"),
        view_count: int(row, "view_count"),
        chapter_count: int(row, "chapter_count"),
        last_updated_ms: int(row, "last_updated"),
        created_at_ms: int(row, "created_at"),
        is_approved: row["is_approved"] != false,
    })
}

pub fn books(db: &str, query: Option<String>, limit: i32) -> Result<Vec<CommunityBookItem>> {
    let (limit, _) = page(limit, 0)?;
    let search = bounded(query.as_deref().unwrap_or_default(), 512)?;
    let client = Client::public(db, Role::Analytics)?;
    let rows = Select::new(remote::BOOKS)
        .title_or_author(search)
        .order("last_updated.desc")
        .limit(limit)
        .load(&client)?;
    Ok(rows.iter().filter_map(book).collect())
}

pub fn chapters(db: &str, book_id: String) -> Result<Vec<CommunityChapterItem>> {
    let book_id = id(&book_id)?;
    let client = Client::public(db, Role::Analytics)?;
    let rows = Select::new(remote::CHAPTERS)
        .fields("id,book_id,name,number,language,translator_name,rating,rating_count,created_at")
        .eq("book_id", book_id)
        .order("number.asc")
        .load(&client)?;
    Ok(rows
        .iter()
        .filter_map(|row| {
            let owner = field(row, "book_id").unwrap_or(book_id);
            if owner != book_id {
                return None;
            }
            Some(CommunityChapterItem {
                id: field(row, "id")?.into(),
                book_id: owner.into(),
                name: field(row, "name")?.into(),
                number: row["number"].as_f64().unwrap_or(-1.0),
                content: String::new(),
                language: default_text(row, "language", "en"),
                translator_name: text(row, "translator_name"),
                rating: row["rating"].as_f64().unwrap_or_default(),
                rating_count: int(row, "rating_count"),
                created_at_ms: int(row, "created_at"),
            })
        })
        .collect())
}

pub fn chapter_content(db: &str, chapter_id: String) -> Result<String> {
    let chapter_id = id(&chapter_id)?;
    let client = Client::public(db, Role::Analytics)?;
    let rows = Select::new(remote::CHAPTERS)
        .eq("id", chapter_id)
        .fields("content")
        .limit(1)
        .load(&client)?;
    let row = rows.first().ok_or(ABSENT)?;
    row["content"]
        .as_str()
        .map(str::to_owned)
        .ok_or_else(|| INVALID.into())
}

pub fn publish_book(db: &str, input: CommunityBookDraft) -> Result<CommunityBookItem> {
    let title = bounded(&input.title, 4096)?;
    let content = bounded(&input.chapter_content, 1024 * 1024)?;
    if title.encode_utf16().count() < 2 {
        return Err("community.bookTitle".into());
    }
    if content.encode_utf16().count() < 10 {
        return Err("community.chapterContent".into());
    }
    // Escaping control characters may cost six bytes apiece. Leave room
    // for the two bounded names, language, IDs and timestamps before the
    // first insert, without a second serialization of ordinary chapters.
    const CONTENT_BUDGET: usize = MAX_REQUEST - 64 * 1024;
    if content.len() > CONTENT_BUDGET / 6
        && serde_json::to_string(content).map_err(|_| REJECTED)?.len() > CONTENT_BUDGET
    {
        return Err(LIMIT.into());
    }
    let genres: Vec<_> = bounded(&input.genres, 8192)?
        .split(',')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .collect();
    if genres.len() > 256 {
        return Err(LIMIT.into());
    }
    let author = bounded(&input.author, 4096)?;
    let description = bounded(&input.description, 64 * 1024)?;
    let language = bounded(&input.language, 64)?;
    let language = if language.is_empty() { "en" } else { language };
    let chapter_title = bounded(&input.chapter_title, 4096)?;
    let client = reviews::submission_client(db, "story", input.approval.as_deref())?;
    let profile = profile::hydrate(&client)?;
    let name = bounded(&profile.effective_name, 4096)?;
    let now = values::now_ms();
    let data = json!({
        "title": title, "author": if author.is_empty() { name } else { author },
        "description": description, "genres": genres, "status": "Ongoing",
        "original_language": language, "available_languages": [language],
        "contributor_id": client.user()?, "contributor_name": name,
        "chapter_count": 1, "last_updated": now, "created_at": now,
    });
    let created = client.insert(remote::BOOKS, data, None, true)?;
    let created = book(&values::first(created).map_err(|_| PARTIAL)?).ok_or(PARTIAL)?;
    // Two tables on legacy servers cannot commit atomically. Do not retry
    // either insert after a partial result or hide the accepted book.
    let chapter = json!({
        "book_id": id(&created.id).map_err(|_| PARTIAL)?,
        "name": if chapter_title.is_empty() { "Chapter 1" } else { chapter_title },
        "number": 1.0, "content": content, "language": language,
        "translator_id": client.user()?, "translator_name": name,
        "created_at": now, "updated_at": now,
    });
    client
        .insert(remote::CHAPTERS, chapter, None, false)
        .map_err(|_| PARTIAL)?;
    Ok(created)
}

pub fn rate_chapter(db: &str, chapter_id: String, rating: i32) -> Result<()> {
    validation::rating(i64::from(rating))?;
    let chapter_id = id(&chapter_id)?;
    Client::signed(db, Role::Analytics)?.rpc(
        remote::RATE,
        json!({"p_chapter_id":chapter_id,"p_rating":rating}),
    )?;
    Ok(())
}

pub(super) fn artwork_row(row: &Value) -> Option<CharacterArtItem> {
    Some(CharacterArtItem {
        id: field(row, "id")?.into(),
        character_name: field(row, "character_name")?.into(),
        book_title: text(row, "book_title"),
        book_author: text(row, "book_author"),
        description: text(row, "description"),
        image_url: safe_url(&text(row, "image_url")),
        thumbnail_url: safe_url(&text(row, "thumbnail_url")),
        submitter_id: text(row, "submitter_id"),
        submitter_username: text(row, "submitter_username"),
        ai_model: text(row, "ai_model"),
        prompt: text(row, "prompt"),
        likes_count: int(row, "likes_count"),
        status: values::status(row),
        submitted_at_ms: int(row, "submitted_at"),
        is_featured: row["is_featured"] == true,
        tags: strings(row, "tags"),
        rejection_reason: text(row, "rejection_reason"),
        liked_by_me: false,
    })
}

pub fn art(db: &str, limit: i32) -> Result<Vec<CharacterArtItem>> {
    let (limit, _) = page(limit, 0)?;
    gallery(db, limit, None)
}

pub fn art_for_book(db: &str, book_title: String, approved: bool) -> Result<Vec<CharacterArtItem>> {
    if !approved {
        return Err("community.consent".into());
    }
    let title = bounded(&book_title, 512)?;
    if title.is_empty() || title.chars().any(char::is_control) {
        return Err(REJECTED.into());
    }
    gallery(db, 50, Some(title))
}

fn gallery(db: &str, limit: usize, title: Option<&str>) -> Result<Vec<CharacterArtItem>> {
    let client = Client::public(db, Role::Library)?;
    let mut selection = Select::new(remote::ART).eq("status", "APPROVED");
    if let Some(title) = title {
        selection = selection.eq("book_title", title);
    }
    let rows = selection
        .order("submitted_at.desc")
        .limit(limit)
        .load(&client)?;
    let likes = if let Some(session) = client.session()
        && client.accepts(Role::Library)
    {
        optional(
            Select::new(remote::LIKES)
                .fields("art_id")
                .eq("user_id", &session.user_id)
                .load(&client),
        )?
        .unwrap_or_default()
    } else {
        Vec::new()
    };
    let liked: HashSet<_> = likes
        .iter()
        .filter_map(|row| field(row, "art_id"))
        .collect();
    client.current()?;
    Ok(rows
        .iter()
        .filter(|row| {
            field(row, "status") == Some("APPROVED")
                && title.is_none_or(|title| field(row, "book_title") == Some(title))
        })
        .filter_map(artwork_row)
        .map(|mut item| {
            item.liked_by_me = liked.contains(item.id.as_str());
            item
        })
        .collect())
}

fn approved_art(client: &Client<'_>, art_id: &str) -> Result<Value> {
    let rows = Select::new(remote::ART)
        .fields("id,status,image_url,thumbnail_url")
        .eq("id", art_id)
        .eq("status", "APPROVED")
        .limit(1)
        .load(client)?;
    let row = rows.into_iter().next().ok_or(ABSENT)?;
    if field(&row, "id") != Some(art_id) || field(&row, "status") != Some("APPROVED") {
        return Err(ABSENT.into());
    }
    Ok(row)
}

/// Only a server-confirmed approved item can authorize the external download.
/// Decoding uses the same bounded raster policy as search thumbnails.
pub fn artwork(db: &str, art_id: String) -> Result<Vec<u8>> {
    let art_id = id(&art_id)?;
    let client = Client::new(db)?;
    let row = approved_art(&client, art_id)?;
    let raw = field(&row, "thumbnail_url")
        .or_else(|| field(&row, "image_url"))
        .ok_or(INVALID)?;
    let url = https(raw, true)?;
    let bytes = client.external(url, 4 * 1024 * 1024, Duration::from_secs(15))?;
    crate::data::cover::thumbnail(&bytes).map_err(|_| INVALID.into())
}

pub fn art_detail(
    db: &str,
    art_id: String,
    approved_url: String,
    approved: bool,
) -> Result<Vec<u8>> {
    if !approved {
        return Err("community.consent".into());
    }
    let art_id = id(&art_id)?;
    let expected = https(bounded(&approved_url, 4096)?, true)?;
    let client = Client::new(db)?;
    let row = approved_art(&client, art_id)?;
    let raw = field(&row, "image_url")
        .or_else(|| field(&row, "thumbnail_url"))
        .ok_or(INVALID)?;
    let url = https(raw, true)?;
    if url != expected {
        return Err(STALE.into());
    }
    // Same still-image budget and metadata-free PNG as an explicit save.
    let bytes = client.external(url, 10 * 1024 * 1024, Duration::from_secs(15))?;
    let pixels = discord_image(&bytes)?;
    client.current()?;
    Ok(pixels)
}

pub fn report_art(db: &str, art_id: String, reason: String, approved: bool) -> Result<()> {
    if !approved {
        return Err("community.consent".into());
    }
    let art_id = id(&art_id)?;
    let reason = bounded(&reason, 512)?;
    if reason.is_empty() || reason.chars().any(char::is_control) {
        return Err(REJECTED.into());
    }
    let client = Client::signed(db, Role::Library)?;
    approved_art(&client, art_id)?;
    let report = json!({"art_id":art_id,"reporter_id":client.user()?,"reason":reason});
    // Reports have no client idempotency key. A lost acknowledgement must
    // not cause a second insert.
    client
        .insert(remote::ART_REPORTS, report, None, false)
        .map_err(|error| match error.as_str() {
            TIMEOUT | UNAVAILABLE => PARTIAL.into(),
            _ => error,
        })?;
    Ok(())
}

pub fn submit_art(db: &str, input: CommunityArtDraft) -> Result<CharacterArtItem> {
    let name = bounded(&input.character_name, 4096)?;
    let title = bounded(&input.book_title, 4096)?;
    if name.encode_utf16().count() < 2 || title.encode_utf16().count() < 2 {
        return Err("community.character".into());
    }
    let url = https(&input.image_url, true)?;
    if input.tags.len() > 256 || input.tags.iter().any(|tag| tag.len() > 1024) {
        return Err(LIMIT.into());
    }
    let mut payload = json!({
        "character_name":name,"book_title":title,"book_author":bounded(&input.book_author,4096)?,
        "description":bounded(&input.description,64*1024)?,"image_url":url,"ai_model":bounded(&input.ai_model,1024)?,
        "prompt":bounded(&input.prompt,64*1024)?,"tags":input.tags,"status":"PENDING",
    });
    let client = reviews::submission_client(db, "art", input.approval.as_deref())?;
    let profile = profile::hydrate(&client)?;
    payload["submitter_id"] = json!(client.user()?);
    payload["submitter_username"] = json!(profile.effective_name);
    payload["submitted_at"] = json!(values::now_ms());
    let created = values::first(client.insert(remote::ART, payload, None, true)?)?;
    artwork_row(&created).ok_or_else(|| INVALID.into())
}

pub fn toggle_like(db: &str, art_id: String) -> Result<bool> {
    let art_id = id(&art_id)?;
    let client = Client::signed(db, Role::Library)?;
    let user = client.user()?;
    let likes = Select::new(remote::LIKES)
        .fields("id")
        .eq("art_id", art_id)
        .eq("user_id", user)
        .limit(1)
        .load(&client)?;
    let like = likes.is_empty();
    if like {
        client.insert(
            remote::LIKES,
            json!({"art_id":art_id,"user_id":user}),
            None,
            false,
        )?;
    } else {
        client.unlike(art_id)?;
    }
    // Older projects use database triggers instead of a separate counter RPC.
    optional(client.rpc(
        if like { remote::LIKE } else { remote::UNLIKE },
        json!({"art_id":art_id}),
    ))?;
    Ok(like)
}
