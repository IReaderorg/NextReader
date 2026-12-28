//! Durable chapter images belong to local chapters, even after a source
//! migration removes or replaces their links. No remote URL is stored here.
use super::{
    collection_page::{STORAGE, read, storage},
    sqlite::db_error,
    wasm_sources::parts::{ChapterImage, MAX_ALT, MAX_IMAGES, MAX_PARTS, MAX_PIXELS, MAX_STORED},
};
use crate::domain::{collection_page::INVALID, hex_digest, linked::validate_text};
use omnira_source_host::http::DEFAULT_MAX_COVER_BYTES;
use rusqlite::{Connection, OptionalExtension, params};
use sha2::{Digest, Sha256};

mod layout;
mod trim;
pub(super) use layout::{SCHEMA as LAYOUT_SCHEMA, initial_rtl_layout};
pub(crate) use layout::{book_layout, save_book_layout};
pub(super) use trim::borders;

pub(super) fn upgrade(conn: &Connection) -> Result<(), String> {
    for (name, sql) in [
        (
            "chapter_image_sets",
            include_str!("chapter_images/chapters.sql"),
        ),
        ("chapter_images", include_str!("chapter_images/images.sql")),
        (
            "chapter_images_evict",
            include_str!("chapter_images/evict.sql"),
        ),
    ] {
        // Recovery copies can retain some or all objects. Only accept the
        // exact expected definitions. Never drop or replace an unknown shape.
        let existing: Option<String> = conn
            .query_row(
                "SELECT replace(sql,char(13),'') FROM sqlite_schema WHERE name=?",
                [name],
                |r| r.get(0),
            )
            .optional()
            .map_err(db_error)?;
        match existing {
            Some(found) if found != sql.trim().trim_end_matches(';').replace('\r', "") => {
                return Err("profile.damaged".into());
            }
            Some(_) => (),
            None => conn.execute_batch(sql).map_err(db_error)?,
        }
    }
    Ok(())
}

pub(crate) struct Manifest {
    pub revision: String,
    pub images: Vec<Location>,
}

pub(crate) struct Location {
    pub sequence: u32,
    pub text_offset: u32,
    pub alt: Option<String>,
    pub width: u32,
    pub height: u32,
    pub bytes: u32,
}

struct Record {
    location: Location,
    digest: [u8; 32],
}

// The rename changed the v1 prefix without changing the SQLite schema.
// New writes use Omnira. Preserve the stored revision for existing page requests.
const REVISION_PREFIX: &[u8] = b"omnira/chapter-images/v1\0";
const LEGACY_REVISION_PREFIX: &[u8] = b"nextreader/chapter-images/v1\0";

// Keep manifest reads independent of PNG size. Recompute the same content
// identity over the original UTF-8 bytes and bounded per-occurrence metadata.
fn revision(
    prefix: &[u8],
    id: u32,
    index: u32,
    text: &str,
    records: &[Record],
) -> Result<[u8; 32], String> {
    if records.is_empty()
        || records.len() > MAX_IMAGES
        || !text.is_empty() && validate_text(text).is_err()
    {
        return Err(STORAGE.into());
    }
    let mut hash = Sha256::new()
        .chain_update(prefix)
        .chain_update(id.to_be_bytes())
        .chain_update(index.to_be_bytes())
        .chain_update((text.len() as u32).to_be_bytes())
        .chain_update(text.as_bytes());
    let mut previous = None;
    let mut bytes = text.len();
    let mut pixels = 0u64;
    for record in records {
        let p = &record.location;
        if p.sequence as usize >= MAX_PARTS
            || !text.is_char_boundary(p.text_offset as usize)
            || previous
                .is_some_and(|(sequence, offset)| p.sequence <= sequence || p.text_offset < offset)
            || p.alt
                .as_ref()
                .is_some_and(|s| s.len() > MAX_ALT || s.trim().is_empty() || s.contains("://"))
            || !(1..=4096).contains(&p.width)
            || !(1..=4096).contains(&p.height)
            || p.width * p.height > 4 * 1024 * 1024
            || !(1..=DEFAULT_MAX_COVER_BYTES).contains(&(p.bytes as usize))
        {
            return Err(STORAGE.into());
        }
        let alt = p.alt.as_deref().unwrap_or_default();
        bytes += p.bytes as usize + alt.len();
        pixels += u64::from(p.width) * u64::from(p.height);
        if bytes > MAX_STORED || pixels > MAX_PIXELS {
            return Err(STORAGE.into());
        }
        previous = Some((p.sequence, p.text_offset));
        for field in [
            p.sequence,
            p.text_offset,
            p.width,
            p.height,
            p.bytes,
            alt.len() as u32,
        ] {
            hash.update(field.to_be_bytes());
        }
        hash.update(alt.as_bytes());
        hash.update(record.digest);
    }
    Ok(hash.finalize().into())
}

/// Save only fully decoded and sanitized images in the caller's chapter
/// transaction. Archive import must validate all images before calling this.
pub(crate) fn save(
    conn: &Connection,
    id: u32,
    index: u32,
    original: &str,
    images: &[ChapterImage],
) -> Result<(), String> {
    if conn.is_autocommit() || images.is_empty() || images.len() > MAX_IMAGES {
        return Err(STORAGE.into());
    }
    let mut records = Vec::with_capacity(images.len());
    let mut budget = MAX_STORED.checked_sub(original.len()).ok_or(STORAGE)?;
    for image in images {
        if image.png.len() > DEFAULT_MAX_COVER_BYTES
            || image.alt.as_ref().is_some_and(|s| s.len() > MAX_ALT)
        {
            return Err(STORAGE.into());
        }
        budget = budget
            .checked_sub(image.png.len() + image.alt.as_ref().map_or(0, String::len))
            .ok_or(STORAGE)?;
        records.push(Record {
            location: Location {
                sequence: image.sequence,
                text_offset: image.text_offset,
                alt: image.alt.clone(),
                width: image.width,
                height: image.height,
                bytes: image.png.len() as u32,
            },
            digest: Sha256::digest(&*image.png).into(),
        });
    }
    let revision = revision(REVISION_PREFIX, id, index, original, &records)?;
    let inserted = conn
        .prepare_cached(
            "INSERT INTO chapter_image_sets(book_id,ordinal,revision,image_count)
         SELECT ?1,?2,?3,?4 WHERE EXISTS(
            SELECT 1 FROM chapters WHERE book_id=?1 AND ordinal=?2 AND available=1 AND body=?5)",
        )
        .map_err(storage)?
        .execute(params![
            id,
            index,
            &revision[..],
            images.len() as u32,
            original
        ])
        .map_err(storage)?;
    if inserted != 1 {
        return Err(STORAGE.into());
    }
    let mut insert=conn.prepare_cached(
        "INSERT INTO chapter_images(book_id,ordinal,sequence,text_offset,alt,width,height,digest,png)
         VALUES(?,?,?,?,?,?,?,?,?)"
    ).map_err(storage)?;
    for (record, image) in records.iter().zip(images) {
        let p = &record.location;
        if insert
            .execute(params![
                id,
                index,
                p.sequence,
                p.text_offset,
                p.alt,
                p.width,
                p.height,
                &record.digest[..],
                &*image.png
            ])
            .map_err(storage)?
            != 1
        {
            return Err(STORAGE.into());
        }
    }
    Ok(())
}

/// Read in the same snapshot as the caller's original chapter, before
/// translation or reading rules can alter UTF-8 byte positions.
pub(crate) fn manifest_in(
    conn: &Connection,
    id: u32,
    index: u32,
    original: &str,
) -> Result<Option<Manifest>, String> {
    let set = conn
        .prepare_cached(
            "SELECT CASE WHEN length(revision)=32 THEN revision END,image_count
         FROM chapter_image_sets WHERE book_id=? AND ordinal=?",
        )
        .map_err(storage)?
        .query_row(params![id, index], |r| {
            Ok((r.get::<_, Vec<u8>>(0)?, r.get::<_, u32>(1)?))
        })
        .optional()
        .map_err(storage)?;
    let Some((expected, count)) = set else {
        return Ok(None);
    };
    if !(1..=MAX_IMAGES as u32).contains(&count) {
        return Err(STORAGE.into());
    }
    let mut query = conn
        .prepare_cached(
            "SELECT sequence,text_offset,CASE WHEN octet_length(alt)>?3 THEN '' ELSE alt END,
            width,height,octet_length(png),CASE WHEN length(digest)=32 THEN digest END
         FROM chapter_images WHERE book_id=?1 AND ordinal=?2 ORDER BY sequence LIMIT ?4",
        )
        .map_err(storage)?;
    let mut records = Vec::with_capacity(count as usize);
    let mut rows = query
        .query(params![id, index, MAX_ALT as u32, count + 1])
        .map_err(storage)?;
    while let Some(row) = rows.next().map_err(storage)? {
        let digest = row
            .get_ref(6)
            .map_err(storage)?
            .as_blob()
            .map_err(|_| STORAGE)?
            .try_into()
            .map_err(|_| STORAGE)?;
        records.push(Record {
            location: Location {
                sequence: row.get(0).map_err(storage)?,
                text_offset: row.get(1).map_err(storage)?,
                alt: row.get(2).map_err(storage)?,
                width: row.get(3).map_err(storage)?,
                height: row.get(4).map_err(storage)?,
                bytes: row.get(5).map_err(storage)?,
            },
            digest,
        });
    }
    let matches =
        |prefix| revision(prefix, id, index, original, &records).map(|r| r == expected[..]);
    if records.len() != count as usize
        || !(matches(REVISION_PREFIX)? || matches(LEGACY_REVISION_PREFIX)?)
    {
        return Err(STORAGE.into());
    }
    Ok(Some(Manifest {
        revision: hex_digest(&expected),
        images: records.into_iter().map(|record| record.location).collect(),
    }))
}

/// Materialize a single bounded page. A late request after replacement or
/// eviction can never select pages from a different revision.
pub(crate) fn page(
    db: &str,
    id: u32,
    index: u32,
    sequence: u32,
    revision: &str,
) -> Result<Vec<u8>, String> {
    if id == 0
        || sequence as usize >= MAX_PARTS
        || revision.len() != 64
        || !revision.bytes().all(|b| b.is_ascii_hexdigit())
    {
        return Err(INVALID.into());
    }
    read(db, |conn| page_in(conn, id, index, sequence, revision))
}

/// Render only after the checked page read has released SQLite. All other
/// consumers (including OCR and exports) keep the original PNG and digest.
pub(crate) fn trimmed_page(
    db: &str,
    id: u32,
    index: u32,
    sequence: u32,
    revision: &str,
) -> Result<Vec<u8>, String> {
    page(db, id, index, sequence, revision).map(trim::borders)
}

pub(super) fn page_in(
    conn: &Connection,
    id: u32,
    index: u32,
    sequence: u32,
    revision: &str,
) -> Result<Vec<u8>, String> {
    let row = conn
        .prepare_cached(
            "SELECT CASE WHEN length(i.digest)=32 THEN i.digest END,
            CASE WHEN octet_length(i.png) BETWEEN 1 AND ?5 THEN i.png END
         FROM chapter_image_sets s JOIN chapter_images i USING(book_id,ordinal)
         JOIN chapters c USING(book_id,ordinal)
         WHERE s.book_id=?1 AND s.ordinal=?2 AND i.sequence=?3 AND c.available=1
            AND length(s.revision)=32 AND lower(hex(s.revision))=?4",
        )
        .map_err(storage)?
        .query_row(
            params![
                id,
                index,
                sequence,
                revision,
                DEFAULT_MAX_COVER_BYTES as u32
            ],
            |r| Ok((r.get::<_, Vec<u8>>(0)?, r.get::<_, Vec<u8>>(1)?)),
        )
        .optional()
        .map_err(storage)?;
    let Some((digest, png)) = row else {
        // A replaced set can also have different sequence numbers. Check
        // the same snapshot only on a miss, without reading another PNG.
        let changed: bool = conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM chapter_image_sets
                 WHERE book_id=?1 AND ordinal=?2 AND length(revision)=32
                   AND lower(hex(revision))<>?3)",
                params![id, index, revision],
                |row| row.get(0),
            )
            .map_err(storage)?;
        return Err(if changed {
            "collection.stale"
        } else {
            "collection.unavailable"
        }
        .into());
    };
    if Sha256::digest(&png)[..] != digest[..] {
        return Err(STORAGE.into());
    }
    Ok(png)
}
