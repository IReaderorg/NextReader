-- Reviewed references only. The active catalog, chapter ordinals and grants
-- stay in their existing owners even when the preferred edition changes.
CREATE TABLE provider_works (
    book_id INTEGER PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
    work_key TEXT NOT NULL UNIQUE CHECK(length(work_key)=64),
    revision INTEGER NOT NULL CHECK(revision BETWEEN 1 AND 4294967295)
);

CREATE TABLE provider_editions (
    book_id INTEGER NOT NULL REFERENCES provider_works(book_id) ON DELETE CASCADE,
    edition_key TEXT NOT NULL CHECK(length(edition_key)=64),
    ordinal INTEGER NOT NULL CHECK(ordinal BETWEEN 0 AND 31),
    kind TEXT NOT NULL CHECK(octet_length(kind) BETWEEN 1 AND 32),
    title TEXT NOT NULL CHECK(octet_length(title) BETWEEN 1 AND 512),
    language TEXT NOT NULL CHECK(octet_length(language)<=35),
    translation_group TEXT NOT NULL CHECK(octet_length(translation_group)<=128),
    preferred INTEGER NOT NULL CHECK(preferred IN (0,1)),
    local_book_id INTEGER REFERENCES books(id) ON DELETE CASCADE,
    PRIMARY KEY(book_id,edition_key),
    UNIQUE(book_id,ordinal),
    UNIQUE(book_id,local_book_id)
) WITHOUT ROWID;
CREATE INDEX provider_local_book ON provider_editions(local_book_id,book_id)
    WHERE local_book_id IS NOT NULL;

-- A URL namespace includes its source ID. Its first URL is canonical and
-- subsequent ones are aliases. External IDs have their own namespaces.
CREATE TABLE provider_identifiers (
    book_id INTEGER NOT NULL,
    edition_key TEXT NOT NULL,
    ordinal INTEGER NOT NULL CHECK(ordinal BETWEEN 0 AND 16),
    namespace TEXT NOT NULL CHECK(octet_length(namespace) BETWEEN 1 AND 516),
    value TEXT NOT NULL CHECK(octet_length(value) BETWEEN 1 AND 4096),
    PRIMARY KEY(book_id,edition_key,ordinal),
    FOREIGN KEY(book_id,edition_key)
      REFERENCES provider_editions(book_id,edition_key) ON DELETE CASCADE
) WITHOUT ROWID;
CREATE INDEX provider_lookup ON provider_identifiers(namespace,value,book_id,edition_key);

-- Invalidate a pending review if a local target is removed. Never bind a
-- stale preference to a future book which reuses the same SQLite row ID.
CREATE TRIGGER provider_detach BEFORE DELETE ON books BEGIN
    UPDATE provider_works SET revision=revision+1
      WHERE book_id IN (SELECT book_id FROM provider_editions
                        WHERE local_book_id=OLD.id AND book_id<>OLD.id);
END;
