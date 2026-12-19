CREATE TABLE IF NOT EXISTS app_kv (
    key TEXT PRIMARY KEY NOT NULL,
    value_type TEXT NOT NULL,
    value_json TEXT NOT NULL,
    updated_at REAL NOT NULL DEFAULT (unixepoch('subsec'))
);
PRAGMA user_version=9;
