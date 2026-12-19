-- Private device state, excluded from portable backups. An absent row may
-- import a previous vault. NULL sealed with unreadable=0 is a disconnect.
CREATE TABLE IF NOT EXISTS tracker_accounts (
    provider TEXT PRIMARY KEY CHECK(provider IN ('aniList','myAnimeList','kitsu','mangaUpdates','myNovelList')),
    revision TEXT NOT NULL CHECK(length(revision)=32),
    sealed BLOB CHECK(length(sealed)<=3211264),
    unreadable INTEGER NOT NULL DEFAULT 0 CHECK(unreadable IN (0,1)),
    CHECK(sealed IS NULL OR unreadable=0)
);

-- Serialize remote mutations across native and server processes without
-- keeping a write transaction open while the provider replies.
CREATE TABLE IF NOT EXISTS tracker_operations (
    provider TEXT PRIMARY KEY CHECK(provider IN ('aniList','myAnimeList','kitsu','mangaUpdates','myNovelList')),
    owner TEXT NOT NULL CHECK(length(owner)=32),
    deadline INTEGER NOT NULL
);
