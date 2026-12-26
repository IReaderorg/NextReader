//! Explicit, local EPUB selection. Preview and export independently capture
//! the same read-only snapshot shape without retaining a session or book copy.
use super::{epub, stage_epub_images};
use crate::{
    data::{
        annotations::catalog_read_revision, backup::MAX_ARCHIVE_PIXELS, chapter_images,
        cover::MAX_COVER, restore, sqlite, translations, wasm_sources::parts::MAX_IMAGES,
    },
    domain::{
        Chapter, EpubExportReview, EpubSelection, Manuscript,
        collection_page::MAX_BOOK_METADATA_BYTES, translations::MAX_TEXT_BYTES,
    },
};
use rusqlite::{Connection, OptionalExtension, params};
use sha2::{Digest, Sha256};

const STORAGE: &str = "transfer.storage";
const SELECTION: &str = "export.selection";
const MISSING: &str = "export.missing";
const TRANSLATION: &str = "export.translation";
const IMAGES_REQUIRED: &str = "export.imagesRequired";
const STALE: &str = "export.stale";

fn storage<T>(_: T) -> &'static str {
    STORAGE
}

pub fn preview_selected_epub(
    db: &str,
    id: u32,
    selection: &EpubSelection,
) -> Result<EpubExportReview, String> {
    capture(db, id, selection, None).map(|(_, review)| review)
}

pub fn selected_epub(
    db: &str,
    id: u32,
    selection: &EpubSelection,
    revision: &str,
) -> Result<(epub::Publication, EpubExportReview), String> {
    if !crate::domain::valid_position_revision(revision) {
        return Err(STALE.into());
    }
    let (book, review) = capture(db, id, selection, Some(revision)).map_err(|error| {
        if matches!(error.as_str(), MISSING | TRANSLATION | IMAGES_REQUIRED) {
            STALE.into()
        } else {
            error
        }
    })?;
    Ok((book.ok_or(STORAGE)?, review))
}

struct Plan {
    illustrated: Vec<(u32, usize)>,
    images: u32,
}

fn quantity(row: &rusqlite::Row<'_>, column: usize) -> rusqlite::Result<u64> {
    let value: i64 = row.get(column)?;
    u64::try_from(value).map_err(|_| rusqlite::Error::IntegralValueOutOfRange(column, value))
}

// Charge original source text and output independently. The matching
// translation lookup also has to inspect each original source body.
fn budget(
    conn: &Connection,
    id: u32,
    selection: &EpubSelection,
    indices: &str,
    hash: &mut Sha256,
) -> Result<Plan, String> {
    let (count, metadata, cover) = conn
        .query_row(
            "SELECT chapter_count,octet_length(title)+octet_length(author),
                    coalesce(octet_length(cover),0) FROM books WHERE id=?",
            [id],
            |r| Ok((r.get::<_, u32>(0)?, quantity(r, 1)?, quantity(r, 2)?)),
        )
        .optional()
        .map_err(storage)?
        .ok_or(MISSING)?;
    if selection
        .indices
        .last()
        .is_some_and(|&index| index >= count)
    {
        return Err(SELECTION.into());
    }
    if metadata > MAX_BOOK_METADATA_BYTES as u64 || cover > MAX_COVER as u64 {
        return Err(epub::EXPORT_LIMIT.into());
    }
    let mut remaining = epub::MAX_EXPANDED as u64 - metadata - cover;
    let mut originals = epub::MAX_EXPANDED as u64;
    let mut plan = Plan {
        illustrated: Vec::new(),
        images: 0,
    };
    let slots = epub::picture_slots(selection.indices.len());
    let mut query = conn
        .prepare(
            "SELECT c.ordinal,c.available,octet_length(c.title),octet_length(c.body),
                s.image_count,CASE WHEN ?3 AND octet_length(s.revision)=32 THEN s.revision END,
                CASE WHEN ?4 THEN (SELECT octet_length(text) FROM saved_translations t
                    WHERE t.book_id=c.book_id AND t.ordinal=c.ordinal) END
         FROM chapters c LEFT JOIN chapter_image_sets s
              ON s.book_id=c.book_id AND s.ordinal=c.ordinal
         WHERE c.book_id=?1 AND c.ordinal IN (SELECT value FROM json_each(?2))
         ORDER BY c.ordinal",
        )
        .map_err(storage)?;
    let mut rows = query
        .query(params![
            id,
            indices,
            selection.include_images,
            selection.translated
        ])
        .map_err(storage)?;
    for (spine, &index) in selection.indices.iter().enumerate() {
        let row = rows.next().map_err(storage)?.ok_or(MISSING)?;
        if row.get::<_, u32>(0).map_err(storage)? != index
            || row.get::<_, u32>(1).map_err(storage)? != 1
        {
            return Err(MISSING.into());
        }
        let title = quantity(row, 2).map_err(storage)?;
        let source = quantity(row, 3).map_err(storage)?;
        if title > epub::MAX_HEADING as u64 || source > epub::MAX_CHAPTER as u64 {
            return Err(epub::EXPORT_LIMIT.into());
        }
        originals = originals.checked_sub(source).ok_or(epub::EXPORT_LIMIT)?;
        let images: Option<u32> = row.get(4).map_err(storage)?;
        if source == 0 {
            if images.is_none() {
                return Err(MISSING.into());
            }
            if !selection.include_images {
                return Err(IMAGES_REQUIRED.into());
            }
        }
        if selection.include_images {
            hash.update(images.unwrap_or_default().to_be_bytes());
            if let Some(n) = images {
                if !(1..=MAX_IMAGES as u32).contains(&n) {
                    return Err(STORAGE.into());
                }
                plan.images += n;
                if plan.images as usize > slots {
                    return Err(epub::EXPORT_LIMIT.into());
                }
                // The stored revision commits to placement, alt text, dimensions
                // and each PNG digest. Revalidate it against the actual manifest.
                hash.update(
                    row.get_ref(5)
                        .map_err(storage)?
                        .as_blob()
                        .map_err(storage)?,
                );
                plan.illustrated.push((index, spine));
            }
        }
        let text = if selection.translated {
            let bytes = row
                .get::<_, Option<i64>>(6)
                .map_err(storage)?
                .ok_or(TRANSLATION)?;
            let bytes = u64::try_from(bytes).map_err(storage)?;
            if !(1..=MAX_TEXT_BYTES as u64).contains(&bytes) {
                return Err(TRANSLATION.into());
            }
            bytes
        } else {
            source
        };
        remaining = remaining
            .checked_sub(title + text)
            .ok_or(epub::EXPORT_LIMIT)?;
    }
    if selection.include_images {
        let (actual, bytes, pixels) = conn
            .query_row(
                "SELECT count(*),coalesce(sum(size),0),coalesce(sum(pixels),0) FROM (
                SELECT octet_length(png)+coalesce(octet_length(alt),0) AS size,
                       width*height AS pixels
                FROM chapter_images WHERE book_id=?1
                AND ordinal IN (SELECT value FROM json_each(?2)) LIMIT ?3
             )",
                params![id, indices, plan.images + 1],
                |r| Ok((r.get::<_, u32>(0)?, quantity(r, 1)?, quantity(r, 2)?)),
            )
            .map_err(storage)?;
        if actual != plan.images {
            return Err(STORAGE.into());
        }
        if bytes > remaining || pixels > MAX_ARCHIVE_PIXELS {
            return Err(epub::EXPORT_LIMIT.into());
        }
    }
    Ok(plan)
}

fn field(hash: &mut Sha256, bytes: &[u8]) {
    hash.update((bytes.len() as u64).to_be_bytes());
    hash.update(bytes);
}

fn capture(
    db: &str,
    id: u32,
    selection: &EpubSelection,
    expected: Option<&str>,
) -> Result<(Option<epub::Publication>, EpubExportReview), String> {
    let indices = &selection.indices;
    if id == 0
        || !(1..=epub::MAX_CHAPTERS).contains(&indices.len())
        || indices.windows(2).any(|p| p[0] >= p[1])
        || selection.translated && selection.include_images
    {
        return Err(SELECTION.into());
    }
    let indices = serde_json::to_string(indices).map_err(storage)?;
    let mut reader = restore::preview_library(db).map_err(storage)?;
    reader
        .execute_batch("PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;")
        .map_err(storage)?;
    let tx = reader.transaction().map_err(storage)?;
    if sqlite::schema_version(&tx, false).map_err(storage)? != sqlite::SCHEMA_VERSION {
        return Err(STORAGE.into());
    }
    let mut hash = Sha256::new()
        .chain_update(b"nextreader/selected-epub/v1\0")
        .chain_update(id.to_be_bytes())
        .chain_update([selection.translated as u8, selection.include_images as u8]);
    field(&mut hash, indices.as_bytes());
    let plan = budget(&tx, id, selection, &indices, &mut hash).map_err(|error| {
        if expected.is_some() && error == SELECTION {
            STALE.into()
        } else {
            error
        }
    })?;
    // Includes the book digest, link revision and full ordered heading identity.
    let read_revision = catalog_read_revision(&tx, id).map_err(storage)?;
    field(&mut hash, read_revision.as_bytes());

    let exporting = expected.is_some();
    let mut book = tx
        .query_row(
            "SELECT title,author,cover FROM books WHERE id=?",
            [id],
            |r| {
                let title: String = r.get(0)?;
                let author: String = r.get(1)?;
                field(&mut hash, title.as_bytes());
                field(&mut hash, author.as_bytes());
                let cover = match r.get_ref(2)? {
                    rusqlite::types::ValueRef::Null => {
                        hash.update([0]);
                        None
                    }
                    value => {
                        let bytes = value.as_blob()?;
                        hash.update([1]);
                        field(&mut hash, bytes);
                        exporting.then(|| bytes.to_vec())
                    }
                };
                Ok(Manuscript {
                    title,
                    author,
                    cover,
                    chapters: Vec::new(),
                })
            },
        )
        .map_err(storage)?;
    if book.title.trim().is_empty() {
        return Err(STORAGE.into());
    }
    let language = capture_chapters(
        &tx,
        id,
        selection,
        &indices,
        &plan,
        &mut hash,
        exporting.then_some(&mut book.chapters),
    )?;
    let revision = restore::Guard::new(db, &hash.finalize().into())
        .map_err(storage)?
        .finish();
    let review = EpubExportReview {
        revision,
        read_revision,
        chapters: selection.indices.len() as u32,
        images: plan.images,
        language,
    };
    let Some(expected) = expected else {
        return Ok((None, review));
    };
    if expected != review.revision {
        return Err(STALE.into());
    }
    let pictures =
        stage_epub_images(&tx, db, id, &book, plan.illustrated.into_iter()).map_err(|error| {
            if error == epub::EXPORT_LIMIT {
                error
            } else {
                STORAGE.into()
            }
        })?;
    Ok((Some(epub::Publication { book, pictures }), review))
}

fn capture_chapters(
    conn: &Connection,
    id: u32,
    selection: &EpubSelection,
    indices: &str,
    plan: &Plan,
    hash: &mut Sha256,
    mut chapters: Option<&mut Vec<Chapter>>,
) -> Result<Option<String>, String> {
    let mut query = conn
        .prepare(
            "SELECT ordinal,title,body FROM chapters
         WHERE book_id=?1 AND ordinal IN (SELECT value FROM json_each(?2))
         ORDER BY ordinal",
        )
        .map_err(storage)?;
    let mut rows = query.query(params![id, indices]).map_err(storage)?;
    let mut illustrated = plan.illustrated.iter().copied().peekable();
    let mut language: Option<String> = None;
    for (spine, &index) in selection.indices.iter().enumerate() {
        let row = rows.next().map_err(storage)?.ok_or(MISSING)?;
        if row.get::<_, u32>(0).map_err(storage)? != index {
            return Err(MISSING.into());
        }
        let title = row.get_ref(1).map_err(storage)?.as_str().map_err(storage)?;
        let original = row.get_ref(2).map_err(storage)?.as_str().map_err(storage)?;
        field(hash, title.as_bytes());
        field(hash, original.as_bytes());
        if illustrated.next_if_eq(&(index, spine)).is_some() {
            // Export revalidates the manifest while staging. A preview never
            // reads the PNG payloads or creates a temporary staging file.
            if chapters.is_none() {
                chapter_images::manifest_in(conn, id, index, original)
                    .map_err(storage)?
                    .ok_or(STORAGE)?;
            }
        } else if original.trim().is_empty() {
            let issue = if selection.include_images {
                MISSING
            } else {
                IMAGES_REQUIRED
            };
            return Err(issue.into());
        }

        let translated = if selection.translated {
            let saved = translations::get_in(conn, id, index, true)
                .map_err(|_| TRANSLATION)?
                .filter(|t| t.known_hash() && !t.target_lang.trim().is_empty())
                .ok_or(TRANSLATION)?;
            if let Some(target) = &language {
                if target != &saved.target_lang {
                    return Err(TRANSLATION.into());
                }
            } else {
                language = Some(saved.target_lang.clone());
            }
            for value in [
                &saved.title,
                &saved.source_lang,
                &saved.target_lang,
                &saved.source_hash,
                &saved.text,
            ] {
                field(hash, value.as_bytes());
            }
            hash.update(saved.updated_at_ms.to_be_bytes());
            Some(saved.text)
        } else {
            None
        };
        if let Some(out) = &mut chapters {
            out.push(Chapter {
                title: title.to_owned(),
                text: translated.unwrap_or_else(|| original.to_owned()),
            });
        }
    }
    Ok(language)
}
