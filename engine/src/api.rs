use crate::data::{local, sqlite::SqliteLibrary};
use crate::domain::{BookSummary, Chapter, LibraryRepository, import_book, save_position};

pub fn import_file(db: String, path: String) -> Result<BookSummary, String> {
    let manuscript = local::load(std::path::Path::new(&path))?;
    import_book(&mut SqliteLibrary::open(&db)?, manuscript)
}

pub fn list_books(db: String) -> Result<Vec<BookSummary>, String> {
    SqliteLibrary::open(&db)?.list()
}

pub fn read_chapter(db: String, id: u32, index: u32) -> Result<Chapter, String> {
    SqliteLibrary::open(&db)?.chapter(id, index)
}

pub fn set_position(db: String, id: u32, index: u32, progress: f64) -> Result<(), String> {
    save_position(&SqliteLibrary::open(&db)?, id, index, progress)
}

use crate::domain::{ChapterInfo, Manuscript};

pub fn save_book(
    db: String,
    title: String,
    author: String,
    chapters: Vec<Chapter>,
) -> Result<BookSummary, String> {
    import_book(
        &mut SqliteLibrary::open(&db)?,
        Manuscript {
            title,
            author,
            chapters,
            cover: None,
        },
    )
}

pub fn contents(db: String, id: u32) -> Result<Vec<ChapterInfo>, String> {
    SqliteLibrary::open(&db)?.contents(id)
}

pub fn set_favorite(db: String, id: u32, value: bool) -> Result<(), String> {
    SqliteLibrary::open(&db)?.set_favorite(id, value)
}

pub fn bookmark(db: String, id: u32, index: u32, value: bool) -> Result<(), String> {
    SqliteLibrary::open(&db)?.bookmark(id, index, value)
}

pub fn cover(db: String, id: u32) -> Result<Option<Vec<u8>>, String> {
    SqliteLibrary::open(&db)?.cover(id)
}

pub fn remove_book(db: String, id: u32) -> Result<(), String> {
    SqliteLibrary::open(&db)?.remove(id)
}

pub fn export_book(db: String, id: u32) -> Result<Vec<u8>, String> {
    crate::data::epub::export(&SqliteLibrary::open(&db)?.manuscript(id)?)
}
