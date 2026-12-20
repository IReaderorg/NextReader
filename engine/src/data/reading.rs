//! Snapshot the original and scoped rules together, then release SQLite
//! before running any user-authored matching work.
use super::chapter_images::{Manifest, manifest_in};
use super::collection_page::STORAGE;
use super::reading_rules::rules_in;
use super::sqlite::{SqliteLibrary, chapter_in, db_error};
use super::translations;
use crate::domain::reading_rules::{
    ChapterImageLocation, ChapterImages, OpenedChapter, PreparedChapter, apply, apply_with_offsets,
};

pub(crate) mod position;

pub(crate) fn chapter(db: &str, id: u32, index: u32) -> Result<PreparedChapter, String> {
    Ok(open(db, id, index, false)?.reading)
}

pub(crate) fn open(
    db: &str,
    id: u32,
    index: u32,
    include_translation: bool,
) -> Result<OpenedChapter, String> {
    let (raw, rules, position, manifest, saved) = {
        let mut library = SqliteLibrary::open(db)?;
        // Legacy imports may need to write. Complete them before the read
        // transaction and never let their failure hide the original chapter.
        let migrated =
            include_translation.then(|| translations::migrate_in(library.connection(), db));
        let tx = library.connection().transaction().map_err(db_error)?;
        let original = chapter_in(&tx, id, index)?;
        let manifest = manifest_in(&tx, id, index, &original.text)?;
        if original.text.is_empty() && manifest.is_none() {
            return Err(STORAGE.into());
        }
        // A damaged or oversized rule must not make an offline book unreadable.
        let rules = rules_in(&tx, Some(id)).unwrap_or_default();
        // Keep the text readable even if we cannot authorize a later write.
        let position = position::current(&tx, id).ok();
        let saved = match migrated {
            None => Ok(None),
            Some(result) => result.and_then(|()| translations::get_in(&tx, id, index, false)),
        };
        tx.commit().map_err(db_error)?;
        (original, rules, position, manifest, saved)
    };
    // Hash the original after releasing the snapshot. No second read can
    // substitute another edition between the user text and its translation.
    let translation_unavailable = saved.is_err();
    let translation = saved
        .ok()
        .flatten()
        .filter(|entry| entry.matches(&raw.text))
        .map(|entry| entry.text);
    let mut offsets: Vec<_> = manifest
        .as_ref()
        .map(|m| {
            m.images
                .iter()
                .map(|location| Some(location.text_offset as usize))
                .collect()
        })
        .unwrap_or_default();
    let display = if rules.is_empty() {
        None
    } else {
        apply_with_offsets(&rules, id, &raw.text, false, &mut offsets)
            .ok()
            .filter(|text| text != &raw.text)
    };
    let images = manifest
        .map(|m| prepared_images(m, &raw.text, display.as_deref(), offsets))
        .transpose()?;
    Ok(OpenedChapter {
        reading: PreparedChapter {
            title: raw.title,
            original: raw.text,
            display,
            position,
            images,
        },
        translation,
        translation_unavailable,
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
    for (location, marker) in manifest.images.into_iter().zip(offsets) {
        let offset = original(location.text_offset as usize)?;
        let prepared_offset = match &mut prepared {
            Some(advance) => marker.map(advance).transpose()?,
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
