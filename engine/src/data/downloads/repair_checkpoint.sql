CREATE TRIGGER download_repair_replaced AFTER UPDATE OF body ON chapters
WHEN EXISTS(SELECT 1 FROM download_pending
    WHERE book_id=NEW.book_id AND ordinal=NEW.ordinal AND repair_token IS NOT NULL)
    AND OLD.body IS NOT NEW.body
BEGIN
-- A body-only local edit supersedes an outstanding replacement too.
-- Updates that also name available can run either trigger first. The first
-- deletes the pending row, so completion is counted exactly once.
    UPDATE download_jobs SET completed=completed+NEW.available WHERE book_id=NEW.book_id;
    DELETE FROM download_pending WHERE book_id=NEW.book_id AND ordinal=NEW.ordinal;
END;
