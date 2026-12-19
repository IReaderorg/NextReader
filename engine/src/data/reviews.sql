CREATE TABLE IF NOT EXISTS book_reviews (
    book_id INTEGER PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
    rating INTEGER NOT NULL CHECK(rating BETWEEN 1 AND 5),
    title TEXT NOT NULL CHECK(octet_length(title)<=8192),
    body TEXT NOT NULL CHECK(octet_length(body)<=524288),
    spoiler INTEGER NOT NULL CHECK(spoiler IN (0,1)),
    updated_at_us INTEGER NOT NULL CHECK(updated_at_us BETWEEN 0 AND 9007199254740991)
);
CREATE TABLE IF NOT EXISTS chapter_reviews (
    book_id INTEGER NOT NULL,
    ordinal INTEGER NOT NULL,
    rating INTEGER NOT NULL CHECK(rating BETWEEN 1 AND 5),
    title TEXT NOT NULL CHECK(octet_length(title)<=8192),
    body TEXT NOT NULL CHECK(octet_length(body)<=524288),
    updated_at_us INTEGER NOT NULL CHECK(updated_at_us BETWEEN 0 AND 9007199254740991),
    PRIMARY KEY(book_id, ordinal),
    FOREIGN KEY(book_id, ordinal) REFERENCES chapters(book_id, ordinal) ON DELETE CASCADE
) WITHOUT ROWID;
