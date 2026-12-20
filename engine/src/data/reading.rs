//! Snapshot the original and scoped rules together, then release SQLite
//! before running any user-authored matching work.
use super::reading_rules::rules_in;
use super::sqlite::{SqliteLibrary, chapter_in, db_error};
use crate::domain::reading_rules::{PreparedChapter, apply};

pub(crate) mod position;

pub(crate) fn chapter(db: &str, id: u32, index: u32) -> Result<PreparedChapter, String> {
    let (raw, rules, position) = {
        let mut library = SqliteLibrary::open(db)?;
        let tx = library.connection().transaction().map_err(db_error)?;
        let original = chapter_in(&tx, id, index)?;
        // A damaged or oversized rule must not make an offline book unreadable.
        let rules = rules_in(&tx, Some(id)).unwrap_or_default();
        // Keep the text readable even if we cannot authorize a later write.
        let position = position::current(&tx, id).ok();
        tx.commit().map_err(db_error)?;
        (original, rules, position)
    };
    let display = if rules.is_empty() {
        None
    } else {
        apply(&rules, id, &raw.text, false)
            .ok()
            .filter(|text| text != &raw.text)
    };
    Ok(PreparedChapter {
        title: raw.title,
        original: raw.text,
        display,
        position,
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
