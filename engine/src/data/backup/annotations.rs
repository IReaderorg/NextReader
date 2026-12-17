//! Independently framed annotation records keep counts and decoding bounded.
use super::{BackupChapter, INVALID, LIMIT, Record};
use crate::domain::annotations::{
    AnchorCursor, CONTEXT_CHARS, MAX_ANNOTATIONS, validate_note, validate_quote,
};
use prost::Message;
use rusqlite::{Connection, Row, params};
use sha2::{Digest, Sha256};
use std::collections::HashSet;

#[derive(Message)]
pub(super) struct BackupAnnotation {
    #[prost(uint32, tag = "1")]
    ordinal: u32,
    #[prost(uint32, tag = "2")]
    start: u32,
    #[prost(uint32, tag = "3")]
    end: u32,
    #[prost(string, tag = "4")]
    quote: String,
    #[prost(string, tag = "5")]
    note: String,
    #[prost(uint32, tag = "6")]
    color: u32,
    #[prost(uint32, tag = "7")]
    revision: u32,
    #[prost(double, tag = "8")]
    updated_at: f64,
    #[prost(bytes = "vec", tag = "9")]
    hash: Vec<u8>,
    #[prost(string, tag = "10")]
    prefix: String,
    #[prost(string, tag = "11")]
    suffix: String,
}

impl Record for BackupAnnotation {
    const MAX_BYTES: usize = 25 * 1024;
}

impl BackupAnnotation {
    pub(super) fn read(row: &Row<'_>) -> rusqlite::Result<Self> {
        Ok(Self {
            ordinal: row.get(0)?,
            start: row.get(1)?,
            end: row.get(2)?,
            quote: row.get(3)?,
            note: row.get(4)?,
            color: row.get(5)?,
            revision: row.get(6)?,
            updated_at: row.get(7)?,
            hash: row.get(8)?,
            prefix: row.get(9)?,
            suffix: row.get(10)?,
        })
    }
    pub(super) fn insert(&self, conn: &Connection, book_id: i64) -> rusqlite::Result<()> {
        conn.prepare_cached("INSERT INTO annotations(book_id,ordinal,start_utf16,end_utf16,quote,note,color,revision,updated_at,body_hash,prefix,suffix)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?)")?.execute(params![book_id,self.ordinal,self.start,self.end,self.quote,self.note,
            self.color,self.revision,self.updated_at,self.hash,self.prefix,self.suffix])?;
        Ok(())
    }
}

pub(super) fn validate(
    marks: &[BackupAnnotation],
    chapters: &[BackupChapter],
    migrated: bool,
) -> Result<(), String> {
    let mut previous = None;
    let mut digest = None;
    let mut seen = HashSet::new();
    let mut cursor = AnchorCursor::default();
    for mark in marks {
        let chapter = chapters.get(mark.ordinal as usize).ok_or(INVALID)?;
        if previous != Some(mark.ordinal) {
            if previous.is_some_and(|i| i > mark.ordinal) {
                return Err(INVALID.into());
            }
            previous = Some(mark.ordinal);
            seen.clear();
            cursor = AnchorCursor::default();
            digest = chapter
                .available
                .then(|| Sha256::digest(chapter.body.as_bytes()));
        }
        if seen.len() >= MAX_ANNOTATIONS as usize {
            return Err(LIMIT.into());
        }
        validate_quote(mark.start, mark.end, &mark.quote)?;
        validate_note(&mark.note, mark.color)?;
        if mark.hash.len() != 32
            || !seen.insert((&mark.hash, mark.start, mark.end))
            || mark.prefix.chars().count() > CONTEXT_CHARS
            || mark.suffix.chars().count() > CONTEXT_CHARS
            || mark.revision == 0
            || mark.revision == u32::MAX
            || mark.end > 96 * 1024 * 1024
            || !mark.updated_at.is_finite()
            || mark.updated_at <= 0.0
        {
            return Err(INVALID.into());
        }
        if digest.as_ref().is_some_and(|d| d[..] == mark.hash) {
            let (prefix, suffix) = cursor.locate(&chapter.body, mark.start, &mark.quote)?;
            if prefix != mark.prefix || suffix != mark.suffix {
                return Err(INVALID.into());
            }
        } else if chapter.link_url.is_none() && !migrated {
            // A migrated chapter may have changed before it was detached.
            return Err(INVALID.into());
        }
    }
    Ok(())
}
