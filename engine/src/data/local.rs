use super::sqlite::SqliteLibrary;
use crate::domain::{BookSummary, Chapter, LibraryRepository, Manuscript};
use std::{fs::File, io::Read, path::Path};

/// Validate before opening a writer, including when this is the first import.
pub fn save(db: &str, manuscript: Manuscript) -> Result<BookSummary, String> {
    let digest = manuscript.digest()?;
    SqliteLibrary::open(db)?.insert(&digest, &manuscript)
}

/// Release the SQLite read snapshot before encoding the document.
pub fn book_for_export(db: &str, id: u32) -> Result<Manuscript, String> {
    SqliteLibrary::open(db)?.manuscript(id)
}

pub fn load(path: &Path) -> Result<Manuscript, String> {
    let file = File::open(path).map_err(|_| "Could not open the selected file.")?;
    load_file(file, path)
}

pub fn import_limit(extension: &str) -> Result<u64, String> {
    match extension {
        "epub" => Ok(super::epub::MAX_ARCHIVE as u64),
        "pdf" => Ok(super::pdf::MAX_FILE),
        "txt" | "md" => Ok(32 * 1024 * 1024),
        _ => Err("Choose an EPUB, PDF, TXT or Markdown file.".into()),
    }
}

/// The caller controls the handle. Only the extension and title come from the name.
pub fn load_file(file: File, path: &Path) -> Result<Manuscript, String> {
    let extension = path
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or_default()
        .to_lowercase();
    let title = path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Untitled")
        .to_string();
    if extension == "pdf" {
        return super::pdf::load(file, title);
    }
    let limit = import_limit(&extension)?;
    let bytes = read_book(file, limit)?;
    if extension == "epub" {
        return super::epub::parse(&bytes);
    }
    let text = String::from_utf8(bytes).map_err(|_| "Please use a UTF-8 text file.")?;
    if text.contains('\0') {
        return Err("Cannot read binary files as text.".into());
    }
    let mut chapters = Vec::new();
    let mut heading = title.clone();
    let mut body = String::new();
    for line in text.trim_start_matches('\u{feff}').lines() {
        let trimmed = line.trim();
        let starts_chapter = trimmed.len() <= 256
            && (trimmed
                .get(..8)
                .is_some_and(|p| p.eq_ignore_ascii_case("chapter "))
                || trimmed.starts_with("# ")
                || trimmed.starts_with("## "));
        if starts_chapter || (body.len() > 100_000 && trimmed.is_empty()) {
            if !body.trim().is_empty() {
                chapters.push(Chapter {
                    title: heading,
                    text: body.trim().to_owned(),
                });
                if chapters.len() > 10000 {
                    return Err("Too many chapters.".into());
                }
                body.clear();
            }
            heading = if starts_chapter {
                trimmed.trim_start_matches('#').trim().to_owned()
            } else {
                format!("Part {}", chapters.len() + 1)
            };
        } else {
            body.push_str(line);
            body.push('\n');
        }
    }
    if !body.trim().is_empty() {
        chapters.push(Chapter {
            title: heading,
            text: body.trim().to_owned(),
        });
    }
    Ok(Manuscript {
        title,
        author: String::new(),
        chapters,
        cover: None,
    })
}

pub(super) fn read_book(file: File, limit: u64) -> Result<Vec<u8>, String> {
    let info = file.metadata().map_err(|_| "Could not inspect the book.")?;
    if !info.is_file() || info.len() > limit {
        return Err("Book exceeds the import limit.".into());
    }
    let mut bytes = Vec::new();
    file.take(limit + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| "Could not read the book.")?;
    if bytes.len() as u64 > limit {
        return Err("Book exceeds the import limit.".into());
    }
    Ok(bytes)
}
