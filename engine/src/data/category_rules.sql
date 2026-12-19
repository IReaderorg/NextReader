-- The ordinal preserves the preference list's insertion order. Several rules
-- targeting one category are allowed, so a category match is a logical OR.
CREATE TABLE IF NOT EXISTS category_rules (
    ordinal INTEGER PRIMARY KEY,
    id TEXT UNIQUE NOT NULL CHECK(octet_length(id) BETWEEN 1 AND 384),
    category_id INTEGER NOT NULL REFERENCES categories(id) ON DELETE CASCADE,
    kind TEXT NOT NULL CHECK(kind IN ('titleContains','authorContains','favoritesOnly','downloadedOnly','finishedOnly','minChapters')),
    value TEXT NOT NULL CHECK(octet_length(value) <= 3072),
    enabled INTEGER NOT NULL CHECK(enabled IN (0,1)),
    updated_at_ms INTEGER NOT NULL CHECK(updated_at_ms BETWEEN 0 AND 9007199254740991)
);
CREATE INDEX IF NOT EXISTS category_rules_by_category ON category_rules(category_id);
-- Smart counts should not fetch chapter bodies just to check read flags.
CREATE INDEX IF NOT EXISTS chapter_read_flags ON chapters(book_id,was_read);
