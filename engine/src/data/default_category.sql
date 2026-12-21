-- Absence keeps new books unfiled. A row with NULL means ask on add.
-- Deleting a selected category falls back to unfiled, never to a reused ID.
CREATE TABLE IF NOT EXISTS default_category (
    singleton INTEGER PRIMARY KEY CHECK(singleton=1),
    category_id INTEGER REFERENCES categories(id) ON DELETE CASCADE
);
CREATE TABLE IF NOT EXISTS category_prompts (
    book_id INTEGER PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
    choice INTEGER NOT NULL DEFAULT 1 REFERENCES default_category(singleton) ON DELETE CASCADE
);
