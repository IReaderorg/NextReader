use super::{
    incoming::{field, flag, list},
    *,
};
use serde::Serialize;
use std::sync::Arc;

#[derive(PartialEq, Eq, Serialize)]
pub(in crate::data::cloud_sync) struct Difference {
    pub book_id: u32,
    pub ordinal: u32,
    pub remote_index: usize,
    #[serde(serialize_with = "str::serialize")]
    pub book: Arc<str>,
    pub chapter: String,
    pub local: bool,
    pub remote: bool,
}

fn key<'a>(item: &'a Value, name: &str) -> Result<&'a str, String> {
    let value = field(item, name)?;
    if value.len() > 4096 {
        return Err(LIMIT.into());
    }
    Ok(value)
}

fn label(row: &rusqlite::Row<'_>, column: usize) -> Result<String, String> {
    let mut text: String = row.get(column).map_err(storage)?;
    text.retain(|c| {
        !c.is_control() && !matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}')
    });
    if text.trim().is_empty() {
        return Err(INVALID.into());
    }
    Ok(text)
}

#[derive(PartialEq, Eq, Default)]
pub(in crate::data::cloud_sync) struct Comparison {
    pub rows: Vec<Difference>,
    pub agreed: Vec<usize>,
}

pub(in crate::data::cloud_sync) fn differences(
    conn: &Connection,
    remote: &Value,
) -> Result<Comparison, String> {
    if !remote.is_object() || remote.get("version").is_some_and(|v| v.as_i64() != Some(1)) {
        return Err(INVALID.into());
    }
    Budget(BYTES).charge(remote)?;
    let mut removed_books = HashSet::new();
    let mut removed_chapters = HashSet::new();
    for marker in list(remote, "tombstones", CHAPTERS)? {
        match field(marker, "itemType")? {
            "BOOK" => {
                removed_books.insert(key(marker, "globalId")?);
            }
            "CHAPTER" => {
                removed_chapters.insert(key(marker, "globalId")?);
            }
            _ => {}
        }
    }
    let mut books = HashMap::new();
    for item in list(remote, "books", BOOKS)? {
        if books.insert(key(item, "globalId")?, item).is_some() {
            return Err(CONFLICT.into());
        }
    }
    let mut seen = HashSet::new();
    let mut requested = HashSet::new();
    let mut chapters = HashMap::new();
    for (index, item) in list(remote, "chapters", CHAPTERS)?.iter().enumerate() {
        let global = key(item, "globalId")?;
        if !seen.insert(global) {
            return Err(CONFLICT.into());
        }
        // A missing flag is unknown, even if the local bookmark is set.
        if removed_chapters.contains(global) || item.get("bookmark").is_none() {
            continue;
        }
        let book = key(item, "bookGlobalId")?;
        if removed_books.contains(book) {
            continue;
        }
        let (source, chapter) = global.split_once('|').ok_or(INVALID)?;
        if chapter != key(item, "key")? || book.split_once('|').map(|v| v.0) != Some(source) {
            return Err(CONFLICT.into());
        }
        requested.insert(book);
        chapters.insert(global, (index, book, flag(item, "bookmark")?));
    }
    if chapters.is_empty() {
        return Ok(Comparison::default());
    }

    let (link, legacy) = chapter_sql(conn)?;
    let mut select = conn
        .prepare(&format!(
            "SELECT c.ordinal,{link},c.bookmarked,substr(c.title,1,256),
                    (SELECT substr(title,1,256) FROM books WHERE id=?1)
             FROM chapters c LEFT JOIN linked_chapters l USING(book_id,ordinal) {legacy}
             WHERE c.book_id=?1 ORDER BY c.ordinal LIMIT ?2"
        ))
        .map_err(storage)?;
    let mut result = Comparison::default();
    let mut matched = HashSet::new();
    let mut remaining = CHAPTERS;
    for book in library(conn)? {
        if !requested.contains(book.global.as_str()) {
            continue;
        }
        if let Some(item) = books.get(book.global.as_str())
            && (item
                .get("sourceId")
                .is_some_and(|v| v.as_i64() != Some(book.source))
                || item
                    .get("key")
                    .is_some_and(|v| v.as_str() != Some(book.key.as_str())))
        {
            return Err(CONFLICT.into());
        }
        let mut title: Option<Arc<str>> = None;
        let mut rows = select
            .query(params![book.id, remaining as u32 + 1])
            .map_err(storage)?;
        while let Some(row) = rows.next().map_err(storage)? {
            remaining = remaining.checked_sub(1).ok_or(LIMIT)?;
            let ordinal = row.get(0).map_err(storage)?;
            let link: Option<String> = row.get(1).map_err(storage)?;
            let chapter_key = book.chapter_key(ordinal, link.as_deref());
            let global = format!("{}|{chapter_key}", book.source);
            let Some(&(remote_index, owner, remote)) = chapters.get(global.as_str()) else {
                continue;
            };
            if owner != book.global || !matched.insert(remote_index) {
                return Err(CONFLICT.into());
            }
            let local = match row.get::<_, i64>(2).map_err(storage)? {
                0 => false,
                1 => true,
                _ => return Err(INVALID.into()),
            };
            if local != remote {
                let name = match &title {
                    Some(name) => Arc::clone(name),
                    None => Arc::clone(title.insert(label(row, 4)?.into())),
                };
                result.rows.push(Difference {
                    book_id: book.id,
                    ordinal,
                    remote_index,
                    book: name,
                    chapter: label(row, 3)?,
                    local,
                    remote,
                });
            } else if local {
                result.agreed.push(remote_index);
            }
        }
    }
    Ok(result)
}
