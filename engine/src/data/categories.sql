ALTER TABLE chapters ADD COLUMN available INTEGER NOT NULL DEFAULT 1;
ALTER TABLE chapters ADD COLUMN was_read INTEGER NOT NULL DEFAULT 0;
CREATE TABLE categories (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT UNIQUE NOT NULL
);
CREATE TABLE membership (
    book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    category_id INTEGER NOT NULL REFERENCES categories(id) ON DELETE CASCADE,
    PRIMARY KEY(book_id,category_id)
) WITHOUT ROWID;
CREATE INDEX membership_by_category ON membership(category_id,book_id);
PRAGMA user_version=2;
