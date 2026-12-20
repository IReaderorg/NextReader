FROM {copies} m
CROSS JOIN chapters c ON c.book_id=m.book_id AND c.ordinal=m.ordinal
CROSS JOIN linked_books lb ON lb.book_id=m.book_id
CROSS JOIN books b ON b.id=m.book_id
WHERE c.available=1 AND (?1=0 OR c.was_read=1)
  AND m.book_id BETWEEN coalesce(?2, 1) AND coalesce(?2, 4294967295)
