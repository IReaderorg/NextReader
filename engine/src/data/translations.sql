CREATE TABLE IF NOT EXISTS saved_translations (
    book_id INTEGER NOT NULL,
    ordinal INTEGER NOT NULL,
    title TEXT NOT NULL CHECK(octet_length(title)<=2048),
    source_lang TEXT NOT NULL CHECK(octet_length(source_lang)<=32),
    target_lang TEXT NOT NULL CHECK(octet_length(target_lang)<=32),
    source_hash TEXT NOT NULL CHECK(octet_length(source_hash)<=128),
    updated_at_ms INTEGER NOT NULL CHECK(updated_at_ms BETWEEN 0 AND 9007199254740991),
    char_count INTEGER NOT NULL CHECK(char_count BETWEEN 1 AND 2097152),
    text TEXT NOT NULL CHECK(octet_length(text) BETWEEN 1 AND 2097152),
    PRIMARY KEY(book_id, ordinal),
    FOREIGN KEY(book_id, ordinal) REFERENCES chapters(book_id, ordinal) ON DELETE CASCADE
) WITHOUT ROWID;
-- Both global and per-book listings can use covering indexes without fetching text.
CREATE INDEX IF NOT EXISTS translations_recent ON saved_translations(
    updated_at_ms DESC, book_id, ordinal, title, source_lang, target_lang, char_count
);
CREATE INDEX IF NOT EXISTS translations_by_book ON saved_translations(
    book_id, updated_at_ms DESC, ordinal, title, source_lang, target_lang, char_count
);
CREATE TABLE IF NOT EXISTS translation_import (
    singleton INTEGER PRIMARY KEY CHECK(singleton=1)
);
PRAGMA user_version=13;
