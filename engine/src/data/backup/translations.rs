//! Each translation follows its owning book. Device-specific book IDs and
//! derived counts are never trusted or copied from the archive.
use super::{BackupBook, BackupChapter, Frames, INVALID, LIMIT, Record, db_error};
use crate::domain::translations::{MAX_TEXT_BYTES, TranslationRecord};
use prost::Message;
use rusqlite::{Connection, OptionalExtension, params};
use std::io::{Read, Write};

#[derive(Message)]
struct BackupTranslation {
    #[prost(uint32, tag = "1")]
    ordinal: u32,
    #[prost(string, tag = "2")]
    title: String,
    #[prost(string, tag = "3")]
    source_lang: String,
    #[prost(string, tag = "4")]
    target_lang: String,
    #[prost(string, tag = "5")]
    source_hash: String,
    #[prost(string, tag = "6")]
    text: String,
    #[prost(int64, tag = "7")]
    updated_at_ms: i64,
}

impl Record for BackupTranslation {
    const MAX_BYTES: usize = MAX_TEXT_BYTES + 16 * 1024;
}

impl BackupTranslation {
    fn checked(self, book_id: u32, chapters: u32) -> Result<TranslationRecord, String> {
        if self.ordinal >= chapters {
            return Err(INVALID.into());
        }
        let entry = TranslationRecord {
            book_id,
            chapter_index: self.ordinal,
            title: self.title,
            source_lang: self.source_lang,
            target_lang: self.target_lang,
            source_hash: self.source_hash,
            text: self.text,
            updated_at_ms: self.updated_at_ms,
        };
        entry.validate()?;
        Ok(entry)
    }
}

pub(super) fn write(
    conn: &Connection,
    out: &mut Frames<impl Write>,
    id: i64,
    book: &BackupBook,
) -> Result<(), String> {
    let mut statement = conn
        .prepare_cached(
            "SELECT ordinal,title,source_lang,target_lang,source_hash,text,updated_at_ms
         FROM saved_translations WHERE book_id=? ORDER BY ordinal",
        )
        .map_err(db_error)?;
    let mut rows = statement.query([id]).map_err(db_error)?;
    let mut count = 0;
    while let Some(row) = rows.next().map_err(db_error)? {
        let frame = BackupTranslation {
            ordinal: row.get(0).map_err(db_error)?,
            title: row.get(1).map_err(db_error)?,
            source_lang: row.get(2).map_err(db_error)?,
            target_lang: row.get(3).map_err(db_error)?,
            source_hash: row.get(4).map_err(db_error)?,
            text: row.get(5).map_err(db_error)?,
            updated_at_ms: row.get(6).map_err(db_error)?,
        };
        out.put(&frame)?;
        frame.checked(u32::try_from(id).map_err(|_| LIMIT)?, book.count)?;
        count += 1;
    }
    if count != book.translation_count {
        return Err(INVALID.into());
    }
    Ok(())
}

pub(super) fn read(
    input: &mut Frames<impl Read>,
    archive_book: u32,
    book: &BackupBook,
) -> Result<Vec<TranslationRecord>, String> {
    let mut records = Vec::new();
    let mut previous = None;
    for _ in 0..book.translation_count {
        let frame: BackupTranslation = input.get()?;
        if previous.is_some_and(|ordinal| ordinal >= frame.ordinal) {
            return Err(INVALID.into());
        }
        previous = Some(frame.ordinal);
        records.push(frame.checked(archive_book, book.count)?);
    }
    Ok(records)
}

/// Duplicate linked books may have different chapter order or newer content.
/// Match source identities before attaching any translated text.
pub(super) fn remap(
    conn: &Connection,
    id: u32,
    book: &BackupBook,
    chapter: &BackupChapter,
    entry: &mut TranslationRecord,
) -> rusqlite::Result<bool> {
    let Some(ordinal) = super::matched_ordinal(conn, id, book, chapter, entry.chapter_index)?
    else {
        return Ok(false);
    };
    let matches = conn
        .prepare_cached(
            "SELECT c.body, c.available, t.book_id, t.source_hash
             FROM chapters c LEFT JOIN saved_translations t
               ON t.book_id=c.book_id AND t.ordinal=c.ordinal
             WHERE c.book_id=? AND c.ordinal=?",
        )?
        .query_row(params![id, ordinal], |row| {
            if !row.get::<_, bool>(1)? {
                if chapter.link_url.is_none() && chapter.source.is_none() {
                    return Ok(false);
                }
                // A link identifies the chapter, not the revision translated.
                // It can fill an empty slot, but replacing a local translation
                // requires a recognizable fingerprint for the same original.
                if row.get::<_, Option<i64>>(2)?.is_none() {
                    return Ok(true);
                }
                let local = row.get_ref(3)?.as_str()?;
                return Ok(entry.known_hash()
                    && entry.source_hash.eq_ignore_ascii_case(local)
                    && (!chapter.available || entry.matches(&chapter.body)));
            }
            let body = row.get_ref(0)?.as_str()?;
            Ok(if entry.known_hash() {
                entry.matches(body)
            } else {
                // Older provider-specific fingerprints may be opaque. Only
                // merge these if both copies of the original agree exactly.
                chapter.available && chapter.body == body
            })
        })
        .optional()?
        .unwrap_or(false);
    entry.book_id = id;
    entry.chapter_index = ordinal;
    Ok(matches)
}
