ALTER TABLE chapters ADD COLUMN added_at REAL NOT NULL DEFAULT 0;
ALTER TABLE chapters ADD COLUMN visited_at REAL NOT NULL DEFAULT 0;
UPDATE chapters SET visited_at = COALESCE(
    (SELECT last_read FROM books WHERE id = book_id AND chapter = ordinal), 0);
CREATE INDEX recent_additions ON chapters(added_at DESC,book_id DESC,ordinal DESC) WHERE added_at>0;
CREATE INDEX recent_reads ON chapters(visited_at DESC,book_id DESC,ordinal DESC) WHERE visited_at>0;
-- A chapter and its activity are committed together, including book imports.
CREATE TRIGGER remember_addition AFTER INSERT ON chapters WHEN NEW.added_at=0 BEGIN
    UPDATE chapters SET added_at=unixepoch('subsec'),
        visited_at=COALESCE((SELECT last_read FROM books WHERE id=NEW.book_id AND chapter=NEW.ordinal),0)
    WHERE book_id=NEW.book_id AND ordinal=NEW.ordinal;
END;
CREATE TRIGGER remember_visit AFTER UPDATE OF last_read ON books BEGIN
    UPDATE chapters SET visited_at=NEW.last_read,was_read=(was_read OR NEW.progress>=1)
    WHERE book_id=NEW.id AND ordinal=NEW.chapter AND available=1;
END;
PRAGMA user_version=3;
