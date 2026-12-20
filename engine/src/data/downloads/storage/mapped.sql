-- Historical chapters form a contiguous prefix. Keys follow the ordinals
-- even when an edition changes, is undone or is restored from backup.
(SELECT l.book_id, l.ordinal, l.chapter_url
 FROM linked_chapters l
 WHERE NOT EXISTS (
   SELECT 1 FROM legacy_chapters old
   WHERE old.book_id=l.book_id AND old.ordinal>=l.ordinal
 ))
