-- Job history can be pruned independently of a saved translation.
CREATE TABLE IF NOT EXISTS translation_attribution (
    book_id INTEGER NOT NULL,
    ordinal INTEGER NOT NULL,
    engine_id TEXT NOT NULL CHECK(octet_length(engine_id) BETWEEN 1 AND 64),
    job_id TEXT NOT NULL CHECK(octet_length(job_id) BETWEEN 1 AND 128),
    foreground INTEGER NOT NULL CHECK(foreground IN (0,1)),
    PRIMARY KEY(book_id, ordinal),
    FOREIGN KEY(book_id, ordinal) REFERENCES saved_translations(book_id, ordinal) ON DELETE CASCADE
) WITHOUT ROWID;

CREATE TRIGGER IF NOT EXISTS saved_translation_clear_attribution
AFTER UPDATE ON saved_translations
BEGIN
    DELETE FROM translation_attribution WHERE book_id=OLD.book_id AND ordinal=OLD.ordinal;
END;

PRAGMA user_version=41;
