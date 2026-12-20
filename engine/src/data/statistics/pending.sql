CREATE TABLE reading_pending_chapters (
    session_id TEXT PRIMARY KEY REFERENCES reading_sessions(session_id) ON DELETE CASCADE,
    book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    identity BLOB NOT NULL CHECK(typeof(identity)='blob' AND length(identity)=32)
) WITHOUT ROWID;
