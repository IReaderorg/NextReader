use super::sqlite::SqliteLibrary;
use crate::domain::{BookSummary, Chapter, LibraryRepository, Manuscript};
use std::{
    fs::File,
    io::{self, Read, Seek},
    path::Path,
};

/// Validate before opening a writer, including when this is the first import.
pub fn save(db: &str, manuscript: Manuscript) -> Result<BookSummary, String> {
    let digest = manuscript.digest()?;
    SqliteLibrary::open(db)?.insert(&digest, &manuscript)
}

/// The same metadata guard as export, without materializing chapter bodies
/// or opening a writable library for a terminal dry-run.
pub fn preview_export(db: &str, id: u32) -> Result<(), String> {
    let reader = super::restore::preview_library(db)?;
    super::sqlite::check_export(&reader, id)
}

/// Release the SQLite read snapshot before encoding the document.
pub fn book_for_export(db: &str, id: u32) -> Result<Manuscript, String> {
    SqliteLibrary::open(db)?.manuscript(id)
}

pub fn load(path: &Path) -> Result<Manuscript, String> {
    // A user-selected book can be a symlink to a normal document. Reject
    // special files before opening, and let read_book verify the actual
    // handle again. Nonblocking mode covers a race with FIFO replacement.
    const OPEN: &str = "Could not open the selected file.";
    if !path.is_file() {
        return Err(OPEN.into());
    }
    let mut options = File::options();
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(libc::O_NONBLOCK);
    }
    let file = options.read(true).open(path).map_err(|_| OPEN)?;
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
        // A leading empty run contributes no visible text. Retaining it would
        // re-scan the whole prefix on every blank line after the split limit
        // and could replace the explicit title with an invented part number.
        if body.is_empty() && trimmed.is_empty() {
            continue;
        }
        let starts_chapter = trimmed.len() <= 256
            && (trimmed
                .get(..8)
                .is_some_and(|p| p.eq_ignore_ascii_case("chapter "))
                || trimmed.starts_with("# ")
                || trimmed.starts_with("## "));
        if starts_chapter || (body.len() > 100_000 && trimmed.is_empty()) {
            if !body.is_empty() {
                chapters.push(Chapter {
                    title: heading,
                    text: body.trim().to_owned(),
                });
                if chapters.len() > 10_000 {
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
    if !body.is_empty() {
        if chapters.len() >= 10_000 {
            return Err("Too many chapters.".into());
        }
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
    read_complete(file, info.len()).map_err(|_| "Could not read the book.".into())
}

/// The format owner checks the regular-file and size limits first. Rewind
/// inspected handles and reject a short or growing selection, even if the
/// remaining bytes would form a valid UTF-8 or legacy protobuf document.
pub(super) fn read_complete(mut file: File, expected: u64) -> io::Result<Vec<u8>> {
    file.rewind()?;
    let mut bytes = Vec::with_capacity(expected as usize + 1);
    file.take(expected + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 != expected {
        return Err(io::ErrorKind::InvalidData.into());
    }
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    #[test]
    fn size_changed_between_metadata_and_read_is_never_an_accepted_prefix() {
        use std::io::Write;
        for expected in [2, 4] {
            let mut file = tempfile::tempfile().expect("document");
            file.write_all(b"abc").expect("write fixture");
            assert!(super::read_complete(file, expected).is_err());
        }
    }
}
