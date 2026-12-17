PRAGMA journal_mode=WAL;
BEGIN IMMEDIATE;
CREATE TABLE IF NOT EXISTS books (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    digest BLOB NOT NULL UNIQUE,
    title TEXT NOT NULL,
    author TEXT NOT NULL,
    chapter_count INTEGER NOT NULL CHECK (chapter_count > 0),
    cover BLOB,
    chapter INTEGER NOT NULL DEFAULT 0 CHECK(chapter >= 0 AND chapter < chapter_count),
    progress REAL NOT NULL DEFAULT 0 CHECK(progress BETWEEN 0 AND 1),
    favorite INTEGER NOT NULL DEFAULT 0,
    last_read REAL NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS chapters (
    book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    ordinal INTEGER NOT NULL,
    title TEXT NOT NULL,
    body TEXT NOT NULL,
    bookmarked INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY(book_id, ordinal)
) WITHOUT ROWID;
PRAGMA user_version=1;
COMMIT;
