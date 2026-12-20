CREATE TABLE chapter_images (
    book_id INTEGER NOT NULL,
    ordinal INTEGER NOT NULL,
    sequence INTEGER NOT NULL CHECK(sequence BETWEEN 0 AND 8191),
    text_offset INTEGER NOT NULL CHECK(text_offset BETWEEN 0 AND 8388608),
    alt TEXT CHECK(alt IS NULL OR (octet_length(alt) BETWEEN 1 AND 4096 AND instr(alt,'://')=0)),
    width INTEGER NOT NULL CHECK(width BETWEEN 1 AND 4096),
    height INTEGER NOT NULL CHECK(height BETWEEN 1 AND 4096 AND width*height<=4194304),
    digest BLOB NOT NULL CHECK(typeof(digest)='blob' AND length(digest)=32),
    png BLOB NOT NULL CHECK(typeof(png)='blob' AND length(png) BETWEEN 1 AND 4194304),
    PRIMARY KEY(book_id,ordinal,sequence),
    FOREIGN KEY(book_id,ordinal) REFERENCES chapter_image_sets(book_id,ordinal) ON DELETE CASCADE
) WITHOUT ROWID;
