-- Device-local queue. No credentials, original text, prompts, addresses or
-- provider responses belong in the task list or in a portable library backup.
CREATE TABLE IF NOT EXISTS translation_queue (
    singleton INTEGER PRIMARY KEY CHECK(singleton=1),
    paused INTEGER NOT NULL CHECK(paused IN (0,1))
);
INSERT OR IGNORE INTO translation_queue(singleton,paused) VALUES(1,0);

CREATE TABLE IF NOT EXISTS translation_jobs (
    sequence INTEGER PRIMARY KEY,
    id TEXT NOT NULL UNIQUE CHECK(length(id)=32),
    owner TEXT NOT NULL CHECK(length(owner)=32),
    touched_at INTEGER NOT NULL DEFAULT (unixepoch()),
    book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    ordinal INTEGER,
    title TEXT NOT NULL CHECK(octet_length(title)<=2048),
    foreground INTEGER NOT NULL CHECK(foreground IN (0,1)),
    glossary INTEGER NOT NULL CHECK(glossary IN (0,1)),
    revision INTEGER NOT NULL CHECK(revision BETWEEN 0 AND 9007199254740991),
    provider_hash TEXT NOT NULL CHECK(length(provider_hash)=64),
    source_hash TEXT NOT NULL CHECK(length(source_hash)=64),
    prior_stamp INTEGER,
    plan_hash TEXT CHECK(length(plan_hash)=64),
    status TEXT NOT NULL CHECK(status IN ('queued','running','failed','cancelled','completed')),
    issue TEXT CHECK(length(issue)<=32),
    saved INTEGER NOT NULL DEFAULT 0 CHECK(saved IN (0,1)),
    done INTEGER NOT NULL DEFAULT 0 CHECK(done BETWEEN 0 AND total),
    total INTEGER NOT NULL DEFAULT 0 CHECK(total BETWEEN 0 AND 256),
    CHECK(ordinal IS NOT NULL OR foreground=1),
    FOREIGN KEY(book_id,ordinal) REFERENCES chapters(book_id,ordinal) ON DELETE CASCADE
);
CREATE UNIQUE INDEX IF NOT EXISTS translation_active_chapter
    ON translation_jobs(book_id,ordinal) WHERE status IN ('queued','running');

-- Only validated background fragments. A response and the untouched white
-- space adjacent to it can never exceed 256 KiB + 1,500,000 UTF-8 bytes.
CREATE TABLE IF NOT EXISTS translation_fragments (
    job_id TEXT NOT NULL REFERENCES translation_jobs(id) ON DELETE CASCADE,
    part INTEGER NOT NULL CHECK(part BETWEEN 0 AND 255),
    body TEXT NOT NULL CHECK(octet_length(body) BETWEEN 1 AND 1762144),
    PRIMARY KEY(job_id,part)
) WITHOUT ROWID;
