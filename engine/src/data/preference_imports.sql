-- Local completion records survive clearing preferences. They never travel
-- in a library backup and are committed alongside the data they describe.
CREATE TABLE IF NOT EXISTS preference_imports (
    source TEXT PRIMARY KEY NOT NULL,
    previously_active INTEGER CHECK(previously_active IN (0,1)),
    completed_at REAL DEFAULT (unixepoch('subsec'))
) WITHOUT ROWID;
PRAGMA user_version=11;
