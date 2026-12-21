-- Device-only. Nothing from this table is serialized into a backup.
CREATE TABLE IF NOT EXISTS personal_sync (
    singleton INTEGER PRIMARY KEY CHECK(singleton=1),
    revision INTEGER NOT NULL DEFAULT 0 CHECK(revision BETWEEN 0 AND 9007199254740991),
    provider TEXT NOT NULL DEFAULT 'disabled' CHECK(provider IN ('disabled','supabase','drive','webDav')),
    drive_scope BLOB CHECK(length(drive_scope)=32),
    dav_url TEXT NOT NULL DEFAULT '' CHECK(octet_length(dav_url)<=4096),
    dav_session BLOB CHECK(length(dav_session)<=131072),
    url TEXT NOT NULL DEFAULT ''  CHECK(octet_length(url)<=2048),
    public_key TEXT NOT NULL DEFAULT '' CHECK(octet_length(public_key)<=16384),
    session BLOB CHECK(length(session)<=131072),
    shared_scope BLOB CHECK(length(shared_scope)=32),
    prefs TEXT CHECK(octet_length(prefs)<=4096),
    reader_base TEXT CHECK(octet_length(reader_base)<=2048),
    dirty INTEGER NOT NULL DEFAULT 1 CHECK(dirty IN (0,1)),
    watch INTEGER NOT NULL DEFAULT 0 CHECK(watch IN (0,1)),
    last_sync INTEGER NOT NULL DEFAULT 0,
    applied INTEGER NOT NULL DEFAULT 0,
    CHECK(shared_scope IS NULL OR session IS NULL)
);
INSERT OR IGNORE INTO personal_sync(singleton) VALUES(1);

-- Coalesce changes into a single persistent flag. The observer never scans chapters
-- until the user has enabled sync, selected content and met network restrictions.
CREATE TRIGGER IF NOT EXISTS personal_books_insert AFTER INSERT ON books
WHEN (SELECT watch=1 AND dirty=0 FROM personal_sync WHERE singleton=1)
BEGIN UPDATE personal_sync SET dirty=1 WHERE singleton=1; END;
CREATE TRIGGER IF NOT EXISTS personal_books_update AFTER UPDATE OF title,author,favorite,chapter,progress,last_read ON books
WHEN (SELECT watch=1 AND dirty=0 FROM personal_sync WHERE singleton=1)
BEGIN UPDATE personal_sync SET dirty=1 WHERE singleton=1; END;
CREATE TRIGGER IF NOT EXISTS personal_books_delete AFTER DELETE ON books
WHEN (SELECT watch=1 AND dirty=0 FROM personal_sync WHERE singleton=1)
BEGIN UPDATE personal_sync SET dirty=1 WHERE singleton=1; END;
CREATE TRIGGER IF NOT EXISTS personal_chapters_insert AFTER INSERT ON chapters
WHEN (SELECT watch=1 AND dirty=0 FROM personal_sync WHERE singleton=1)
BEGIN UPDATE personal_sync SET dirty=1 WHERE singleton=1; END;
CREATE TRIGGER IF NOT EXISTS personal_chapters_update AFTER UPDATE OF title,body,available,was_read,bookmarked ON chapters
WHEN (SELECT watch=1 AND dirty=0 FROM personal_sync WHERE singleton=1)
BEGIN UPDATE personal_sync SET dirty=1 WHERE singleton=1; END;
CREATE TRIGGER IF NOT EXISTS personal_chapters_delete AFTER DELETE ON chapters
WHEN (SELECT watch=1 AND dirty=0 FROM personal_sync WHERE singleton=1)
BEGIN UPDATE personal_sync SET dirty=1 WHERE singleton=1; END;
CREATE TRIGGER IF NOT EXISTS personal_membership_insert AFTER INSERT ON membership
WHEN (SELECT watch=1 AND dirty=0 FROM personal_sync WHERE singleton=1)
BEGIN UPDATE personal_sync SET dirty=1 WHERE singleton=1; END;
CREATE TRIGGER IF NOT EXISTS personal_membership_update AFTER UPDATE ON membership
WHEN (SELECT watch=1 AND dirty=0 FROM personal_sync WHERE singleton=1)
BEGIN UPDATE personal_sync SET dirty=1 WHERE singleton=1; END;
CREATE TRIGGER IF NOT EXISTS personal_membership_delete AFTER DELETE ON membership
WHEN (SELECT watch=1 AND dirty=0 FROM personal_sync WHERE singleton=1)
BEGIN UPDATE personal_sync SET dirty=1 WHERE singleton=1; END;
CREATE TRIGGER IF NOT EXISTS personal_categories_insert AFTER INSERT ON categories
WHEN (SELECT watch=1 AND dirty=0 FROM personal_sync WHERE singleton=1)
BEGIN UPDATE personal_sync SET dirty=1 WHERE singleton=1; END;
CREATE TRIGGER IF NOT EXISTS personal_categories_update AFTER UPDATE ON categories
WHEN (SELECT watch=1 AND dirty=0 FROM personal_sync WHERE singleton=1)
BEGIN UPDATE personal_sync SET dirty=1 WHERE singleton=1; END;
CREATE TRIGGER IF NOT EXISTS personal_categories_delete AFTER DELETE ON categories
WHEN (SELECT watch=1 AND dirty=0 FROM personal_sync WHERE singleton=1)
BEGIN UPDATE personal_sync SET dirty=1 WHERE singleton=1; END;
CREATE TRIGGER IF NOT EXISTS personal_tracker_accounts_insert AFTER INSERT ON tracker_accounts
WHEN (SELECT watch=1 AND dirty=0 FROM personal_sync WHERE singleton=1)
BEGIN UPDATE personal_sync SET dirty=1 WHERE singleton=1; END;
CREATE TRIGGER IF NOT EXISTS personal_tracker_accounts_update AFTER UPDATE ON tracker_accounts
WHEN (SELECT watch=1 AND dirty=0 FROM personal_sync WHERE singleton=1)
BEGIN UPDATE personal_sync SET dirty=1 WHERE singleton=1; END;
CREATE TRIGGER IF NOT EXISTS personal_tracker_accounts_delete AFTER DELETE ON tracker_accounts
WHEN (SELECT watch=1 AND dirty=0 FROM personal_sync WHERE singleton=1)
BEGIN UPDATE personal_sync SET dirty=1 WHERE singleton=1; END;
CREATE TRIGGER IF NOT EXISTS personal_reading_sessions_insert AFTER INSERT ON reading_sessions
WHEN (SELECT watch=1 AND dirty=0 FROM personal_sync WHERE singleton=1)
BEGIN UPDATE personal_sync SET dirty=1 WHERE singleton=1; END;
CREATE TRIGGER IF NOT EXISTS personal_reading_sessions_update AFTER UPDATE ON reading_sessions
WHEN (SELECT watch=1 AND dirty=0 FROM personal_sync WHERE singleton=1)
BEGIN UPDATE personal_sync SET dirty=1 WHERE singleton=1; END;
