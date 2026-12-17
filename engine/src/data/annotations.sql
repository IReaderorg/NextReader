CREATE TABLE annotations (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    book_id INTEGER NOT NULL,
    ordinal INTEGER NOT NULL,
    start_utf16 INTEGER NOT NULL CHECK(start_utf16 >= 0),
    end_utf16 INTEGER NOT NULL CHECK(end_utf16 > start_utf16),
    quote TEXT NOT NULL,
    note TEXT NOT NULL,
    color INTEGER NOT NULL CHECK(color BETWEEN 0 AND 5),
    revision INTEGER NOT NULL DEFAULT 1 CHECK(revision > 0),
    updated_at REAL NOT NULL DEFAULT (unixepoch('subsec')),
    body_hash BLOB NOT NULL CHECK(length(body_hash)=32),
    prefix TEXT NOT NULL,
    suffix TEXT NOT NULL,
    UNIQUE(book_id,ordinal,body_hash,start_utf16,end_utf16),
    FOREIGN KEY(book_id,ordinal) REFERENCES chapters(book_id,ordinal) ON DELETE CASCADE
);
CREATE INDEX annotations_by_chapter ON annotations(book_id,ordinal,start_utf16,id);
PRAGMA user_version=5;
