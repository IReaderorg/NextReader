-- Local ownership survives an empty collection. Only partially imported
-- collections retain their original bytes. Never export recovery data.
CREATE TABLE IF NOT EXISTS feature_imports (
    name TEXT NOT NULL,
    original_key TEXT NOT NULL DEFAULT '',
    from_sqlite INTEGER NOT NULL DEFAULT 0 CHECK(from_sqlite IN (0,1)),
    recovery_type TEXT,
    recovery_json TEXT,
    PRIMARY KEY(name, original_key)
) WITHOUT ROWID;
