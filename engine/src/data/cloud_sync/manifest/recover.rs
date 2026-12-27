//! Explicit recovery shares the IReader import path. Remote URLs identify records
//! only. No plugin, source registration, cover URL or download job is restored.
use super::{
    incoming::{field, flag, list, text_pages},
    *,
};
use crate::{
    data::{
        legacy::{LegacyBackup, LegacyBook, LegacyChapter},
        local::details::normalize_genres,
        restore,
    },
    domain::{linked, shelf_query::LOCAL_SOURCE},
};

#[cfg(test)]
mod tests;

const MAX_DATE_MS: i64 = 253_402_300_799_999;

fn exact_key(item: &Value, source: i64) -> Option<&str> {
    let key = item.get("key")?.as_str()?;
    if source == 0
        || source == LOCAL_SOURCE
        || !public_key(key)
        || linked::parse_url(key).is_err()
        || item["globalId"].as_str()? != format!("{source}|{key}")
    {
        return None;
    }
    Some(key)
}

fn clean(value: &str, max: usize) -> bool {
    value.len() <= max
        && !value
            .chars()
            .any(|c| c.is_control() || matches!(c,'\u{202a}'..='\u{202e}'|'\u{2066}'..='\u{2069}'))
}

fn integer(row: &Value, name: &str, max: i64) -> Result<i64, String> {
    match row.get(name) {
        None => Ok(0),
        Some(value) => value
            .as_i64()
            .filter(|n| (0..=max).contains(n))
            .ok_or_else(|| INVALID.into()),
    }
}

fn book(item: &Value, source_id: i64, key: &str) -> Result<LegacyBook, String> {
    let title = field(item, "title")?;
    let author = item["author"].as_str().unwrap_or_default();
    let description = item["description"].as_str().unwrap_or_default();
    if !clean(title, 4096)
        || !clean(author, 4096)
        || description.len() > 64 * 1024
        || description.contains('\0')
    {
        return Err(INVALID.into());
    }
    let mut categories = Vec::new();
    for category in list(item, "categories", 256)? {
        let name = category.as_str().ok_or(INVALID)?.trim();
        if name.is_empty() || !clean(name, 256) {
            return Err(INVALID.into());
        }
        if !categories.iter().any(|prior| prior == name) {
            categories.push(name.to_owned());
        }
    }
    // Linked sources may carry more labels than the local import format.
    // Bound the optional display metadata before copying any remote strings.
    let genres = item["genres"]
        .as_array()
        .into_iter()
        .flatten()
        .take(32)
        .filter_map(Value::as_str)
        .filter(|genre| genre.len() <= 128)
        .map(str::to_owned)
        .collect();
    Ok(LegacyBook {
        source_id,
        key: key.to_owned(),
        title: title.to_owned(),
        author: author.to_owned(),
        description: description.to_owned(),
        categories,
        genres: normalize_genres(genres),
        publication_status: integer(item, "status", 6)?,
        last_updated: integer(item, "lastModified", MAX_DATE_MS)? as f64 / 1000.0,
        ..Default::default()
    })
}

fn chapters(
    saved: &mut LegacyBook,
    entries: &[&Value],
    progress: &[&Value],
    deleted: &HashSet<&str>,
    options: &PersonalSelection,
    now: i64,
) -> Result<(), String> {
    let origin = linked::parse_url(&saved.key).map_err(|_| INVALID)?.origin();
    let mut history = HashMap::new();
    for row in progress {
        let Some(key) = row["chapterKey"]
            .as_str()
            .filter(|v| !v.is_empty())
            .or_else(|| {
                row["chapterGlobalId"]
                    .as_str()?
                    .split_once('|')
                    .map(|(_, key)| key)
            })
        else {
            continue;
        };
        let expected = format!("{}|{key}", saved.source_id);
        if deleted.contains(expected.as_str()) {
            continue;
        }
        if row
            .get("chapterGlobalId")
            .is_some_and(|id| id != "" && id != expected.as_str())
        {
            return Err(CONFLICT.into());
        }
        if history.insert(key, *row).is_some() {
            return Err(CONFLICT.into());
        }
    }
    for row in entries {
        let Some(key) = exact_key(row, saved.source_id) else {
            continue;
        };
        if linked::parse_url(key).map_err(|_| INVALID)?.origin() != origin {
            continue;
        }
        let title = field(row, "name")?;
        if !clean(title, 2048) {
            return Err(INVALID.into());
        }
        let mut chapter = LegacyChapter {
            key: key.to_owned(),
            title: title.to_owned(),
            source_order: integer(row, "sourceOrder", i64::MAX)?,
            added_at: integer(row, "dateFetch", MAX_DATE_MS)? as f64 / 1000.0,
            uploaded_at_ms: row["dateUpload"]
                .as_i64()
                .filter(|ms| (1..=MAX_DATE_MS).contains(ms)),
            number: row["number"]
                .as_f64()
                .filter(|n| n.abs() <= f32::MAX as f64)
                .unwrap_or_default() as f32,
            ..Default::default()
        };
        if options.content {
            chapter.text = row["content"].as_str().and_then(text_pages);
        }
        if options.progress {
            chapter.read = flag(row, "read")?;
            chapter.bookmark = flag(row, "bookmark")?;
            chapter.last_page_read = integer(row, "lastPageRead", i64::MAX)?;
            if let Some(position) = history.get(key) {
                chapter.last_read = integer(position, "lastRead", now + 300_000)?;
                if let Some(value) = position.get("progress") {
                    chapter.progress = value
                        .as_f64()
                        .filter(|n| (0.0..=1.0).contains(n))
                        .ok_or(INVALID)?;
                }
            }
        }
        saved.chapters.push(chapter);
    }
    saved.chapters.sort_by_key(|chapter| chapter.source_order);
    Ok(())
}

fn grouped<'a>(
    doc: &'a Value,
    name: &str,
    removed_books: &HashSet<&str>,
    removed_chapters: &HashSet<&str>,
) -> Result<HashMap<&'a str, Vec<&'a Value>>, String> {
    let mut result = HashMap::<&str, Vec<&Value>>::new();
    let mut seen = HashSet::new();
    for row in list(doc, name, CHAPTERS)? {
        let global = field(row, "bookGlobalId")?;
        if removed_books.contains(global) {
            continue;
        }
        if name == "chapters" {
            let id = field(row, "globalId")?;
            if removed_chapters.contains(id) {
                continue;
            }
            if !seen.insert(id) {
                return Err(CONFLICT.into());
            }
        }
        result.entry(global).or_default().push(row);
    }
    Ok(result)
}

fn candidates(
    conn: &Connection,
    doc: &Value,
    options: &PersonalSelection,
) -> Result<(RecoveryPlan, LegacyBackup, bool), String> {
    if !options.books
        || !doc.is_object()
        || doc.get("version").is_some_and(|v| v.as_i64() != Some(1))
    {
        return Err(INVALID.into());
    }
    Budget(BYTES).charge(doc)?;
    // A book and a chapter can share the same source and URL.
    let mut removed_books = HashSet::new();
    let mut removed_chapters = HashSet::new();
    for marker in list(doc, "tombstones", CHAPTERS)? {
        match field(marker, "itemType")? {
            "BOOK" => {
                removed_books.insert(field(marker, "globalId")?);
            }
            "CHAPTER" => {
                removed_chapters.insert(field(marker, "globalId")?);
            }
            _ => {}
        }
    }
    let entries = if options.chapters {
        grouped(doc, "chapters", &removed_books, &removed_chapters)?
    } else {
        HashMap::new()
    };
    let history = if options.chapters && options.progress {
        grouped(doc, "progress", &removed_books, &removed_chapters)?
    } else {
        HashMap::new()
    };
    let legacy = restore::table_exists(conn, "legacy_books").map_err(storage)?;
    let mut duplicate = conn.prepare(if legacy {
        "SELECT EXISTS(SELECT 1 FROM legacy_books WHERE source_id=?1 AND book_key=?2)
             OR EXISTS(SELECT 1 FROM linked_books WHERE source_id=CAST(?1 AS TEXT) AND book_url=?2)
             OR EXISTS(SELECT 1 FROM books WHERE digest=?3)"
    } else {
        "SELECT EXISTS(SELECT 1 FROM linked_books WHERE source_id=CAST(?1 AS TEXT) AND book_url=?2)
             OR EXISTS(SELECT 1 FROM books WHERE digest=?3)"
    }).map_err(storage)?;
    let now: i64 = conn
        .query_row("SELECT unixepoch()*1000", [], |row| row.get(0))
        .map_err(storage)?;
    let mut seen = HashSet::new();
    let mut backup = LegacyBackup::default();
    let mut result = RecoveryPlan::default();
    let mut eligible = Vec::new();
    for item in list(doc, "books", BOOKS)? {
        let global = field(item, "globalId")?;
        if removed_books.contains(global) || item.get("favorite").is_some_and(|v| v != true) {
            continue;
        }
        let source = item["sourceId"].as_i64().ok_or(INVALID)?;
        let Some(key) = exact_key(item, source) else {
            continue;
        };
        if !seen.insert(global) {
            return Err(CONFLICT.into());
        }
        let digest = restore::legacy_digest(source, key);
        if duplicate
            .query_row(params![source, key, digest.as_slice()], |r| {
                r.get::<_, bool>(0)
            })
            .map_err(storage)?
        {
            result.duplicates += 1;
            continue;
        }
        let mut saved = book(item, source, key)?;
        if let Some(rows) = entries.get(global) {
            let positions = history.get(global).map(Vec::as_slice).unwrap_or_default();
            chapters(&mut saved, rows, positions, &removed_chapters, options, now)?;
        }
        let pending = saved.chapters.is_empty();
        result.pending += u32::from(pending);
        eligible.push((global, saved.chapters.len()));
        if result.titles.len() < 8 {
            result.titles.push(saved.title.chars().take(128).collect());
        }
        backup.books.push(saved);
    }
    drop(duplicate);
    eligible.sort_unstable();
    result.fingerprint = hex_digest(&Sha256::digest(
        serde_json::to_vec(&eligible).map_err(|_| INVALID)?,
    ));
    Ok((result, backup, legacy))
}

pub(super) fn plan(
    conn: &Connection,
    doc: &Value,
    options: &PersonalSelection,
    apply: bool,
) -> Result<RecoveryPlan, String> {
    if apply && conn.is_autocommit() {
        return Err(INVALID.into());
    }
    let (mut result, backup, legacy) = candidates(conn, doc, options)?;
    if backup.books.is_empty() {
        return Ok(result);
    }
    capacity(conn, &backup, legacy)?;
    let report = restore::merge_legacy(conn, backup, apply).map_err(|_| "personal.storage")?;
    if report.duplicates != 0 {
        return Err(CONFLICT.into());
    }
    result.added = report.added;
    result.unavailable = report.unavailable;
    Ok(result)
}

/// Private to one transaction. Each choice points at its exact validated
/// candidate in manifest order, including favorites with no chapters yet.
pub(in crate::data::cloud_sync) struct Selection {
    pub choices: Vec<PersonalRecoveryBook>,
    backup: LegacyBackup,
    legacy: bool,
}

pub(in crate::data::cloud_sync) fn recovery_options(
    conn: &Connection,
    doc: &Value,
    options: &PersonalSelection,
) -> Result<(RecoveryPlan, Selection), String> {
    let (mut result, backup, legacy) = candidates(conn, doc, options)?;
    let mut choices = Vec::with_capacity(backup.books.len());
    for (slot, book) in backup.books.iter().enumerate() {
        let chapters = book.chapters.len() as u32;
        let downloaded = book
            .chapters
            .iter()
            .filter(|row| row.text.is_some())
            .count() as u32;
        result.added += u32::from(chapters != 0);
        result.unavailable += chapters - downloaded;
        choices.push(PersonalRecoveryBook {
            slot: slot as u32,
            title: book.title.trim().chars().take(128).collect(),
            author: book.author.trim().chars().take(64).collect(),
            chapters,
            downloaded,
        });
    }
    Ok((
        result,
        Selection {
            choices,
            backup,
            legacy,
        },
    ))
}

pub(in crate::data::cloud_sync) fn recover_selected(
    conn: &Connection,
    selection: Selection,
    slots: &[u32],
) -> Result<RecoveryPlan, String> {
    if conn.is_autocommit() || slots.is_empty() {
        return Err(INVALID.into());
    }
    let mut result = RecoveryPlan::default();
    let mut approved = slots.iter().copied().peekable();
    let mut subset = LegacyBackup::default();
    for (choice, book) in selection.choices.into_iter().zip(selection.backup.books) {
        if approved.peek() != Some(&choice.slot) {
            continue;
        }
        approved.next();
        if choice.chapters == 0 {
            result.pending += 1;
        } else {
            result.added += 1;
            result.unavailable += choice.chapters - choice.downloaded;
        }
        if result.titles.len() < 8 {
            result.titles.push(choice.title);
        }
        subset.books.push(book);
    }
    if approved.next().is_some() {
        return Err("personal.changed".into());
    }
    // Only the approved records enter the legacy planner and writer. A
    // smaller selection may fit even if all missing favorites would not.
    capacity(conn, &subset, selection.legacy)?;
    let report = restore::merge_legacy(conn, subset, true).map_err(|_| "personal.storage")?;
    let pending = report
        .warnings
        .iter()
        .find(|notice| notice.kind == restore::RestoreNoticeKind::PendingBooks)
        .map_or(0, |notice| notice.count);
    if report.duplicates != 0
        || report.added != result.added
        || pending != result.pending
        || report.unavailable != result.unavailable
    {
        return Err("personal.changed".into());
    }
    Ok(result)
}

fn capacity(conn: &Connection, backup: &LegacyBackup, legacy: bool) -> Result<(), String> {
    let count = |sql: &str| -> Result<usize, String> {
        let rows = conn
            .query_row(sql, [], |r| r.get::<_, i64>(0))
            .map_err(storage)?;
        usize::try_from(rows)
            .ok()
            .filter(|&value| value <= crate::data::backup::MAX_MEMBERSHIPS)
            .ok_or_else(|| LIMIT.into())
    };
    let pending = if legacy {
        count("SELECT count(*) FROM legacy_books WHERE book_id IS NULL")?
    } else {
        0
    };
    let mut categories = HashSet::new();
    let mut memberships = 0;
    let mut chapters = 0;
    for book in &backup.books {
        chapters += book.chapters.len();
        if !book.chapters.is_empty() {
            memberships += book.categories.len();
            categories.extend(book.categories.iter());
        }
    }
    if pending + count("SELECT count(*) FROM books")? + backup.books.len() > 10_000
        || count("SELECT count(*) FROM chapters")? + chapters > 100_000
        || count("SELECT count(*) FROM membership")? + memberships
            > crate::data::backup::MAX_MEMBERSHIPS
        || categories.len() > 10_000
    {
        return Err(LIMIT.into());
    }
    let mut total = count("SELECT count(*) FROM categories")?;
    let mut found = conn
        .prepare("SELECT 1 FROM categories WHERE name=?1")
        .map_err(storage)?;
    for name in categories {
        if !found.exists([name]).map_err(storage)? {
            total += 1;
        }
    }
    if total > 10_000 {
        return Err(LIMIT.into());
    }
    Ok(())
}
