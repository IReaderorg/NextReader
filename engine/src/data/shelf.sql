-- A single undo record, protected against changes from every other writer.
-- The index contains only the chapter identities whose flags were changed.
CREATE TABLE IF NOT EXISTS shelf_token(
    singleton INTEGER PRIMARY KEY CHECK(singleton=1),
    token TEXT NOT NULL,
    prior INTEGER NOT NULL CHECK(prior IN (0,1)),
    armed INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS shelf_delta(
    book_id INTEGER NOT NULL,
    ordinal INTEGER NOT NULL,
    PRIMARY KEY(book_id,ordinal)
) WITHOUT ROWID;
CREATE TRIGGER IF NOT EXISTS shelf_cleanup AFTER DELETE ON shelf_token
BEGIN DELETE FROM shelf_delta; END;
CREATE TRIGGER IF NOT EXISTS shelf_changed AFTER UPDATE OF was_read ON chapters
WHEN NEW.was_read<>OLD.was_read AND EXISTS (SELECT 1 FROM shelf_token WHERE armed=1)
    AND EXISTS (SELECT 1 FROM shelf_delta WHERE book_id=OLD.book_id AND ordinal=OLD.ordinal)
BEGIN DELETE FROM shelf_token; END;
CREATE TRIGGER IF NOT EXISTS shelf_deleted BEFORE DELETE ON chapters
WHEN EXISTS (SELECT 1 FROM shelf_delta WHERE book_id=OLD.book_id AND ordinal=OLD.ordinal)
BEGIN DELETE FROM shelf_token; END;
CREATE TRIGGER IF NOT EXISTS shelf_moved AFTER UPDATE OF link_revision ON books
WHEN NEW.link_revision<>OLD.link_revision AND EXISTS (SELECT 1 FROM shelf_delta WHERE book_id=OLD.id)
BEGIN DELETE FROM shelf_token; END;
PRAGMA user_version=8;
