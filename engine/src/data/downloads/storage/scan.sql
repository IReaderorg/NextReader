-- Count only genuine source mappings. The two chapter probes use covering
-- indexes, so listing a library never visits its downloaded text.
SELECT b.id, b.link_revision, b.chapter_count,
       CASE WHEN octet_length(b.digest)=32 THEN b.digest END,
       lb.book_id IS NOT NULL, count(c.ordinal),
       count(m.ordinal), count(r.ordinal),
       octet_length(b.title)<=8192 AND octet_length(b.author)<=8192
FROM books b
LEFT JOIN linked_books lb ON lb.book_id=b.id
LEFT JOIN chapters c INDEXED BY offline_chapters
    ON c.book_id=b.id AND c.available=1
LEFT JOIN {copies} m ON m.book_id=lb.book_id AND m.ordinal=c.ordinal
LEFT JOIN chapters r INDEXED BY chapter_read_flags
    ON r.book_id=m.book_id AND r.was_read=1 AND r.ordinal=m.ordinal
GROUP BY b.id
ORDER BY count(c.ordinal) DESC, b.id
