use super::*;

pub(super) fn list<'a>(item: &'a Value, field: &str, max: usize) -> Result<&'a [Value], String> {
    match item.get(field) {
        None => Ok(&[]),
        Some(Value::Array(rows)) if rows.len() <= max => Ok(rows),
        Some(Value::Array(_)) => Err(LIMIT.into()),
        _ => Err(INVALID.into()),
    }
}

pub(super) fn field<'a>(item: &'a Value, name: &str) -> Result<&'a str, String> {
    item.get(name)
        .and_then(Value::as_str)
        .filter(|s| !s.trim().is_empty())
        .ok_or_else(|| INVALID.into())
}

pub(super) fn flag(item: &Value, name: &str) -> Result<bool, String> {
    match item.get(name) {
        None => Ok(false),
        Some(Value::Bool(value)) => Ok(*value),
        _ => Err(INVALID.into()),
    }
}

fn memberships(conn: &Connection, book: &Book, item: &Value) -> Result<u32, String> {
    if item["sourceId"].as_i64() != Some(book.source) || field(item, "key")? != book.key {
        return Err(CONFLICT.into());
    }
    let mut count = 0;
    let mut insert = conn
        .prepare_cached(
            "INSERT INTO membership(book_id,category_id)
         SELECT ?1,id FROM categories WHERE name=?2 ON CONFLICT(book_id,category_id) DO NOTHING",
        )
        .map_err(storage)?;
    for category in list(item, "categories", BOOKS)? {
        let name = category.as_str().ok_or(INVALID)?;
        count += insert.execute(params![book.id, name]).map_err(storage)? as u32;
    }
    Ok(count)
}

#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct Page {
    #[serde(rename = "type")]
    kind: String,
    text: String,
}

// Unsupported multimedia and legacy encodings stay remote. Never follow a page URL.
pub(super) fn text_pages(content: &str) -> Option<String> {
    if content.is_empty() || content.len() > BYTES || content.matches('{').count() > 10_000 {
        return None;
    }
    let pages: Vec<Page> = serde_json::from_str(content).ok()?;
    let mut text = String::new();
    for page in pages {
        if page.kind != TEXT
            || page
                .text
                .chars()
                .any(|c| c.is_control() && !matches!(c, '\n' | '\r' | '\t'))
        {
            return None;
        }
        if !text.is_empty() {
            text.push_str("\n\n");
        }
        text.push_str(&page.text);
    }
    crate::domain::linked::validate_text(&text).ok()?;
    Some(text)
}

struct IncomingChapterSlot {
    ordinal: u32,
    key: String,
    available: bool,
    vacant: bool,
}

fn index(
    conn: &Connection,
    book: &Book,
    remaining: &mut usize,
) -> Result<HashMap<String, IncomingChapterSlot>, String> {
    let (key, legacy) = chapter_sql(conn)?;
    let mut select = conn.prepare_cached(&format!(
        "SELECT c.ordinal,{key},c.available,
                l.chapter_url IS NOT NULL AND c.available=0 AND c.body='' AND NOT EXISTS(
                  SELECT 1 FROM chapter_image_sets i WHERE i.book_id=c.book_id AND i.ordinal=c.ordinal)
         FROM chapters c LEFT JOIN linked_chapters l USING(book_id,ordinal) {legacy}
         WHERE c.book_id=?1 LIMIT ?2"
    )).map_err(storage)?;
    let mut rows = select
        .query(params![book.id, *remaining as u32 + 1])
        .map_err(storage)?;
    let mut result = HashMap::new();
    while let Some(row) = rows.next().map_err(storage)? {
        *remaining = remaining.checked_sub(1).ok_or(LIMIT)?;
        let ordinal = row.get(0).map_err(storage)?;
        let link: Option<String> = row.get(1).map_err(storage)?;
        let key = book.chapter_key(ordinal, link.as_deref());
        let global = format!("{}|{key}", book.source);
        let chapter = IncomingChapterSlot {
            ordinal,
            key,
            available: row.get(2).map_err(storage)?,
            vacant: row.get(3).map_err(storage)?,
        };
        if result.insert(global, chapter).is_some() {
            return Err(CONFLICT.into());
        }
    }
    Ok(result)
}

fn flags(
    conn: &Connection,
    book: &Book,
    chapter: &mut IncomingChapterSlot,
    item: &Value,
    content: bool,
) -> Result<u32, String> {
    if field(item, "key")? != chapter.key {
        return Err(CONFLICT.into());
    }
    let read = flag(item, "read")?;
    let bookmark = flag(item, "bookmark")?;
    let mut changed = false;
    if content
        && chapter.vacant
        && let Some(raw) = item.get("content").and_then(Value::as_str)
        && let Some(text) = text_pages(raw)
    {
        changed = conn
            .prepare_cached(
                "UPDATE chapters SET body=?1,available=1
             WHERE book_id=?2 AND ordinal=?3 AND body='' AND available=0",
            )
            .map_err(storage)?
            .execute(params![text, book.id, chapter.ordinal])
            .map_err(storage)?
            == 1;
        chapter.available = changed;
    }
    if read || bookmark {
        changed |= conn.prepare_cached(
            "UPDATE chapters SET was_read=was_read OR ?1,bookmarked=bookmarked OR ?2
             WHERE book_id=?3 AND ordinal=?4 AND ((?1 AND NOT was_read) OR (?2 AND NOT bookmarked))"
        ).map_err(storage)?.execute(params![read,bookmark,book.id,chapter.ordinal]).map_err(storage)? == 1;
    }
    Ok(u32::from(changed))
}

fn progress(
    conn: &Connection,
    book: &Book,
    local: &HashMap<String, IncomingChapterSlot>,
    history: &[&Value],
    deleted: &HashSet<&str>,
) -> Result<u32, String> {
    let mut latest = None;
    let mut seen = HashSet::new();
    for item in history {
        let key = item
            .get("chapterKey")
            .and_then(Value::as_str)
            .unwrap_or_default();
        let fallback = format!("{}|{key}", book.source);
        let global = item
            .get("chapterGlobalId")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .unwrap_or(&fallback);
        let Some(chapter) = local.get(global) else {
            continue;
        };
        if deleted.contains(global) || !chapter.available {
            continue;
        }
        if !seen.insert(global.to_owned()) || (!key.is_empty() && key != chapter.key) {
            return Err(CONFLICT.into());
        }
        let stamp = match item.get("lastRead") {
            Some(value) => value
                .as_i64()
                .filter(|s| (0..=253402300799999).contains(s))
                .ok_or(INVALID)?,
            None => 0,
        };
        if stamp <= book.stamp {
            continue;
        }
        let position = match item.get("progress") {
            Some(value) => value
                .as_f64()
                .filter(|p| (0.0..=1.0).contains(p))
                .ok_or(INVALID)?,
            None => 0.0,
        };
        match latest {
            Some((time, _, _)) if time == stamp => return Err(CONFLICT.into()),
            Some((time, _, _)) if time > stamp => {}
            _ => latest = Some((stamp, chapter.ordinal, position)),
        }
    }
    let Some((stamp, ordinal, position)) = latest else {
        return Ok(0);
    };
    // A queued snapshot owns this position even before its first upload
    // or after a failed attempt. Replacing it would invalidate the retry.
    let conflict: bool = conn
        .prepare_cached("SELECT EXISTS(SELECT 1 FROM cloud_changes WHERE book_id=?1)")
        .map_err(storage)?
        .query_row([book.id], |r| r.get(0))
        .map_err(storage)?;
    if conflict {
        return Err(CONFLICT.into());
    }
    let count = conn
        .prepare_cached(
            "UPDATE books SET chapter=?1,progress=?2,last_read=?3/1000.0
         WHERE id=?4 AND round(last_read*1000)<?3 AND ?3<=(unixepoch()+300)*1000",
        )
        .map_err(storage)?
        .execute(params![ordinal, position, stamp, book.id])
        .map_err(storage)?;
    if count == 0 {
        return Err(CONFLICT.into());
    }
    Ok(1)
}

pub(super) fn apply(
    conn: &Connection,
    remote: &Value,
    options: &PersonalSelection,
) -> Result<u32, String> {
    if !remote.is_object() || remote.get("version").is_some_and(|v| v.as_i64() != Some(1)) {
        return Err(INVALID.into());
    }
    let mut removed_books = HashSet::new();
    let mut removed_chapters = HashSet::new();
    for item in list(remote, "tombstones", CHAPTERS)? {
        match field(item, "itemType")? {
            "BOOK" => {
                removed_books.insert(field(item, "globalId")?);
            }
            "CHAPTER" => {
                removed_chapters.insert(field(item, "globalId")?);
            }
            _ => {}
        }
    }
    let mut books = HashMap::new();
    let mut chapters: HashMap<&str, Vec<&Value>> = HashMap::new();
    let mut history: HashMap<&str, Vec<&Value>> = HashMap::new();
    if options.books {
        list(remote, "categories", BOOKS)?;
        for item in list(remote, "books", BOOKS)? {
            if books.insert(field(item, "globalId")?, item).is_some() {
                return Err(CONFLICT.into());
            }
        }
    }
    if options.chapters {
        let mut seen = HashSet::new();
        for item in list(remote, "chapters", CHAPTERS)? {
            let global = field(item, "globalId")?;
            if !seen.insert(global) {
                return Err(CONFLICT.into());
            }
            if removed_chapters.contains(global) {
                continue;
            }
            chapters
                .entry(field(item, "bookGlobalId")?)
                .or_default()
                .push(item);
        }
    }
    if options.progress {
        for item in list(remote, "progress", CHAPTERS)? {
            history
                .entry(field(item, "bookGlobalId")?)
                .or_default()
                .push(item);
        }
    }
    if books.is_empty() && chapters.is_empty() && history.is_empty() {
        return Ok(0);
    }
    let mut changed = 0;
    let mut remaining = CHAPTERS;
    for book in library(conn)? {
        let global = book.global.as_str();
        if removed_books.contains(global) {
            continue;
        }
        if let Some(item) = books.get(global) {
            changed += memberships(conn, &book, item)?;
        }
        if !chapters.contains_key(global) && !history.contains_key(global) {
            continue;
        }
        let mut local = index(conn, &book, &mut remaining)?;
        if let Some(items) = chapters.get(global) {
            for item in items {
                if let Some(chapter) = local.get_mut(field(item, "globalId")?) {
                    changed += flags(conn, &book, chapter, item, options.content)?;
                }
            }
        }
        if let Some(items) = history.get(global) {
            changed += progress(conn, &book, &local, items, &removed_chapters)?;
        }
    }
    // Remote aggregates have no session identities. Do not invent local reading sessions.
    Ok(changed)
}
