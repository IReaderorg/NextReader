CREATE TABLE linked_books (
    book_id INTEGER PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
    source_id TEXT NOT NULL,
    book_url TEXT NOT NULL,
    synopsis TEXT NOT NULL,
    UNIQUE(source_id, book_url)
);
CREATE TABLE linked_chapters (
    book_id INTEGER NOT NULL REFERENCES linked_books(book_id) ON DELETE CASCADE,
    ordinal INTEGER NOT NULL,
    chapter_url TEXT NOT NULL,
    PRIMARY KEY(book_id, ordinal),
    UNIQUE(book_id, chapter_url),
    FOREIGN KEY(book_id, ordinal) REFERENCES chapters(book_id, ordinal) ON DELETE CASCADE
) WITHOUT ROWID;
PRAGMA user_version=4;
