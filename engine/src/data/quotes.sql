-- Keep attribution even when the original book is removed.
CREATE TABLE IF NOT EXISTS saved_quotes (
    id TEXT PRIMARY KEY NOT NULL CHECK(octet_length(id) BETWEEN 1 AND 384),
    text TEXT NOT NULL CHECK(octet_length(text) BETWEEN 1 AND 3000),
    book_title TEXT NOT NULL CHECK(octet_length(book_title) BETWEEN 1 AND 600),
    author TEXT NOT NULL CHECK(octet_length(author)<=600),
    chapter_title TEXT NOT NULL CHECK(octet_length(chapter_title)<=600),
    style TEXT NOT NULL CHECK(style IN ('paper','midnight','sepia','ocean','forest',
        'gradientSunset','gradientOcean','gradientForest','gradientLavender','gradientMidnight',
        'minimalLight','minimalDark','paperTexture','bookCover','auroraBorealis','cyberpunk',
        'roseGold','cosmicPurple')),
    created_at_ms INTEGER NOT NULL CHECK(created_at_ms BETWEEN 0 AND 9007199254740991),
    updated_at_ms INTEGER NOT NULL CHECK(updated_at_ms BETWEEN created_at_ms AND 9007199254740991)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS quotes_recent ON saved_quotes(created_at_ms DESC,id);
