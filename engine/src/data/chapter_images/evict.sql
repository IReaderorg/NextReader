CREATE TRIGGER chapter_images_evict BEFORE UPDATE OF body,available ON "chapters"
WHEN EXISTS(SELECT 1 FROM chapter_image_sets WHERE book_id=OLD.book_id AND ordinal=OLD.ordinal)
BEGIN
    -- A stale text-only writer must not erase a newer illustrated download.
    SELECT CASE WHEN NEW.available<>0 OR NEW.body<>'' THEN RAISE(ABORT,'chapter.changed') END;
    DELETE FROM chapter_image_sets WHERE book_id=OLD.book_id AND ordinal=OLD.ordinal;
END;
