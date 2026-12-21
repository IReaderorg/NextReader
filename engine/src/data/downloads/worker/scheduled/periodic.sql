-- Device-local, independent of download grants. Never place these in an archive.
CREATE TABLE IF NOT EXISTS periodic_library (
    singleton INTEGER PRIMARY KEY CHECK(singleton=1),
    epoch INTEGER NOT NULL UNIQUE CHECK(epoch>0),
    completion INTEGER NOT NULL CHECK(completion BETWEEN 0 AND 2),
    skip_empty INTEGER NOT NULL CHECK(skip_empty IN (0,1)),
    queue_new INTEGER NOT NULL CHECK(queue_new IN (0,1)),
    cursor INTEGER NOT NULL DEFAULT 0 CHECK(cursor>=0),
    upper_id INTEGER NOT NULL DEFAULT 0 CHECK(upper_id>=0)
);
CREATE TABLE IF NOT EXISTS periodic_library_sources (
    epoch INTEGER NOT NULL REFERENCES periodic_library(epoch) ON DELETE CASCADE,
    source_id TEXT NOT NULL,
    fingerprint TEXT NOT NULL CHECK(length(fingerprint)=64),
    PRIMARY KEY(epoch,source_id)
) WITHOUT ROWID;
