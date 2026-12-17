use crate::samples::SHELF;

pub struct Book {
    pub id: String,
    pub title: String,
    pub author: String,
}

/// A lightweight shelf. Fetch prose only when opening a book.
pub fn library() -> Vec<Book> {
    SHELF
        .iter()
        .map(|book| Book {
            id: book.id.into(),
            title: book.title.into(),
            author: book.author.into(),
        })
        .collect()
}

pub fn chapter(id: String) -> Option<String> {
    SHELF
        .iter()
        .find(|book| book.id == id)
        .map(|book| book.text.into())
}
