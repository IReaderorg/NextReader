-- Serve availability counts and seek to the next downloaded ordinal without
-- walking the chapter bodies skipped by the health scan.
CREATE INDEX IF NOT EXISTS offline_chapters ON chapters(book_id,available,ordinal);
PRAGMA user_version=12;
