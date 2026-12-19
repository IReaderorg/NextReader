-- Only an explicitly chosen strategy is portable. NULL means the user has
-- never selected a preference, even though the editor shows Merge latest.
CREATE TABLE IF NOT EXISTS cloud_state (
    singleton INTEGER PRIMARY KEY CHECK(singleton=1),
    revision INTEGER NOT NULL DEFAULT 0 CHECK(revision BETWEEN 0 AND 9007199254740991),
    strategy TEXT CHECK(strategy IN ('keepLocal','keepRemote','mergeLatest')),
    synced_at INTEGER NOT NULL DEFAULT 0 CHECK(synced_at BETWEEN 0 AND 253402300799999),
    operation TEXT CHECK(operation IN ('queue','library','keptLocal','keptRemote')),
    pushed INTEGER NOT NULL DEFAULT 0 CHECK(pushed>=0),
    pulled INTEGER NOT NULL DEFAULT 0 CHECK(pulled>=0),
    failed INTEGER NOT NULL DEFAULT 0 CHECK(failed>=0)
);
INSERT OR IGNORE INTO cloud_state(singleton) VALUES(1);

CREATE TABLE IF NOT EXISTS cloud_devices (
    position INTEGER PRIMARY KEY,
    id TEXT UNIQUE NOT NULL,
    name TEXT NOT NULL,
    platform TEXT NOT NULL,
    fingerprint TEXT NOT NULL,
    added_at INTEGER NOT NULL,
    last_active_at INTEGER NOT NULL,
    is_current INTEGER NOT NULL CHECK(is_current IN (0,1)),
    revoked INTEGER NOT NULL CHECK(revoked IN (0,1))
);
CREATE UNIQUE INDEX IF NOT EXISTS cloud_current ON cloud_devices(is_current) WHERE is_current=1;

-- No bearer tokens, refresh tokens, OAuth codes, PKCE verifier, raw callback
-- or provider response. Credentials stay in the device-bound vault.
CREATE TABLE IF NOT EXISTS cloud_drive (
    singleton INTEGER PRIMARY KEY CHECK(singleton=1),
    client_id TEXT NOT NULL DEFAULT '',
    account_label TEXT NOT NULL DEFAULT '',
    pending_digest TEXT CHECK(length(pending_digest)=64),
    issued_at INTEGER CHECK(issued_at BETWEEN 0 AND 253402300799999),
    CHECK((pending_digest IS NULL)=(issued_at IS NULL))
);
INSERT OR IGNORE INTO cloud_drive(singleton) VALUES(1);

-- One durable row per remote book. A local choice retains the exact remote
-- version the user reviewed. It never overrides an unseen newer revision.
CREATE TABLE IF NOT EXISTS cloud_changes (
    position INTEGER PRIMARY KEY,
    id TEXT NOT NULL UNIQUE DEFAULT (lower(hex(randomblob(16)))),
    kind TEXT NOT NULL CHECK(kind IN ('library_snapshot','book')),
    entity_id TEXT NOT NULL UNIQUE,
    book_id INTEGER UNIQUE REFERENCES books(id) ON DELETE CASCADE,
    title TEXT NOT NULL DEFAULT '',
    local_summary TEXT NOT NULL,
    local_updated INTEGER NOT NULL CHECK(local_updated BETWEEN 0 AND 253402300799999),
    local_chapter INTEGER,
    local_progress REAL CHECK(local_progress BETWEEN 0 AND 1),
    remote_summary TEXT,
    remote_updated INTEGER CHECK(remote_updated BETWEEN 0 AND 253402300799999),
    remote_chapter INTEGER,
    remote_progress REAL CHECK(remote_progress BETWEEN 0 AND 1),
    keep_local INTEGER NOT NULL DEFAULT 0 CHECK(keep_local IN (0,1)),
    attempts INTEGER NOT NULL DEFAULT 0 CHECK(attempts BETWEEN 0 AND 4294967295),
    failure TEXT CHECK(failure IN ('network','rejected')),
    scope BLOB CHECK(length(scope)=32),
    CHECK((book_id IS NULL)=(local_chapter IS NULL)),
    CHECK((book_id IS NULL)=(local_progress IS NULL)),
    CHECK(remote_updated IS NOT NULL OR keep_local=0),
    CHECK((remote_summary IS NULL)=(remote_updated IS NULL)),
    CHECK((remote_chapter IS NULL)=(remote_progress IS NULL)),
    CHECK(book_id IS NULL OR (remote_updated IS NULL)=(remote_chapter IS NULL))
);
CREATE TRIGGER IF NOT EXISTS cloud_book_removed AFTER DELETE ON cloud_changes
BEGIN UPDATE cloud_state SET revision=revision+1; END;
CREATE TRIGGER IF NOT EXISTS cloud_book_changed AFTER UPDATE OF digest,chapter,progress,last_read ON books
WHEN EXISTS(SELECT 1 FROM cloud_changes WHERE book_id=new.id)
BEGIN UPDATE cloud_state SET revision=revision+1; END;
