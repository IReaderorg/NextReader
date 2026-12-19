//! A book review, if present, precedes its chapter reviews in ordinal order.
//! The absent chapter index distinguishes a book from its first chapter.
use super::{BackupBook, Frames, INVALID, LIMIT, Record, db_error};
use crate::data::{feature_preferences, reviews as stored};
use crate::domain::reviews::{
    MAX_BODY_BYTES, MAX_CHAPTER_REVIEWS, MAX_LIST_BYTES, MAX_TITLE_BYTES, ReviewRecord,
};
use prost::Message;
use rusqlite::Connection;
use std::collections::HashSet;
use std::io::{Read, Write};

#[derive(Message)]
struct BackupReview {
    #[prost(uint32, optional, tag = "1")]
    ordinal: Option<u32>,
    #[prost(uint32, tag = "2")]
    rating: u32,
    #[prost(string, tag = "3")]
    title: String,
    #[prost(string, tag = "4")]
    body: String,
    #[prost(bool, tag = "5")]
    spoiler: bool,
    #[prost(int64, tag = "6")]
    updated_at_us: i64,
}

impl Record for BackupReview {
    const MAX_BYTES: usize = MAX_TITLE_BYTES + MAX_BODY_BYTES + 64;
}

#[derive(Default)]
struct ReviewBatch {
    previous: Option<Option<u32>>,
    chapters: usize,
    bytes: usize,
}

impl ReviewBatch {
    fn checked(
        &mut self,
        frame: BackupReview,
        book_id: u32,
        count: u32,
    ) -> Result<ReviewRecord, String> {
        if self.previous.is_some_and(|index| index >= frame.ordinal)
            || frame.ordinal.is_some_and(|index| index >= count)
        {
            return Err(INVALID.into());
        }
        self.previous = Some(frame.ordinal);
        if frame.ordinal.is_some() {
            self.chapters += 1;
            self.bytes += frame.title.len() + frame.body.len();
            if self.chapters > MAX_CHAPTER_REVIEWS || self.bytes > MAX_LIST_BYTES {
                return Err(LIMIT.into());
            }
        }
        let review = ReviewRecord {
            book_id,
            chapter_index: frame.ordinal,
            rating: frame.rating,
            title: frame.title,
            body: frame.body,
            spoiler: frame.spoiler,
            updated_at_us: frame.updated_at_us,
        };
        review.validate()?;
        Ok(review)
    }
}

pub(super) fn write(
    conn: &Connection,
    out: &mut Frames<impl Write>,
    id: i64,
    book: &BackupBook,
) -> Result<(), String> {
    let mut statement = conn.prepare_cached(
        "SELECT NULL AS ordinal,rating,title,body,spoiler,updated_at_us FROM book_reviews WHERE book_id=?1
         UNION ALL
         SELECT ordinal,rating,title,body,0,updated_at_us FROM chapter_reviews WHERE book_id=?1
         ORDER BY ordinal"
    ).map_err(db_error)?;
    let mut rows = statement.query([id]).map_err(db_error)?;
    let mut batch = ReviewBatch::default();
    let mut count = 0;
    while let Some(row) = rows.next().map_err(db_error)? {
        let frame = BackupReview {
            ordinal: row.get(0).map_err(db_error)?,
            rating: row.get(1).map_err(db_error)?,
            title: row.get(2).map_err(db_error)?,
            body: row.get(3).map_err(db_error)?,
            spoiler: row.get(4).map_err(db_error)?,
            updated_at_us: row.get(5).map_err(db_error)?,
        };
        out.put(&frame)?;
        batch.checked(frame, u32::try_from(id).map_err(|_| LIMIT)?, book.count)?;
        count += 1;
    }
    if count != book.review_count {
        return Err(INVALID.into());
    }
    Ok(())
}

pub(super) fn read(
    input: &mut Frames<impl Read>,
    archive_book: u32,
    book: &BackupBook,
) -> Result<Vec<ReviewRecord>, String> {
    let mut reviews = Vec::new();
    let mut batch = ReviewBatch::default();
    for _ in 0..book.review_count {
        reviews.push(batch.checked(input.get()?, archive_book, book.count)?);
    }
    Ok(reviews)
}

/// Two valid lists can together exceed the per-book limit. Validate the
/// combined rows once per changed book while the restore can still roll back.
pub(super) fn merge(conn: &Connection, reviews: Vec<ReviewRecord>) -> Result<(), String> {
    let mut changed = HashSet::new();
    for review in reviews {
        if stored::upsert_if_newer(conn, &review)? {
            changed.insert(review.book_id);
        }
    }
    if !changed.is_empty() {
        for id in changed {
            stored::check_chapter_limits(conn, id)?;
        }
        feature_preferences::mark_active(conn, stored::FEATURE_KEY)?;
    }
    Ok(())
}
