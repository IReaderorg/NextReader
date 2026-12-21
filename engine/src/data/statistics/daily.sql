-- Rebuild totals from high-water marks, independent of insertion or replay order.
WITH activity AS (
    SELECT day, sum(elapsed_ms) AS elapsed,
           sum(CASE WHEN listening THEN elapsed_ms ELSE 0 END) AS listening,
           count(*) AS sessions, max(elapsed_ms) AS longest,
           max(CASE WHEN local_hour BETWEEN 0 AND 2 THEN 1 ELSE 0 END) AS night_owl,
           max(CASE WHEN local_hour BETWEEN 3 AND 5 THEN 1 ELSE 0 END) AS early_bird
    FROM reading_sessions WHERE day <= ?1 GROUP BY day
), completions AS (
    SELECT day, words, row_number() OVER (
        PARTITION BY book_key,ordinal ORDER BY day,session_id
    ) AS occurrence
    FROM reading_sessions WHERE words>0 AND day <= ?1
        AND session_id NOT IN (SELECT session_id FROM reading_pending_chapters)
    UNION ALL
    SELECT day, words, row_number() OVER (
        PARTITION BY book_key,p.identity ORDER BY day,s.session_id
    ) AS occurrence
    -- Drive this branch from the usually empty pending table.
    FROM reading_pending_chapters p CROSS JOIN reading_sessions s USING(session_id)
    WHERE words>0 AND day <= ?1
), chapters AS (
    SELECT day, count(*) AS chapters, sum(words) AS words
    FROM completions WHERE occurrence=1 GROUP BY day
), finished AS (
    SELECT min(day) AS day FROM reading_sessions WHERE terminal=1 AND day <= ?1 GROUP BY book_key
), books AS (
    SELECT day,count(*) AS books FROM finished GROUP BY day
)
SELECT day, elapsed, listening, sessions, coalesce(chapters,0),
       coalesce(books,0), coalesce(words,0), longest, night_owl, early_bird
FROM activity LEFT JOIN chapters USING(day) LEFT JOIN books USING(day)
ORDER BY day;
