CREATE TABLE chapter_image_sets (
    book_id INTEGER NOT NULL,
    ordinal INTEGER NOT NULL,
    revision BLOB NOT NULL CHECK(typeof(revision)='blob' AND length(revision)=32),
    image_count INTEGER NOT NULL CHECK(image_count BETWEEN 1 AND 128),
    PRIMARY KEY(book_id,ordinal),
    FOREIGN KEY(book_id,ordinal) REFERENCES "chapters"(book_id,ordinal) ON DELETE CASCADE
) WITHOUT ROWID;
