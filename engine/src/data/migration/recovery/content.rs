//! Bound reads before materializing bodies or images and retain only the
//! selected content during apply. Both paths use the same source snapshot.
use super::{DAMAGED, LIMIT, STALE, db_error};
use crate::{
    data::{
        chapter_images, translations,
        wasm_sources::parts::{ChapterImage, ChapterParts, MAX_STORED},
    },
    domain::{
        hex_digest,
        linked::{MAX_DOWNLOAD_BYTES, validate_text},
        migration::MigrationRow,
    },
};
use rusqlite::{Connection, params};
use sha2::{Digest, Sha256};

pub(super) const BUDGET: usize = MAX_STORED;

pub(super) struct CopyChapter {
    index: u32,
    body: String,
    images: Vec<ChapterImage>,
    text_hash: String,
    image_revision: Option<String>,
}

impl CopyChapter {
    pub(super) fn hash(&self) -> (String, Option<String>) {
        (self.text_hash.clone(), self.image_revision.clone())
    }

    pub(super) fn save(self, conn: &Connection, id: u32) -> Result<(), String> {
        let changed = conn
            .prepare_cached(
                "UPDATE chapters SET body=?,available=1
             WHERE book_id=? AND ordinal=? AND available=0 AND body=''",
            )
            .map_err(db_error)?
            .execute(params![self.body, id, self.index])
            .map_err(db_error)?;
        if changed != 1 {
            return Err(STALE.into());
        }
        if !self.images.is_empty() {
            chapter_images::save(conn, id, self.index, &self.body, &self.images)?;
        }
        Ok(())
    }
}

pub(super) fn metadata(conn: &Connection, id: u32, row: &mut MigrationRow) -> Result<bool, String> {
    conn.prepare_cached(
        "SELECT c.bookmarked,c.was_read,
                (SELECT count(*) FROM annotations WHERE book_id=?1 AND ordinal=?2),
                octet_length(c.body)<>0 OR EXISTS(
                    SELECT 1 FROM chapter_image_sets WHERE book_id=?1 AND ordinal=?2
                ) OR EXISTS(
                    SELECT 1 FROM translation_jobs WHERE book_id=?1
                    AND (ordinal IS NULL OR ordinal=?2) AND status IN ('queued','running')
                )
         FROM chapters c WHERE c.book_id=?1 AND c.ordinal=?2 AND c.available=0",
    )
    .map_err(db_error)?
    .query_row(params![id, row.index], |r| {
        row.bookmarked = r.get(0)?;
        row.was_read = r.get(1)?;
        row.notes = r.get(2)?;
        r.get(3)
    })
    .map_err(db_error)
}

pub(super) fn protect(row: &mut MigrationRow) {
    row.reason = "protected".into();
    row.target_index = None;
}

pub(super) enum Candidate {
    Copy(CopyChapter),
    Protected,
    PageFull,
}

fn conflicts(
    conn: &Connection,
    id: u32,
    index: u32,
    body: &str,
    digest: &[u8],
) -> Result<bool, String> {
    let conflict: bool = conn
        .prepare_cached(
            "SELECT EXISTS(SELECT 1 FROM annotations
                       WHERE book_id=? AND ordinal=? AND body_hash<>?)",
        )
        .map_err(db_error)?
        .query_row(params![id, index, digest], |r| r.get(0))
        .map_err(db_error)?;
    Ok(conflict
        || translations::get_in(conn, id, index, false)?
            .is_some_and(|t| t.source_hash.is_empty() || !t.matches(body)))
}

pub(in crate::data::migration) fn save_online(
    conn: &Connection,
    id: u32,
    index: u32,
    parts: ChapterParts,
) -> Result<(), String> {
    let body = parts.text;
    let digest = Sha256::digest(body.as_bytes());
    if conflicts(conn, id, index, &body, &digest)? {
        return Err(STALE.into());
    }
    CopyChapter {
        index,
        body,
        images: parts.images,
        text_hash: hex_digest(&digest),
        image_revision: None,
    }
    .save(conn, id)
}

pub(super) fn load(
    conn: &Connection,
    id: u32,
    local_index: u32,
    provider: u32,
    index: u32,
    remaining: &mut usize,
    text_only: bool,
) -> Result<Candidate, String> {
    let (text, pages): (i64, i64) = conn
        .prepare_cached(
            "SELECT octet_length(body),(
            SELECT coalesce(sum(octet_length(png)+coalesce(octet_length(alt),0)),0)
            FROM chapter_images WHERE book_id=?1 AND ordinal=?2
         ) FROM chapters WHERE book_id=?1 AND ordinal=?2 AND available=1",
        )
        .map_err(db_error)?
        .query_row(params![provider, index], |r| Ok((r.get(0)?, r.get(1)?)))
        .map_err(db_error)?;
    let text = usize::try_from(text).map_err(|_| DAMAGED)?;
    let pages = usize::try_from(pages).map_err(|_| DAMAGED)?;
    let size = text.saturating_add(pages);
    if text > MAX_DOWNLOAD_BYTES || size > BUDGET || (text_only && pages > 0) {
        return Ok(Candidate::Protected);
    }
    if size > *remaining {
        return Ok(Candidate::PageFull);
    }
    *remaining -= size;
    let limit = i64::try_from(MAX_DOWNLOAD_BYTES).map_err(|_| LIMIT)?;
    let body: String = conn
        .prepare_cached(
            "SELECT body FROM chapters WHERE book_id=? AND ordinal=? AND available=1
         AND octet_length(body)<=?",
        )
        .map_err(db_error)?
        .query_row(params![provider, index, limit], |r| r.get(0))
        .map_err(db_error)?;
    if !(body.is_empty() && pages > 0) && validate_text(&body).is_err() {
        return Ok(Candidate::Protected);
    }
    let digest = Sha256::digest(body.as_bytes());
    if conflicts(conn, id, local_index, &body, &digest)? {
        return Ok(Candidate::Protected);
    }

    let manifest = chapter_images::manifest_in(conn, provider, index, &body)?;
    if manifest.is_some() != (pages > 0) {
        return Err(DAMAGED.into());
    }
    let mut copy = CopyChapter {
        index: local_index,
        body,
        text_hash: hex_digest(&digest),
        images: Vec::new(),
        image_revision: None,
    };
    if let Some(set) = manifest {
        for location in set.images {
            let png =
                chapter_images::page_in(conn, provider, index, location.sequence, &set.revision)?;
            copy.images.push(ChapterImage {
                sequence: location.sequence,
                text_offset: location.text_offset,
                alt: location.alt,
                width: location.width,
                height: location.height,
                png: png.into(),
            });
        }
        copy.image_revision = Some(set.revision);
    }
    Ok(Candidate::Copy(copy))
}
