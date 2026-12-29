//! Import-only decoder for IReader JSON backup formats (LibraryBackup and cloud BackupData).
//! Never installs sources, follows URLs, or applies untrusted settings.
use super::super::backup::LIMIT;
use super::super::local::details::normalize_genres;
use super::super::restore::{RestoreNotice, RestoreNoticeKind};
use super::{
    Decoded, INVALID, LegacyBackup, LegacyBook, LegacyChapter, MAX_BOOKS, MAX_CHAPTERS,
    MAX_DATE_MS, page_text,
};
use serde::Deserialize;
use std::collections::{HashMap, HashSet};

const MAX_FIELD_BYTES: usize = 64 * 1024;
const MAX_CATEGORIES: usize = 4096;
const MAX_CATEGORY_LINKS: usize = 100_000;
const MAX_CHAPTER_BYTES: usize = 8 * 1024 * 1024;

fn bounded_field(value: String) -> Result<String, String> {
    if value.len() > MAX_FIELD_BYTES {
        return Err(LIMIT.into());
    }
    Ok(value)
}

fn valid_seconds(ms: i64, unsupported: &mut bool) -> f64 {
    if !(0..=MAX_DATE_MS).contains(&ms) {
        *unsupported = true;
        return 0.0;
    }
    ms as f64 / 1000.0
}

#[derive(Deserialize)]
struct RootProbe {
    books: Option<Vec<serde_json::Value>>,
    novels: Option<Vec<serde_json::Value>>,
}

// ── LibraryBackup (LibraryBackup.kt) ─────────────────────────────────────────

#[derive(Deserialize)]
struct LibraryBackupJson {
    #[serde(default)]
    books: Vec<LibraryBookJson>,
    #[serde(default)]
    categories: Vec<LibraryCategoryJson>,
    #[serde(default)]
    preferences: Option<serde_json::Value>,
    #[serde(default)]
    statistics: Option<serde_json::Value>,
}

#[derive(Deserialize)]
struct LibraryCategoryJson {
    #[serde(default)]
    id: i64,
    #[serde(default)]
    name: String,
    #[serde(default)]
    order: i64,
}

#[derive(Deserialize)]
struct LibraryBookJson {
    #[serde(rename = "sourceId")]
    source_id: i64,
    key: String,
    title: String,
    #[serde(default)]
    author: String,
    #[serde(default)]
    description: String,
    #[serde(default)]
    genres: Vec<String>,
    #[serde(default)]
    status: i64,
    #[serde(default)]
    cover: String,
    #[serde(rename = "lastUpdate", default)]
    last_update: i64,
    #[serde(default)]
    chapters: Vec<LibraryChapterJson>,
    #[serde(default)]
    categories: Vec<i64>,
    #[serde(default)]
    tracking: Vec<serde_json::Value>,
}

#[derive(Deserialize)]
struct LibraryChapterJson {
    key: String,
    #[serde(default)]
    name: String,
    #[serde(default)]
    read: bool,
    #[serde(default)]
    bookmark: bool,
    #[serde(rename = "lastPageRead", default)]
    last_page_read: i64,
    #[serde(rename = "chapterNumber", default)]
    chapter_number: f32,
    #[serde(rename = "sourceOrder", default)]
    source_order: i64,
    #[serde(rename = "dateFetch", default)]
    date_fetch: i64,
    #[serde(rename = "dateUpload", default)]
    date_upload: i64,
    #[serde(default)]
    content: Option<serde_json::Value>,
}

// ── BackupData (BackupModels.kt / Google Drive JSON) ─────────────────────────

#[derive(Deserialize)]
struct BackupDataJson {
    #[serde(default)]
    novels: Vec<DriveBookJson>,
    #[serde(default)]
    chapters: Vec<DriveChapterJson>,
    #[serde(rename = "readingProgress", default)]
    reading_progress: Vec<DriveProgressJson>,
    #[serde(default)]
    settings: HashMap<String, String>,
}

#[derive(Deserialize)]
struct DriveBookJson {
    #[serde(default)]
    id: i64,
    #[serde(rename = "sourceId")]
    source_id: i64,
    key: String,
    title: String,
    #[serde(default)]
    author: String,
    #[serde(default)]
    description: String,
    #[serde(default)]
    genres: Vec<String>,
    #[serde(default)]
    status: i64,
    #[serde(default)]
    cover: String,
    #[serde(rename = "lastUpdate", default)]
    last_update: i64,
}

#[derive(Deserialize)]
struct DriveChapterJson {
    #[serde(default)]
    id: i64,
    #[serde(rename = "bookId")]
    book_id: i64,
    key: String,
    #[serde(default)]
    name: String,
    #[serde(default)]
    read: bool,
    #[serde(default)]
    bookmark: bool,
    #[serde(rename = "lastPageRead", default)]
    last_page_read: i64,
    #[serde(default)]
    number: f32,
    #[serde(rename = "sourceOrder", default)]
    source_order: i64,
    #[serde(rename = "dateFetch", default)]
    date_fetch: i64,
    #[serde(rename = "dateUpload", default)]
    date_upload: i64,
    #[serde(default)]
    content: Option<serde_json::Value>,
}

#[derive(Deserialize)]
struct DriveProgressJson {
    #[serde(rename = "bookId")]
    book_id: i64,
    #[serde(rename = "chapterId")]
    chapter_id: i64,
    #[serde(rename = "lastPageRead", default)]
    last_page_read: i64,
    #[serde(rename = "lastReadTime", default)]
    last_read_time: i64,
}

fn extract_json_content(
    content: Option<serde_json::Value>,
    skipped: &mut usize,
    uncertain_text: &mut bool,
) -> Result<Option<String>, String> {
    let Some(value) = content else {
        return Ok(None);
    };
    match value {
        serde_json::Value::Null => Ok(None),
        serde_json::Value::String(raw) => {
            let mut pages = 1;
            page_text(raw.as_bytes(), false, skipped, uncertain_text, &mut pages)
        }
        serde_json::Value::Array(items) => {
            if items.is_empty() {
                return Ok(None);
            }
            let mut parts = Vec::new();
            let mut total = 0usize;
            for item in items {
                match item {
                    serde_json::Value::String(s) => {
                        let trimmed = s.trim();
                        if !trimmed.is_empty() {
                            total += trimmed.len() + 2;
                            if total > MAX_CHAPTER_BYTES {
                                return Err(LIMIT.into());
                            }
                            parts.push(trimmed.to_owned());
                        }
                    }
                    serde_json::Value::Object(mut obj) => {
                        let kind = obj.remove("type").and_then(|v| match v {
                            serde_json::Value::String(s) => Some(s),
                            _ => None,
                        });
                        let text = obj.remove("text").and_then(|v| match v {
                            serde_json::Value::String(s) => Some(s),
                            _ => None,
                        });
                        let is_text = match kind.as_deref() {
                            Some("ireader.core.source.model.Text" | "Text") => true,
                            None => text.is_some(),
                            _ => false,
                        };
                        if is_text {
                            if let Some(t) = text
                                && !t.trim().is_empty()
                            {
                                total += t.len() + 2;
                                if total > MAX_CHAPTER_BYTES {
                                    return Err(LIMIT.into());
                                }
                                parts.push(t);
                            }
                        } else {
                            *skipped += 1;
                        }
                    }
                    _ => *skipped += 1,
                }
            }
            Ok((!parts.is_empty()).then(|| parts.join("\n\n")))
        }
        _ => {
            *skipped += 1;
            Ok(None)
        }
    }
}

pub(super) fn decode(bytes: &[u8]) -> Result<Decoded, String> {
    let text = std::str::from_utf8(bytes).map_err(|_| INVALID)?;
    let probe: RootProbe = serde_json::from_str(text).map_err(|_| INVALID)?;
    match (probe.books.is_some(), probe.novels.is_some()) {
        (true, false) => decode_library_backup(text),
        (false, true) => decode_backup_data(text),
        _ => Err(INVALID.into()),
    }
}

fn decode_library_backup(text: &str) -> Result<Decoded, String> {
    let parsed: LibraryBackupJson = serde_json::from_str(text).map_err(|_| INVALID)?;
    if parsed.books.is_empty() {
        return Err("No IReader books in this backup.".into());
    }
    if parsed.books.len() > MAX_BOOKS || parsed.categories.len() > MAX_CATEGORIES {
        return Err(LIMIT.into());
    }

    let mut by_id = HashMap::new();
    let mut by_order = HashMap::new();
    for cat in parsed.categories {
        let name = cat.name.trim();
        if name.is_empty() {
            continue;
        }
        if name.len() > 512 {
            return Err(LIMIT.into());
        }
        by_id.insert(cat.id, name.to_owned());
        by_order.entry(cat.order).or_insert_with(|| name.to_owned());
    }

    let mut backup = LegacyBackup::default();
    let mut seen_books = HashSet::new();
    let mut total_chapters = 0usize;
    let mut total_links = 0usize;
    let mut missing = 0usize;
    let mut empty_books = 0u32;
    let mut skipped_pages = 0usize;
    let mut uncertain_text = false;
    let mut excluded_trackers = 0u32;
    let mut unsupported = false;

    for raw in parsed.books {
        let key = bounded_field(raw.key)?;
        let title = bounded_field(raw.title)?;
        if key.is_empty() || title.trim().is_empty() {
            return Err("Missing IReader book key or title.".into());
        }
        if !seen_books.insert((raw.source_id, key.clone())) {
            return Err("Duplicate IReader source and book key.".into());
        }
        excluded_trackers = excluded_trackers.saturating_add(raw.tracking.len() as u32);
        let author = bounded_field(raw.author)?;
        let description = bounded_field(raw.description)?;
        let cover = bounded_field(raw.cover)?;
        let publication_status = if (0..=6).contains(&raw.status) {
            raw.status
        } else {
            unsupported = true;
            0
        };
        let last_updated = valid_seconds(raw.last_update, &mut unsupported);
        let raw_genre_count = raw.genres.len();
        let genres = normalize_genres(raw.genres);
        unsupported |= genres.len() != raw_genre_count;

        let mut categories = Vec::new();
        for cat_ref in raw.categories {
            total_links += 1;
            if total_links > MAX_CATEGORY_LINKS {
                return Err(LIMIT.into());
            }
            if let Some(name) = by_id.get(&cat_ref).or_else(|| by_order.get(&cat_ref)) {
                if !categories.iter().any(|existing| existing == name) {
                    categories.push(name.clone());
                }
            } else {
                unsupported = true;
            }
        }

        let mut chapter_keys = HashSet::new();
        let mut chapters = Vec::with_capacity(raw.chapters.len());
        for ch in raw.chapters {
            total_chapters += 1;
            if total_chapters > MAX_CHAPTERS {
                return Err(LIMIT.into());
            }
            let ch_key = bounded_field(ch.key)?;
            if ch_key.is_empty() {
                return Err("IReader chapter has no key.".into());
            }
            if !chapter_keys.insert(ch_key.clone()) {
                return Err("Duplicate IReader chapter key.".into());
            }
            let ch_title = bounded_field(ch.name)?;
            let added_at = valid_seconds(ch.date_fetch, &mut unsupported);
            let uploaded_at_ms = match ch.date_upload {
                0 => None,
                ms @ 1..=MAX_DATE_MS => Some(ms),
                _ => {
                    unsupported = true;
                    None
                }
            };
            let text = extract_json_content(ch.content, &mut skipped_pages, &mut uncertain_text)?;
            if text.is_none() {
                missing += 1;
            }
            chapters.push(LegacyChapter {
                key: ch_key,
                title: ch_title,
                text,
                read: ch.read,
                bookmark: ch.bookmark,
                added_at,
                uploaded_at_ms,
                last_page_read: ch.last_page_read,
                last_read: 0,
                progress: 0.0,
                source_order: ch.source_order,
                number: if ch.chapter_number.is_finite() {
                    ch.chapter_number
                } else {
                    0.0
                },
            });
        }
        chapters.sort_by_key(|c| c.source_order);
        if chapters.is_empty() {
            empty_books += 1;
        }
        backup.books.push(LegacyBook {
            source_id: raw.source_id,
            key,
            title,
            author,
            description,
            cover,
            publication_status,
            last_updated,
            categories,
            genres,
            chapters,
        });
    }

    push_warnings(
        &mut backup.warnings,
        missing,
        empty_books,
        skipped_pages,
        excluded_trackers,
        u32::from(parsed.statistics.is_some()),
        u32::from(parsed.preferences.is_some()),
        unsupported,
    );

    Ok(Decoded {
        backup,
        uncertain_text,
    })
}

fn decode_backup_data(text: &str) -> Result<Decoded, String> {
    let parsed: BackupDataJson = serde_json::from_str(text).map_err(|_| INVALID)?;
    if parsed.novels.is_empty() {
        return Err("No IReader books in this backup.".into());
    }
    if parsed.novels.len() > MAX_BOOKS || parsed.chapters.len() > MAX_CHAPTERS {
        return Err(LIMIT.into());
    }

    let mut progress_map: HashMap<(i64, i64), (i64, i64)> = HashMap::new();
    let mut unsupported = false;
    for entry in parsed.reading_progress {
        let time = if (0..=MAX_DATE_MS).contains(&entry.last_read_time) {
            entry.last_read_time
        } else {
            unsupported = true;
            0
        };
        let slot = progress_map
            .entry((entry.book_id, entry.chapter_id))
            .or_insert((0, 0));
        if time >= slot.0 {
            *slot = (time, entry.last_page_read);
        }
    }

    let mut chapters_by_book: HashMap<i64, Vec<DriveChapterJson>> = HashMap::new();
    for ch in parsed.chapters {
        chapters_by_book.entry(ch.book_id).or_default().push(ch);
    }

    let mut backup = LegacyBackup::default();
    let mut seen_books = HashSet::new();
    let mut missing = 0usize;
    let mut empty_books = 0u32;
    let mut skipped_pages = 0usize;
    let mut uncertain_text = false;

    for raw in parsed.novels {
        let key = bounded_field(raw.key)?;
        let title = bounded_field(raw.title)?;
        if key.is_empty() || title.trim().is_empty() {
            return Err("Missing IReader book key or title.".into());
        }
        if !seen_books.insert((raw.source_id, key.clone())) {
            return Err("Duplicate IReader source and book key.".into());
        }
        let author = bounded_field(raw.author)?;
        let description = bounded_field(raw.description)?;
        let cover = bounded_field(raw.cover)?;
        let publication_status = if (0..=6).contains(&raw.status) {
            raw.status
        } else {
            unsupported = true;
            0
        };
        let last_updated = valid_seconds(raw.last_update, &mut unsupported);
        let raw_genre_count = raw.genres.len();
        let genres = normalize_genres(raw.genres);
        unsupported |= genres.len() != raw_genre_count;

        let raw_chapters = chapters_by_book.remove(&raw.id).unwrap_or_default();
        let mut chapter_keys = HashSet::new();
        let mut chapters = Vec::with_capacity(raw_chapters.len());
        for ch in raw_chapters {
            let ch_key = bounded_field(ch.key)?;
            if ch_key.is_empty() {
                return Err("IReader chapter has no key.".into());
            }
            if !chapter_keys.insert(ch_key.clone()) {
                return Err("Duplicate IReader chapter key.".into());
            }
            let ch_title = bounded_field(ch.name)?;
            let added_at = valid_seconds(ch.date_fetch, &mut unsupported);
            let uploaded_at_ms = match ch.date_upload {
                0 => None,
                ms @ 1..=MAX_DATE_MS => Some(ms),
                _ => {
                    unsupported = true;
                    None
                }
            };
            let (last_read, progress_page) = progress_map
                .get(&(raw.id, ch.id))
                .copied()
                .unwrap_or((0, ch.last_page_read));
            let text = extract_json_content(ch.content, &mut skipped_pages, &mut uncertain_text)?;
            if text.is_none() {
                missing += 1;
            }
            chapters.push(LegacyChapter {
                key: ch_key,
                title: ch_title,
                text,
                read: ch.read,
                bookmark: ch.bookmark,
                added_at,
                uploaded_at_ms,
                last_page_read: progress_page.max(ch.last_page_read),
                last_read,
                progress: 0.0,
                source_order: ch.source_order,
                number: if ch.number.is_finite() {
                    ch.number
                } else {
                    0.0
                },
            });
        }
        chapters.sort_by_key(|c| c.source_order);
        if chapters.is_empty() {
            empty_books += 1;
        }
        backup.books.push(LegacyBook {
            source_id: raw.source_id,
            key,
            title,
            author,
            description,
            cover,
            publication_status,
            last_updated,
            categories: Vec::new(),
            genres,
            chapters,
        });
    }

    push_warnings(
        &mut backup.warnings,
        missing,
        empty_books,
        skipped_pages,
        0,
        0,
        parsed.settings.len() as u32,
        unsupported,
    );

    Ok(Decoded {
        backup,
        uncertain_text,
    })
}

#[allow(clippy::too_many_arguments)]
fn push_warnings(
    warnings: &mut Vec<RestoreNotice>,
    missing: usize,
    empty_books: u32,
    skipped_pages: usize,
    excluded_trackers: u32,
    excluded_statistics: u32,
    excluded_settings: u32,
    unsupported: bool,
) {
    if missing > 0 {
        warnings.push(RestoreNotice::new(
            RestoreNoticeKind::MissingOfflineText,
            missing as u32,
        ));
    }
    if empty_books > 0 {
        warnings.push(RestoreNotice::new(
            RestoreNoticeKind::BooksWithoutChapters,
            empty_books,
        ));
    }
    if skipped_pages > 0 {
        warnings.push(RestoreNotice::new(
            RestoreNoticeKind::SkippedPages,
            skipped_pages as u32,
        ));
    }
    if excluded_trackers > 0 {
        warnings.push(RestoreNotice::new(
            RestoreNoticeKind::ExcludedTrackers,
            excluded_trackers,
        ));
    }
    if excluded_statistics > 0 {
        warnings.push(RestoreNotice::new(
            RestoreNoticeKind::ExcludedStatistics,
            excluded_statistics,
        ));
    }
    if excluded_settings > 0 {
        warnings.push(RestoreNotice::new(
            RestoreNoticeKind::ExcludedSettings,
            excluded_settings,
        ));
    }
    if unsupported {
        warnings.push(RestoreNotice::new(RestoreNoticeKind::UnsupportedFields, 0));
    }
}
