ALTER TABLE books ADD COLUMN link_revision INTEGER NOT NULL DEFAULT 0;
CREATE TABLE migration_undo(
    book_id INTEGER PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
    digest BLOB NOT NULL,
    source_id TEXT,
    book_url TEXT,
    synopsis TEXT
);
CREATE TABLE migration_undo_chapters(
    book_id INTEGER NOT NULL REFERENCES migration_undo(book_id) ON DELETE CASCADE,
    ordinal INTEGER NOT NULL,
    chapter_url TEXT NOT NULL,
    PRIMARY KEY(book_id,ordinal),
    FOREIGN KEY(book_id,ordinal) REFERENCES chapters(book_id,ordinal) ON DELETE CASCADE
) WITHOUT ROWID;
PRAGMA user_version=6;
