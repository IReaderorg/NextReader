-- A process can run only the jobs explicitly queued during its lifetime.
-- Session and generation are opaque, local guards, never portable user data.
CREATE TABLE IF NOT EXISTS download_clock (
    singleton INTEGER PRIMARY KEY CHECK(singleton=1),
    revision INTEGER NOT NULL CHECK(revision BETWEEN 0 AND 9007199254740991)
);
INSERT OR IGNORE INTO download_clock(singleton,revision) VALUES(1,0);

CREATE TABLE IF NOT EXISTS download_jobs (
    position INTEGER PRIMARY KEY,
    book_id INTEGER UNIQUE NOT NULL REFERENCES linked_books(book_id) ON DELETE CASCADE,
    link_revision INTEGER NOT NULL,
    generation TEXT NOT NULL DEFAULT (lower(hex(randomblob(16)))),
    owner TEXT,
    completed INTEGER NOT NULL DEFAULT 0 CHECK(completed BETWEEN 0 AND 10000),
    state TEXT NOT NULL CHECK(state IN ('queued','paused','failed')),
    failure TEXT CHECK(failure IN ('unavailable','changed','network','content','verification','storage')),
    CHECK((owner IS NOT NULL)=(state='queued')),
    CHECK((failure IS NOT NULL)=(state='failed'))
);
CREATE TABLE IF NOT EXISTS download_pending (
    position INTEGER PRIMARY KEY,
    book_id INTEGER NOT NULL REFERENCES download_jobs(book_id) ON DELETE CASCADE,
    ordinal INTEGER NOT NULL CHECK(ordinal BETWEEN 0 AND 9999),
    UNIQUE(book_id,ordinal),
    FOREIGN KEY(book_id,ordinal) REFERENCES linked_chapters(book_id,ordinal) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS download_pending_order ON download_pending(book_id,position);

CREATE TRIGGER IF NOT EXISTS download_insert AFTER INSERT ON download_jobs
BEGIN UPDATE download_clock SET revision=revision+1; END;
CREATE TRIGGER IF NOT EXISTS download_change AFTER UPDATE ON download_jobs
BEGIN UPDATE download_clock SET revision=revision+1; END;
CREATE TRIGGER IF NOT EXISTS download_remove AFTER DELETE ON download_jobs
BEGIN UPDATE download_clock SET revision=revision+1; END;
CREATE TRIGGER IF NOT EXISTS download_clear_empty AFTER DELETE ON download_pending
BEGIN
    DELETE FROM download_jobs WHERE book_id=old.book_id
        AND NOT EXISTS(SELECT 1 FROM download_pending WHERE book_id=old.book_id);
END;

-- The existing linked chapter write is the checkpoint. Interactive reads,
-- explicit eviction, worker downloads and rollback share this one boundary.
CREATE TRIGGER IF NOT EXISTS download_checkpoint AFTER UPDATE OF available ON chapters
WHEN EXISTS(SELECT 1 FROM download_pending WHERE book_id=new.book_id AND ordinal=new.ordinal)
BEGIN
    UPDATE download_jobs SET completed=completed+new.available WHERE book_id=new.book_id;
    DELETE FROM download_pending WHERE book_id=new.book_id AND ordinal=new.ordinal;
END;
