CREATE TABLE IF NOT EXISTS book_organization (
    book_id INTEGER PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
    archived INTEGER NOT NULL DEFAULT 0 CHECK(archived IN (0,1)),
    pinned_order INTEGER NOT NULL DEFAULT 0 CHECK(pinned_order >= 0)
);
CREATE UNIQUE INDEX IF NOT EXISTS pinned_book_order ON book_organization(pinned_order)
    WHERE pinned_order > 0;
