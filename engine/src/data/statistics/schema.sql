CREATE TABLE reading_sessions (
    session_id TEXT PRIMARY KEY,
    book_id INTEGER REFERENCES books(id) ON DELETE SET NULL,
    book_key BLOB NOT NULL CHECK(length(book_key)=32),
    ordinal INTEGER NOT NULL,
    day INTEGER NOT NULL,
    elapsed_ms INTEGER NOT NULL CHECK(elapsed_ms BETWEEN 5000 AND 90000000),
    listening INTEGER NOT NULL,
    words INTEGER NOT NULL DEFAULT 0,
    terminal INTEGER NOT NULL DEFAULT 0
) WITHOUT ROWID;
CREATE INDEX sessions_by_day ON reading_sessions(day);
CREATE INDEX sessions_by_book ON reading_sessions(book_id);
CREATE INDEX completed_chapters ON reading_sessions(book_key,ordinal,day,session_id) WHERE words>0;
CREATE INDEX completed_books ON reading_sessions(book_key,day) WHERE terminal=1;
CREATE TABLE reading_goals (
    id INTEGER PRIMARY KEY CHECK(id=1),
    daily INTEGER NOT NULL,
    weekly INTEGER NOT NULL,
    monthly INTEGER NOT NULL
);
PRAGMA user_version=7;
