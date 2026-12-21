-- The editor reads settings and rules together and submits one revision.
-- The revision survives reset, including when there are no rules left.
CREATE TABLE IF NOT EXISTS reading_preferences (
    singleton INTEGER PRIMARY KEY CHECK(singleton=1),
    revision INTEGER NOT NULL CHECK(revision BETWEEN 0 AND 9007199254740991)
);
INSERT OR IGNORE INTO reading_preferences(singleton, revision) VALUES (1, 0);

CREATE TABLE IF NOT EXISTS reading_rules (
    id TEXT PRIMARY KEY NOT NULL CHECK(octet_length(id) BETWEEN 1 AND 384),
    ordinal INTEGER NOT NULL CHECK(ordinal >= 0),
    book_id INTEGER REFERENCES books(id) ON DELETE CASCADE,
    kind TEXT NOT NULL CHECK(kind IN ('replacement','glossary','filter')),
    source TEXT NOT NULL CHECK(octet_length(source) BETWEEN 1 AND 768),
    target TEXT NOT NULL CHECK(octet_length(target) <= 1536),
    enabled INTEGER NOT NULL CHECK(enabled IN (0,1)),
    match_case INTEGER NOT NULL CHECK(match_case IN (0,1)),
    is_regex INTEGER NOT NULL CHECK(is_regex IN (0,1)),
    term_type TEXT NOT NULL CHECK(term_type IN ('character','place','item','custom')),
    note TEXT NOT NULL CHECK(octet_length(note) <= 1536)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS reading_rules_scope ON reading_rules(book_id, ordinal);
CREATE INDEX IF NOT EXISTS reading_rules_order ON reading_rules(ordinal);

-- Other library operations delete books without going through the rule editor.
CREATE TRIGGER IF NOT EXISTS reading_rules_before_book_delete
BEFORE DELETE ON books WHEN EXISTS(SELECT 1 FROM reading_rules WHERE book_id=old.id)
BEGIN
    UPDATE reading_preferences SET revision=revision+1;
END;

-- Device-local provider metadata only. Never export with a book or backup.
CREATE TABLE IF NOT EXISTS reading_server (
    singleton INTEGER PRIMARY KEY CHECK(singleton=1),
    endpoint TEXT NOT NULL CHECK(octet_length(endpoint) BETWEEN 1 AND 1536),
    source TEXT NOT NULL CHECK(octet_length(source) BETWEEN 2 AND 12),
    target TEXT NOT NULL CHECK(octet_length(target) BETWEEN 2 AND 12),
    provider TEXT NOT NULL CHECK(provider IN ('libreTranslate','openAiCompatible','deepL','ollama',
        'openAi','openRouter','deepSeek','nvidia','claude','gemini','googleTranslate','huggingFace','mlKit','geminiNano')),
    model TEXT NOT NULL CHECK(octet_length(model) <= 384),
    prompt TEXT NOT NULL CHECK(octet_length(prompt) <= 1536),
    tuning TEXT CHECK(tuning IS NULL OR octet_length(tuning) <= 1024)
);
