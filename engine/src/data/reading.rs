//! Snapshot the original and scoped rules together, then release SQLite
//! before running any user-authored matching work.
use super::chapter_images::{Manifest, manifest_in};
use super::collection_page::{self, STORAGE};
use super::reading_rules::rules_in;
use super::sqlite::{SqliteLibrary, chapter_in, db_error};
use super::translations;
use crate::domain::{
    Chapter, ReaderPosition, hex_digest,
    reading_rules::{
        ChapterImageLocation, ChapterImages, ChapterPreload, ChapterPreloadEntry, OpenedChapter,
        PreparedChapter, RuleKind, TextRule, apply, apply_with_offsets,
    },
    valid_position_revision,
};
use rusqlite::{Connection, OptionalExtension, params};
use sha2::{Digest, Sha256};

mod highlights;
pub(crate) mod position;
#[cfg(test)]
mod preload_tests;

const PRELOAD_BYTES: usize = 512 * 1024;

struct Snapshot {
    raw: Chapter,
    rules: Vec<TextRule>,
    manifest: Option<Manifest>,
    // None skips display cleanup entirely. Empty ranges still allow cleanup.
    highlight_ranges: Option<Vec<(u32, u32)>>,
}

fn snapshot(
    conn: &Connection,
    id: u32,
    index: u32,
    raw: Chapter,
    check_images: bool,
) -> Result<Snapshot, String> {
    let manifest = if check_images {
        manifest_in(conn, id, index, &raw.text)?
    } else {
        None
    };
    if raw.text.is_empty() && manifest.is_none() {
        return Err(STORAGE.into());
    }
    // A damaged or oversized rule must not make an offline book unreadable.
    let rules = rules_in(conn, Some(id)).unwrap_or_default();
    let highlight_ranges = rules
        .iter()
        .any(|rule| rule.enabled && rule.kind != RuleKind::Glossary)
        .then(|| super::annotations::highlight_ranges(conn, id, index).unwrap_or_default());
    Ok(Snapshot {
        raw,
        rules,
        manifest,
        highlight_ranges,
    })
}

pub(crate) fn chapter(db: &str, id: u32, index: u32) -> Result<PreparedChapter, String> {
    Ok(open(db, id, index, false)?.reading)
}

pub(crate) fn open(
    db: &str,
    id: u32,
    index: u32,
    include_translation: bool,
) -> Result<OpenedChapter, String> {
    let (snapshot, entry) = enter(db, id, index, include_translation, None)?.ok_or(STORAGE)?;
    Ok(OpenedChapter {
        reading: prepare_chapter(snapshot, id, entry.position)?,
        translation: entry.translation,
        translation_unavailable: entry.translation_unavailable,
    })
}

/// Read-only and bounded. No history, saved translation lookup or migration.
/// The caller owns a single prepared chapter, never an engine-side cache.
pub(crate) fn preload(db: &str, id: u32, index: u32) -> Result<Option<ChapterPreload>, String> {
    let Some((snapshot, identity)) =
        collection_page::read(db, |conn| candidate(conn, db, id, index))?
    else {
        return Ok(None);
    };
    let reading = prepare_chapter(snapshot, id, None)?;
    if reading.title.len()
        + reading.original.len()
        + reading.display.as_ref().map_or(0, String::len)
        > PRELOAD_BYTES
    {
        return Ok(None);
    }
    Ok(Some(ChapterPreload { reading, identity }))
}

pub(crate) fn resume_preload(
    db: &str,
    id: u32,
    index: u32,
    identity: &str,
) -> Result<Option<ChapterPreloadEntry>, String> {
    if !valid_position_revision(identity) {
        return Ok(None);
    }
    Ok(enter(db, id, index, true, Some(identity))?.map(|(_, entry)| entry))
}

fn enter(
    db: &str,
    id: u32,
    index: u32,
    include_translation: bool,
    identity: Option<&str>,
) -> Result<Option<(Snapshot, ChapterPreloadEntry)>, String> {
    let (snapshot, position, saved) = {
        let mut library = if identity.is_some() {
            SqliteLibrary::open_existing(db)?
        } else {
            SqliteLibrary::open(db)?
        };
        // Legacy imports may need to write. Complete them before the read
        // transaction and never let their failure hide the original chapter.
        let migrated =
            include_translation.then(|| translations::migrate_in(library.connection(), db));
        let tx = library.connection().transaction().map_err(db_error)?;
        let snapshot = match identity {
            Some(expected) => match candidate(&tx, db, id, index)? {
                Some((snapshot, key)) if expected == key => snapshot,
                _ => return Ok(None),
            },
            None => snapshot(&tx, id, index, chapter_in(&tx, id, index)?, true)?,
        };
        // Keep the text readable even if we cannot authorize a later write.
        let position = position::current(&tx, id).ok();
        let saved = match migrated {
            None => Ok(None),
            Some(result) => result.and_then(|()| translations::get_in(&tx, id, index, false)),
        };
        tx.commit().map_err(db_error)?;
        (snapshot, position, saved)
    };
    // Hash the original after releasing the snapshot. No second read can
    // substitute another edition between the user text and its translation.
    let translation_unavailable = saved.is_err();
    let translation = saved
        .ok()
        .flatten()
        .filter(|entry| entry.matches(&snapshot.raw.text))
        .map(|entry| entry.text);
    Ok(Some((
        snapshot,
        ChapterPreloadEntry {
            position,
            translation,
            translation_unavailable,
        },
    )))
}

fn field(digest: &mut Sha256, value: &[u8]) {
    digest.update((value.len() as u64).to_be_bytes());
    digest.update(value);
}

/// Bind exactly the inputs that make cached content transferable. Exclude
/// mutable position and saved translations, which are always read on entry.
fn candidate(
    conn: &Connection,
    db: &str,
    id: u32,
    index: u32,
) -> Result<Option<(Snapshot, String)>, String> {
    // Read the bounded title and body with the identity fields. The image
    // join proves when no manifest exists; validate every present set below.
    let seed = conn
        .prepare_cached(
            "SELECT b.digest,b.link_revision,b.title,b.author,coalesce(l.source_id,''),
                coalesce(l.book_url,''),coalesce(k.chapter_url,''),
                c.title,c.body,i.book_id IS NOT NULL
         FROM books b JOIN chapters c ON c.book_id=b.id AND c.ordinal=?2
         LEFT JOIN linked_books l ON l.book_id=b.id
         LEFT JOIN linked_chapters k ON k.book_id=b.id AND k.ordinal=c.ordinal
         LEFT JOIN chapter_image_sets i ON i.book_id=b.id AND i.ordinal=c.ordinal
         WHERE b.id=?1 AND c.available=1 AND octet_length(b.digest)=32
           AND octet_length(c.title)+octet_length(c.body)<=?3
           AND coalesce(i.image_count,0) BETWEEN 0 AND 128
           AND octet_length(b.title)+octet_length(b.author)<=8192
           AND octet_length(coalesce(l.source_id,''))<=512
           AND octet_length(coalesce(l.book_url,''))<=8192
           AND octet_length(coalesce(k.chapter_url,''))<=8192",
        )
        .map_err(db_error)?
        .query_row(
            params![id, index, PRELOAD_BYTES as u32],
            |row| {
                let mut digest = Sha256::new()
                    .chain_update(b"nextreader/preload/v1\0")
                    .chain_update(id.to_be_bytes())
                    .chain_update(index.to_be_bytes())
                    .chain_update(row.get_ref(0)?.as_blob()?)
                    .chain_update(row.get::<_, u32>(1)?.to_be_bytes());
                field(&mut digest, db.as_bytes());
                for column in 2..=6 {
                    field(&mut digest, row.get_ref(column)?.as_str()?.as_bytes());
                }
                // Preserve fallback to a normal open for unreadable chapter cells.
                let raw = row
                    .get(7)
                    .and_then(|title| row.get(8).map(|text| Chapter { title, text }));
                Ok((digest, raw, row.get::<_, bool>(9)?))
            },
        )
        .optional()
        .map_err(db_error)?;
    let Some((mut digest, Ok(raw), check_images)) = seed else {
        return Ok(None);
    };
    let Ok(snapshot) = snapshot(conn, id, index, raw, check_images) else {
        // A bad manifest or unreadable text must take the normal open path.
        return Ok(None);
    };
    field(&mut digest, snapshot.raw.title.as_bytes());
    field(&mut digest, snapshot.raw.text.as_bytes());
    let images = snapshot
        .manifest
        .as_ref()
        .map_or("", |m| m.revision.as_str());
    field(&mut digest, images.as_bytes());
    if let Some(ranges) = &snapshot.highlight_ranges {
        field(&mut digest, b"highlight-ranges/v1");
        digest.update((ranges.len() as u32).to_be_bytes());
        for &(start, end) in ranges {
            digest.update(start.to_be_bytes());
            digest.update(end.to_be_bytes());
        }
    }
    // Include ordering and content even if the user's rule revision was
    // restored from an older backup. Reuse one buffer for the scoped rules.
    let mut buffer = Vec::new();
    for rule in &snapshot.rules {
        buffer.clear();
        serde_json::to_writer(&mut buffer, rule).map_err(|_| STORAGE)?;
        field(&mut digest, &buffer);
    }
    Ok(Some((snapshot, hex_digest(&digest.finalize()))))
}

fn prepare_chapter(
    snapshot: Snapshot,
    id: u32,
    position: Option<ReaderPosition>,
) -> Result<PreparedChapter, String> {
    let Snapshot {
        raw,
        rules,
        manifest,
        highlight_ranges,
    } = snapshot;
    // Glossary terms participate in preload identity but never change the
    // display. Only a display edit needs a second set of image boundaries.
    let mut offsets = Vec::new();
    let (display, highlight_offsets) = if let Some(ranges) = highlight_ranges {
        if let Some(set) = &manifest {
            offsets.extend(
                set
                    .images
                    .iter()
                    .map(|location| Some(location.text_offset as usize)),
            );
        }
        highlights::prepare(&raw.text, &ranges, &mut offsets, |points| {
            apply_with_offsets(&rules, id, &raw.text, false, points)
                .ok()
                .filter(|text| text != &raw.text)
        })
    } else {
        (None, None)
    };
    let images = manifest
        .map(|m| prepared_images(m, &raw.text, display.as_deref(), offsets))
        .transpose()?;
    Ok(PreparedChapter {
        title: raw.title,
        original: raw.text,
        display,
        position,
        images,
        highlight_offsets,
    })
}

// Manifest positions are ordered and bounded. Advance once over each text,
// including when multiple pages occupy the same UTF-16 boundary.
fn utf16(text: &str) -> impl FnMut(usize) -> Result<u32, String> + '_ {
    let (mut byte, mut units) = (0, 0u32);
    move |at| {
        let span = text.get(byte..at).ok_or(STORAGE)?;
        units += span.encode_utf16().count() as u32;
        byte = at;
        Ok(units)
    }
}

fn prepared_images(
    manifest: Manifest,
    text: &str,
    display: Option<&str>,
    offsets: Vec<Option<usize>>,
) -> Result<ChapterImages, String> {
    let mut original = utf16(text);
    let mut prepared = display.map(utf16);
    let mut items = Vec::with_capacity(manifest.images.len());
    let mut offsets = offsets.into_iter();
    for location in manifest.images {
        let offset = original(location.text_offset as usize)?;
        let prepared_offset = match &mut prepared {
            Some(advance) => offsets.next().ok_or(STORAGE)?.map(advance).transpose()?,
            None => Some(offset),
        };
        items.push(ChapterImageLocation {
            sequence: location.sequence,
            offset,
            prepared_offset,
            alt: location.alt,
            width: location.width,
            height: location.height,
            bytes: location.bytes,
        });
    }
    Ok(ChapterImages {
        revision: manifest.revision,
        items,
    })
}

pub(crate) fn prepare(
    db: &str,
    book_id: u32,
    text: String,
    glossary: bool,
) -> Result<String, String> {
    let rules = rules_in(SqliteLibrary::open(db)?.connection(), Some(book_id))?;
    apply(&rules, book_id, &text, glossary)
}
