use super::{
    epub,
    sqlite::{self, SqliteLibrary, db_error},
    wasm_sources::parts::ChapterImage,
};
use crate::domain::{
    BookSummary, Chapter, Illustrations, ImportedBookDetails, LibraryRepository, Manuscript,
    digest_with_illustrations,
};
use std::{
    fs::File,
    io::{self, Read, Seek},
    path::Path,
};

pub(super) mod details;
pub use details::imported_book_details;
mod selected_epub;
pub use selected_epub::{preview_selected_epub, selected_epub};

/// Validate before opening a writer, including when this is the first import.
pub fn save(db: &str, manuscript: Manuscript) -> Result<BookSummary, String> {
    let digest = manuscript.digest()?;
    SqliteLibrary::open(db)?.insert(&digest, &manuscript)
}

/// A checked file import. The only constructor parses all required pages
/// and computes the content identity before the caller opens a writer.
pub struct Import {
    book: Manuscript,
    digest: [u8; 32],
    // A prior importer used synthetic EPUB headings or grouped CBZ pages differently.
    legacy_digest: Option<[u8; 32]>,
    pages: Vec<(u32, Vec<ChapterImage>)>,
    // Import hint only. Page order, book identity and portable data do not
    // change when an archive annotates the direction of its page turns.
    rtl: bool,
    details: Option<ImportedBookDetails>,
}

impl Import {
    pub fn chapter_count(&self) -> u32 {
        self.book.chapters.len() as u32
    }
}

pub fn load_import(path: &Path) -> Result<Import, String> {
    load_named_import(path, path)
}

/// Open the staged file only. The picker display name supplies metadata
/// (extension and fallback title) and is never used for filesystem access.
pub fn load_named_import(path: &Path, name: &Path) -> Result<Import, String> {
    load_import_file(open_file(path)?, name)
}

pub fn load_import_file(file: File, path: &Path) -> Result<Import, String> {
    let mut legacy = PriorImport::default();
    let (book, parsed, rtl, metadata) = read_parts(file, path, Some(&mut legacy))?;
    let mut import = prepare_with_headings(book, parsed, legacy.epub_titles)?;
    if let Some(digest) = legacy.comic_digest.filter(|d| d != &import.digest) {
        import.legacy_digest = Some(digest);
    }
    import.rtl = rtl && !import.pages.is_empty();
    import.details = details::normalize(metadata);
    Ok(import)
}

pub(in crate::data) fn prepare_import(
    book: Manuscript,
    parsed: epub::ImportedPages,
) -> Result<Import, String> {
    prepare_with_headings(book, parsed, Vec::new())
}

fn prepare_with_headings(
    mut book: Manuscript,
    parsed: epub::ImportedPages,
    legacy: Vec<(usize, String)>,
) -> Result<Import, String> {
    let mut images = Illustrations::default();
    let mut pages = Vec::with_capacity(parsed.len());
    for (index, entries) in parsed {
        let mut chapter = Vec::with_capacity(entries.len());
        for (page, pixels) in entries {
            images.record(
                index,
                page.sequence,
                page.text_offset,
                page.alt.as_deref(),
                pixels,
            )?;
            chapter.push(page);
        }
        pages.push((index, chapter));
    }
    // Never re-decode or clone image bytes. Only the small running hashes
    // are needed to recognize a book saved with the older synthesized titles.
    let mut legacy_digest = if legacy.is_empty() {
        None
    } else {
        let mut old = legacy.iter().peekable();
        let chapters = book.chapters.iter().enumerate().map(|(index, chapter)| {
            let title = old.next_if(|(slot, _)| *slot == index)
                .map_or(chapter.title.as_str(), |(_, title)| title.as_str());
            (title, chapter.text.as_str())
        });
        Some(digest_with_illustrations(&book.title, &book.author, chapters, images.clone())?)
    };
    let digest = digest_with_illustrations(
        &book.title,
        &book.author,
        book.chapters.iter().map(|c| (c.title.as_str(), c.text.as_str())),
        images,
    );
    let digest = match digest {
        Ok(value) => value,
        Err(error) => {
            // Optional navigation labels must not break an import at the
            // expanded text limit. The earlier digest validated these titles.
            let previous = legacy_digest.take().ok_or(error)?;
            for (index, title) in legacy {
                book.chapters.get_mut(index).ok_or("import.invalid")?.title = title;
            }
            previous
        }
    };
    Ok(Import {
        book,
        digest,
        legacy_digest,
        pages,
        rtl: false,
        details: None,
    })
}

pub fn save_import(db: &str, import: Import) -> Result<BookSummary, String> {
    save_checked_import(db, import, || Ok(()))
}

/// A rejected checkpoint rolls back the book, category rules and every page.
pub(in crate::data) fn save_checked_import(
    db: &str, import: Import, checkpoint: impl Fn() -> Result<(), String>,
) -> Result<BookSummary, String> {
    SqliteLibrary::open(db)?.insert_with_images(
        (&import.digest, import.legacy_digest.as_ref()),
        &import.book,
        &import.pages,
        import.rtl,
        import.details.as_ref(),
        checkpoint,
    )
}

/// The same metadata guard as export, without materializing chapter bodies
/// or opening a writable library for a terminal dry-run.
pub fn preview_export(db: &str, id: u32) -> Result<(), String> {
    let mut reader = super::restore::preview_library(db)?;
    let tx = reader.transaction().map_err(db_error)?;
    sqlite::check_epub(&tx, id)?;
    tx.commit().map_err(db_error)
}

/// Capture the original text and verified local illustrations together.
/// Only one page at a time crosses from SQLite into private temporary storage.
pub fn epub_for_export(db: &str, id: u32) -> Result<epub::Publication, String> {
    let mut library = SqliteLibrary::open(db)?;
    let tx = library.connection().transaction().map_err(db_error)?;
    let ordinals = sqlite::check_epub(&tx, id)?;
    let book = sqlite::manuscript_in(&tx, id)?;
    let pages = ordinals.into_iter().map(|index| (index, index as usize));
    let pictures = stage_epub_images(&tx, db, id, &book, pages)?;
    tx.commit().map_err(db_error)?;
    Ok(epub::Publication { book, pictures })
}

/// Fetch by library ordinal, but store by position in the exported spine.
fn stage_epub_images(
    conn: &rusqlite::Connection,
    db: &str,
    id: u32,
    book: &Manuscript,
    pages: impl ExactSizeIterator<Item = (u32, usize)>,
) -> Result<Option<epub::Pictures>, String> {
    use super::{chapter_images, collection_page::STORAGE, cover::cover_media};
    if pages.len() == 0 {
        return Ok(None);
    }
    let parent = Path::new(db).parent().ok_or("transfer.storage")?;
    let file = tempfile::tempfile_in(parent).map_err(|_| "transfer.storage")?;
    let mut staged = epub::Pictures::new(file);
    for (index, spine) in pages {
        let chapter = book.chapters.get(spine).ok_or(STORAGE)?;
        let manifest =
            chapter_images::manifest_in(conn, id, index, &chapter.text)?.ok_or(STORAGE)?;
        for page in manifest.images {
            let png = chapter_images::page_in(conn, id, index, page.sequence, &manifest.revision)?;
            if page.bytes as usize != png.len() || !matches!(cover_media(&png), Some(("png", _))) {
                return Err(STORAGE.into());
            }
            staged.push(spine, &page, &png)?;
        }
    }
    Ok(Some(staged))
}

/// Release the SQLite read snapshot before encoding the document.
pub fn book_for_export(db: &str, id: u32) -> Result<Manuscript, String> {
    SqliteLibrary::open(db)?.manuscript(id)
}

pub fn load(path: &Path) -> Result<Manuscript, String> {
    load_file(open_file(path)?, path)
}

fn open_file(path: &Path) -> Result<File, String> {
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
    options.read(true).open(path).map_err(|_| OPEN.to_owned())
}

pub fn import_limit(extension: &str) -> Result<u64, String> {
    match extension {
        "epub" | "cbz" => Ok(super::epub::MAX_ARCHIVE as u64),
        "pdf" => Ok(super::pdf::MAX_FILE),
        "txt" | "md" => Ok(32 * 1024 * 1024),
        _ => Err("Choose an EPUB, CBZ, PDF, TXT or Markdown file.".into()),
    }
}

/// The caller controls the handle. Only the extension and title come from the name.
pub fn load_file(file: File, path: &Path) -> Result<Manuscript, String> {
    let (book, pages, _, _) = read_parts(file, path, None)?;
    epub::plain((book, pages))
}

type ImportedParts = (Manuscript, epub::ImportedPages, bool, ImportedBookDetails);

// Keep only enough information for the older content identity. Comic
// boundaries can change as well as titles, so keep the original digest.
#[derive(Default)]
struct PriorImport {
    epub_titles: Vec<(usize, String)>,
    comic_digest: Option<[u8; 32]>,
}

fn read_parts(
    file: File,
    path: &Path,
    legacy: Option<&mut PriorImport>,
) -> Result<ImportedParts, String> {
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
        let (book, pages) = super::pdf::load_import(file, title)?;
        return Ok((book, pages, false, ImportedBookDetails::default()));
    }
    let limit = import_limit(&extension)?;
    let bytes = read_book(file, limit)?;
    if extension == "epub" {
        return match legacy {
            Some(old) => epub::parse_import_with_navigation(&bytes, Some(&mut old.epub_titles)),
            None => epub::parse_import_with_details(&bytes),
        };
    }
    if extension == "cbz" {
        return super::cbz::parse_import_with_details(
            &bytes, title, legacy.map(|old| &mut old.comic_digest),
        );
    }
    let text = decode_text(bytes, limit as usize).map_err(|error| match error {
        DecodeError::Limit => "Book exceeds the import limit.",
        DecodeError::Encoding => "Please use a UTF-8 text file.",
        DecodeError::Incomplete | DecodeError::Surrogate => "Invalid UTF-16 text file.",
    })?;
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
    Ok((
        Manuscript {
            title,
            author: String::new(),
            chapters,
            cover: None,
        },
        epub::ImportedPages::new(),
        false,
        ImportedBookDetails::default(),
    ))
}

pub(super) enum DecodeError {
    Encoding,
    Incomplete,
    Surrogate,
    Limit,
}

/// Text books and EPUB entries share the same strict decoder. Without an
/// explicit byte order mark the original UTF-8 bytes stay in their allocation.
pub(super) fn decode_text(raw: Vec<u8>, limit: usize) -> Result<String, DecodeError> {
    if raw.len() > limit {
        return Err(DecodeError::Limit);
    }
    let order = match raw.as_slice() {
        [0xff, 0xfe, ..] => u16::from_le_bytes,
        [0xfe, 0xff, ..] => u16::from_be_bytes,
        _ => return String::from_utf8(raw).map_err(|_| DecodeError::Encoding),
    };
    let (pairs, remainder) = raw[2..].as_chunks::<2>();
    if !remainder.is_empty() {
        return Err(DecodeError::Incomplete);
    }
    let mut decoded = String::with_capacity(pairs.len());
    for scalar in char::decode_utf16(pairs.iter().copied().map(order)) {
        let scalar = scalar.map_err(|_| DecodeError::Surrogate)?;
        let next = decoded.len() + scalar.len_utf8();
        if next > limit {
            return Err(DecodeError::Limit);
        }
        if next > decoded.capacity() {
            // Avoid an automatic doubling past the owner's byte budget.
            let more = decoded.len().max(4096).min(limit - decoded.len());
            decoded.try_reserve_exact(more).map_err(|_| DecodeError::Limit)?;
        }
        decoded.push(scalar);
    }
    Ok(decoded)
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
mod illustrated_export;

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
